import Foundation

/// Quota window cadences supported by wait-to-start detection and nudges.
public enum AutoStartCadence: String, CaseIterable, Codable, Sendable, Identifiable {
    case fiveHour = "5h"
    case sevenDay = "7d"

    public var id: String { rawValue }
    public var title: String { rawValue }

    public var periodSeconds: TimeInterval {
        switch self {
        case .fiveHour: return 5 * 3_600
        case .sevenDay: return 7 * 86_400
        }
    }
}

/// One window snapshot evaluated for wait-to-start detection.
public struct AutoStartWindowObservation: Equatable, Sendable {
    public let platformKey: String
    public let platformTitle: String
    public let windowId: String
    public let cadence: AutoStartCadence
    public let remainingPercent: Double?
    public let resetAt: Date?
    public let observedAt: Date?

    public init(
        platformKey: String,
        platformTitle: String,
        windowId: String,
        cadence: AutoStartCadence,
        remainingPercent: Double?,
        resetAt: Date?,
        observedAt: Date?
    ) {
        self.platformKey = platformKey
        self.platformTitle = platformTitle
        self.windowId = windowId
        self.cadence = cadence
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
        self.observedAt = observedAt
    }
}

/// Per-platform 5h/7d opt-in preferences for auto-starting reset windows.
public struct AutoStartPreferences: Codable, Equatable, Sendable {
    /// Explicit overrides keyed by `platformKey|cadence`.
    public var overrides: [String: Bool]

    public init(overrides: [String: Bool] = [:]) {
        self.overrides = overrides
    }

    public static let supportedPlatforms: [(key: String, title: String)] = [
        ("google-antigravity:gemini", "Antigravity · Gemini"),
        ("google-antigravity:third-party", "Antigravity · Third-Party"),
        ("anthropic", "Claude Code"),
        ("openai", "Codex"),
        ("minimax", "MiniMax"),
    ]

    public static func defaultEnabled(platformKey: String, cadence: AutoStartCadence) -> Bool {
        guard cadence == .sevenDay else { return false }
        switch platformKey {
        case "google-antigravity:gemini", "google-antigravity:third-party", "openai", "minimax":
            return true
        default:
            return false
        }
    }

    public static func preferenceKey(platformKey: String, cadence: AutoStartCadence) -> String {
        "\(platformKey)|\(cadence.rawValue)"
    }

    public func isEnabled(platformKey: String, cadence: AutoStartCadence) -> Bool {
        overrides[Self.preferenceKey(platformKey: platformKey, cadence: cadence)]
            ?? Self.defaultEnabled(platformKey: platformKey, cadence: cadence)
    }

    public mutating func setEnabled(_ enabled: Bool, platformKey: String, cadence: AutoStartCadence) {
        overrides[Self.preferenceKey(platformKey: platformKey, cadence: cadence)] = enabled
    }

    public static func load(from defaults: UserDefaults, key: String = "autoStartWindowPreferencesV1") -> Self {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else {
            return Self()
        }
        return decoded
    }

    public func save(to defaults: UserDefaults, key: String = "autoStartWindowPreferencesV1") {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
    }
}

/// A window detected as reset and waiting for activity to start its timer.
public struct AutoStartCandidate: Equatable, Sendable {
    public enum WaitReason: String, Equatable, Sendable {
        case missingResetAt
        case expiredResetAt
        case slidingUnusedResetAt

        public var summary: String {
            switch self {
            case .missingResetAt: return "Waiting for activity (no timer started)"
            case .expiredResetAt: return "Waiting for activity (previous timer ended)"
            case .slidingUnusedResetAt: return "Waiting for activity (timer sliding unused)"
            }
        }
    }

    public let platformKey: String
    public let platformTitle: String
    public let windowId: String
    public let cadence: AutoStartCadence
    public let reason: WaitReason
    public let detectedAt: Date

    public init(
        platformKey: String,
        platformTitle: String,
        windowId: String,
        cadence: AutoStartCadence,
        reason: WaitReason,
        detectedAt: Date
    ) {
        self.platformKey = platformKey
        self.platformTitle = platformTitle
        self.windowId = windowId
        self.cadence = cadence
        self.reason = reason
        self.detectedAt = detectedAt
    }
}

/// Pure wait-to-start detector across refreshes.
public struct AutoStartWindowMonitor: Sendable {
    private struct Anchor: Equatable, Sendable {
        let resetAt: Date?
        let observedAt: Date
        let wasSlidingUnused: Bool
    }

    private var anchors: [String: Anchor] = [:]
    private static let tolerance: TimeInterval = 15 * 60

    public init() {}

    public mutating func evaluate(
        _ observations: [AutoStartWindowObservation],
        now: Date
    ) -> [AutoStartCandidate] {
        var candidates: [AutoStartCandidate] = []
        for observation in observations {
            let key = "\(observation.platformKey)|\(observation.windowId)"
            let stamp = observation.observedAt ?? now
            let previous = anchors[key]

            guard let remaining = observation.remainingPercent, remaining >= 99.5 else {
                anchors[key] = Anchor(resetAt: observation.resetAt, observedAt: stamp, wasSlidingUnused: false)
                continue
            }
            var isSliding = false
            if let resetAt = observation.resetAt {
                if resetAt <= now {
                    candidates.append(AutoStartCandidate(
                        platformKey: observation.platformKey,
                        platformTitle: observation.platformTitle,
                        windowId: observation.windowId,
                        cadence: observation.cadence,
                        reason: .expiredResetAt,
                        detectedAt: now))
                } else if let previous, let prevReset = previous.resetAt {
                    let elapsed = max(0, stamp.timeIntervalSince(previous.observedAt))
                    let moved = resetAt.timeIntervalSince(prevReset)
                    let sitsAtFullPeriod = abs(resetAt.timeIntervalSince(stamp) - observation.cadence.periodSeconds) <= Self.tolerance
                    let unchangedSlide = elapsed == 0 && prevReset == resetAt && previous.wasSlidingUnused && sitsAtFullPeriod
                    if unchangedSlide || (elapsed > 0 && moved > 0 && sitsAtFullPeriod && abs(moved - elapsed) <= Self.tolerance) {
                        isSliding = true
                        candidates.append(AutoStartCandidate(
                            platformKey: observation.platformKey,
                            platformTitle: observation.platformTitle,
                            windowId: observation.windowId,
                            cadence: observation.cadence,
                            reason: .slidingUnusedResetAt,
                            detectedAt: now))
                    }
                }
            } else {
                candidates.append(AutoStartCandidate(
                    platformKey: observation.platformKey,
                    platformTitle: observation.platformTitle,
                    windowId: observation.windowId,
                    cadence: observation.cadence,
                    reason: .missingResetAt,
                    detectedAt: now))
            }
            anchors[key] = Anchor(resetAt: observation.resetAt, observedAt: stamp, wasSlidingUnused: isSliding)
        }
        return candidates
    }
}

/// Non-interactive CLI nudge descriptor for a supported platform.
public struct AutoStartPlatformCommand: Equatable, Sendable {
    public static let promptText = "please reply with \"codecaps\" only"

    public let platformKey: String
    public let executableNames: [String]
    public let arguments: [String]
    public let usesBrowserGuard: Bool

    /// Codex should never discover or operate in the app launcher’s directory.
    public var needsIsolatedWorkingDirectory: Bool { platformKey == "openai" }

    public static func command(for platformKey: String) -> AutoStartPlatformCommand? {
        switch platformKey {
        case "google-antigravity:gemini", "google-antigravity:third-party":
            return AutoStartPlatformCommand(
                platformKey: platformKey,
                executableNames: ["agy"],
                arguments: ["-p", promptText],
                usesBrowserGuard: true)
        case "anthropic":
            return AutoStartPlatformCommand(
                platformKey: platformKey,
                executableNames: ["claude"],
                arguments: ["-p", promptText],
                usesBrowserGuard: true)
        case "openai":
            return AutoStartPlatformCommand(
                platformKey: platformKey,
                executableNames: ["codex"],
                arguments: [
                    "exec", "--skip-git-repo-check", "--sandbox", "read-only",
                    "--ephemeral", promptText,
                ],
                usesBrowserGuard: true)
        case "minimax":
            return AutoStartPlatformCommand(
                platformKey: platformKey,
                executableNames: ["minimax", "mm"],
                arguments: ["-p", promptText],
                usesBrowserGuard: true)
        default:
            return nil
        }
    }

    public static func mentionsSignIn(_ output: String) -> Bool {
        AntigravityBrowserGuard.mentionsSignIn(output)
    }
}
