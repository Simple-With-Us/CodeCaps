import Foundation

// MARK: - Inputs and outputs

/// One reading of one quota window, as the reset alarm sees it.
///
/// The tracker is deliberately ignorant of rows, views and providers' own
/// shapes: the app turns whatever it shows into these, and the tracker decides
/// from them alone whether a window has reset and whether that reset is worth
/// an alarm.  That keeps the rules pure, and keeps them testable without a
/// notification centre, a clock or a refresh loop.
public struct ResetAlarmObservation: Equatable, Sendable {
    /// Where the reading came from: `local` for this Mac, `fleet:<origin>` for
    /// one machine's pulled readings.  Two scopes never share window state, so
    /// another machine's account cannot fake a reset on this one.
    public var scope: String
    /// The alarm's owner: a provider key such as `anthropic`, or a pool-scoped
    /// key such as `google-antigravity:gemini`.  Per-provider choices are keyed
    /// by this, and the largest-window rule is applied within it.
    public var providerId: String
    /// The owner-facing name used in the notification: "Claude", "Antigravity · Gemini".
    public var providerTitle: String
    /// Stable identity of the window within its provider.
    public var windowId: String
    /// The short cadence label the owner already reads in Glance: "5h", "7d", "1m".
    public var windowLabel: String
    /// How long one period of the window lasts, when the reader says.  Decides
    /// which window is the provider's largest.
    public var periodSeconds: TimeInterval?
    /// When the current period ends.
    public var resetAt: Date?
    /// When the current period began, when the provider reports it explicitly.
    public var periodStartAt: Date?
    /// Percentage remaining, or `nil` when the reading is unknown or must not
    /// be believed (an Antigravity five-hour window under a spent weekly cap).
    public var remainingPercent: Double?
    /// When the reading was taken.  Readings older than one already processed
    /// are ignored, so a late fleet report cannot rewind a window.
    public var observedAt: Date?
    /// Whose quota the window is, when one window id is shared by several
    /// accounts in turn: Grok Bot's `gbu` reuses one id for whichever account is
    /// active.  When the identity of a window changes, its state starts over
    /// without firing, because another account's reset time and percentage are
    /// not a reset of this one.  `nil` for every window with a fixed owner.
    public var identity: String?

    public init(
        scope: String,
        providerId: String,
        providerTitle: String,
        windowId: String,
        windowLabel: String,
        periodSeconds: TimeInterval?,
        resetAt: Date?,
        periodStartAt: Date? = nil,
        remainingPercent: Double?,
        observedAt: Date?,
        identity: String? = nil
    ) {
        self.scope = scope
        self.providerId = providerId
        self.providerTitle = providerTitle
        self.windowId = windowId
        self.windowLabel = windowLabel
        self.periodSeconds = periodSeconds
        self.resetAt = resetAt
        self.periodStartAt = periodStartAt
        self.remainingPercent = remainingPercent
        self.observedAt = observedAt
        self.identity = identity
    }
}

/// One alarm the tracker decided should fire.
public struct ResetAlarmEvent: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// The provider's largest window reset: a new week or month began.
        case newPeriod
        /// A smaller window reset after getting within the near-cap threshold
        /// of its cap during the period that just ended.  Carries the lowest
        /// percentage remaining that was observed in that period.
        case nearCap(minimumRemaining: Double)
        /// The quota came back mid-cycle without reaching the level a vendor
        /// reset has to reach, so a change of plan is the likelier reason.
        case planChange
    }

    public var scope: String
    public var providerId: String
    public var providerTitle: String
    public var windowId: String
    public var windowLabel: String
    public var periodSeconds: TimeInterval?
    /// When the period that just ended was due to end.
    public var endedPeriodResetAt: Date?
    /// The reading that revealed the reset.
    public var remainingPercent: Double?
    public var reason: Reason
    /// True when the quota was handed back mid-cycle and landed at or above
    /// `ResetAlarmPolicy.vendorRestoreLevel`, so the vendor reset it.
    public var isVendorReset: Bool
    /// True when the quota rose mid-cycle but landed below the level a vendor
    /// reset has to reach.  A change of plan is the likelier reason: the
    /// allowance is bigger, but the vendor did not refill it.
    public var isPlanChange: Bool

    public init(
        scope: String,
        providerId: String,
        providerTitle: String,
        windowId: String,
        windowLabel: String,
        periodSeconds: TimeInterval?,
        endedPeriodResetAt: Date?,
        remainingPercent: Double?,
        reason: Reason,
        isVendorReset: Bool = false,
        isPlanChange: Bool = false
    ) {
        self.scope = scope
        self.providerId = providerId
        self.providerTitle = providerTitle
        self.windowId = windowId
        self.windowLabel = windowLabel
        self.periodSeconds = periodSeconds
        self.endedPeriodResetAt = endedPeriodResetAt
        self.remainingPercent = remainingPercent
        self.reason = reason
        self.isVendorReset = isVendorReset
        self.isPlanChange = isPlanChange
    }
}

// MARK: - Persisted state

/// Everything the tracker remembers between readings.  Codable so the app can
/// persist it after every evaluation: a restart or a Sparkle relaunch picks up
/// the period each window was in, so a reset that lands while the app is down
/// still fires once on the next reading, and a reset already announced never
/// fires again.
public struct ResetAlarmTrackerState: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        /// When the current period ends, as last reported.
        public var periodResetAt: Date?
        /// When the current period began, when the provider reports it explicitly.
        public var periodStartAt: Date?
        /// The lowest percentage remaining observed in the current period.
        public var minimumRemaining: Double?
        /// The latest known percentage remaining.
        public var lastRemaining: Double?
        /// When the latest processed reading was taken.
        public var lastObservedAt: Date?
        /// When the tracker last saw this window at all, for pruning.
        public var lastSeenAt: Date
        public var periodSeconds: TimeInterval?
        /// Whose quota the window last described, for windows that change hands.
        public var identity: String?

        public init(
            periodResetAt: Date?,
            periodStartAt: Date? = nil,
            minimumRemaining: Double?,
            lastRemaining: Double?,
            lastObservedAt: Date?,
            lastSeenAt: Date,
            periodSeconds: TimeInterval?,
            identity: String? = nil
        ) {
            self.periodResetAt = periodResetAt
            self.periodStartAt = periodStartAt
            self.minimumRemaining = minimumRemaining
            self.lastRemaining = lastRemaining
            self.lastObservedAt = lastObservedAt
            self.lastSeenAt = lastSeenAt
            self.periodSeconds = periodSeconds
            self.identity = identity
        }
    }

    /// A fired alarm, remembered so the same reset reported by two scopes —
    /// this Mac and the fleet copy of this Mac's own account — rings once.
    public struct Fire: Codable, Equatable, Sendable {
        public var key: String
        public var periodResetAt: Date?
        public var firedAt: Date

        public init(key: String, periodResetAt: Date?, firedAt: Date) {
            self.key = key
            self.periodResetAt = periodResetAt
            self.firedAt = firedAt
        }
    }

    public var version: Int
    /// Keyed by `scope|providerId|windowId`.
    public var windows: [String: Window]
    public var recentFires: [Fire]

    public init(version: Int = 1, windows: [String: Window] = [:], recentFires: [Fire] = []) {
        self.version = version
        self.windows = windows
        self.recentFires = recentFires
    }

    /// Encodes for `UserDefaults`.  Never throws to the caller: a state that
    /// cannot be encoded is simply not saved, which costs at most one alarm.
    public func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// Decodes a saved state, or returns an empty one for missing or corrupt
    /// data.  An empty state is safe: no window fires on its first reading.
    public static func decoded(from data: Data?) -> ResetAlarmTrackerState {
        guard let data, let state = try? JSONDecoder().decode(ResetAlarmTrackerState.self, from: data) else {
            return ResetAlarmTrackerState()
        }
        return state
    }
}

// MARK: - Policy

/// The numbers the rules use, in one place.
public enum ResetAlarmPolicy {
    /// A smaller window alarms on reset only if, during the period that just
    /// ended, it came at least this close to its cap.  0 means it hit the cap.
    public static let nearCapThreshold: Double = 20
    /// How far a reported reset time may wander between readings of the same
    /// period.  Readers that compute a reset as "now plus the seconds left"
    /// jitter by a few seconds; nothing real moves a period by this much.
    public static let resetDriftTolerance: TimeInterval = 15 * 60
    /// Before its old reset time has passed, a window only counts as reset when
    /// its reset time jumps by at least this share of a period.  A rolling
    /// window whose reset creeps forward while the Mac sleeps is not a reset.
    public static let earlyResetShareOfPeriod: Double = 0.5
    /// The jump required before the old reset time when the period is unknown.
    public static let earlyResetUnknownPeriod: TimeInterval = 2 * 3_600
    /// A provider that resets a limit early can move its reset time by less
    /// than half a period.  The reset is still certain when the percentage
    /// remaining also climbed by at least this many points: a fixed-period
    /// window cannot regain quota inside one period.
    public static let earlyResetRiseMargin: Double = 10
    /// A reading stamped further ahead than this is treated as unstamped.  A
    /// fleet producer with a wrong clock, or this Mac stepping its own clock
    /// back, would otherwise freeze a window until the clock caught up.
    public static let maximumFutureSkew: TimeInterval = 5 * 60
    /// "Remaining rose" means by more than this, so rounding is not a reset.
    public static let riseEpsilon: Double = 1
    /// A mid-cycle rise of at least this many points, with the period end left
    /// where it was, is the provider handing quota back.
    ///
    /// The size of the rise is the evidence that something happened: a
    /// fixed-period window cannot regain quota inside its own period, and 30
    /// points is far beyond rounding or a stale reading.  How high it came
    /// back to is a separate question, answered by `vendorRestoreLevel`.
    public static let vendorRestoreRise: Double = 30

    /// The level a mid-cycle restore has to reach before it is called a vendor
    /// reset rather than a plan change.
    ///
    /// Owner ruling 2026-10-20: "we shouldn't consider it vendor reset unless
    /// it jumps up a large amount and we see it actually at 97-100% or
    /// something (just random guess, maybe 95-100 or maybe 99-100 is better,
    /// but the point is that we may not notice the first initial usage after a
    /// reset so we can consider that a vendor reset)".
    ///
    /// The floor is 95 rather than 99 because the first reading after a reset
    /// may already carry a little usage: the owner may not have looked at the
    /// app between the reset and the first call, so a real reset can be seen
    /// at 96% and still be a reset.  The level that must *not* pass is the one
    /// a plan change produces: on 2026-10-19 Muse Code went from 0% to 75%
    /// when the owner upgraded the plan, and that was reported as a vendor
    /// reset.  A vendor reset refills the allowance; an upgrade changes how
    /// much the allowance is, and the difference is visible in the number the
    /// quota lands on.
    public static let vendorRestoreLevel: Double = 95

    /// A courtesy reset can land on any level, so "what did it come back to" is
    /// the wrong question.  What is reliable is the shape: between two
    /// consecutive readings, quota goes from mostly spent to nearly untouched.
    ///
    /// Owner request 2026-10-08 — a reset may be performed by the vendor, or by
    /// the owner using a reset the provider offers, and either one must alert.
    /// Missing it means working against a cap that no longer exists.
    ///
    /// The thresholds are set by what quota can legitimately do *within* a
    /// period, which is only fall.  A rise from at-or-below 80% to at-or-above
    /// 95% is 15 points and cannot happen without a reset; the existing
    /// `surgeMidWindow` rule already uses this shape, but only while the
    /// window's own end is still in the future, which is not the owner's case.
    public static let courtesyRestoreCeiling: Double = 80

    public static let courtesyRestoreFloor: Double = 95
    /// Windows and fires not seen for this long are forgotten.
    public static let retention: TimeInterval = 45 * 86_400
    /// A window's period counts toward "largest" for this long after it was
    /// last seen, so one refresh that misses the weekly window cannot promote
    /// the five-hour window to largest.
    public static let largestMemory: TimeInterval = 8 * 86_400
}

// MARK: - Tracker

/// The reset alarm's state machine.
///
/// For every provider and window it tracks the current period (by its reset
/// time) and the lowest percentage remaining observed in it.  When a reading
/// shows the window has moved to a later period it decides:
///
/// 1. The provider's largest window (longest period) fires on every reset,
///    even if it was never near its cap: a new week or month began.
/// 2. Any smaller window fires only if, in the period that just ended, it hit
///    its cap or came within `nearCapThreshold` of it.
///
/// Nothing else suppresses an alarm.  In particular a smaller window still
/// fires while a larger one reads 0%: a provider's larger windows include
/// model-only caps (Claude's Sonnet and Opus weeklies, one MiniMax weekly per
/// model) that say nothing about whether the provider is usable.
///
/// A mid-cycle restore is named by how high the quota came back to, not only
/// by the shape of the rise.  Landed at or above `vendorRestoreLevel` it is a
/// vendor reset; landed below it, it is a likely plan change, and it is
/// reported under that name so the owner can tell a refill from an upgrade.
///
/// A window's very first reading never fires, readings with no reset time or
/// no percentage are tolerated, and each reset fires at most once.
public struct ResetAlarmTracker: Sendable {
    public private(set) var state: ResetAlarmTrackerState

    public init(state: ResetAlarmTrackerState = ResetAlarmTrackerState()) {
        self.state = state
    }

    public static func windowKey(scope: String, providerId: String, windowId: String) -> String {
        "\(scope)|\(providerId)|\(windowId)"
    }

    /// Processes one refresh worth of readings and returns the alarms to fire.
    public mutating func process(_ observations: [ResetAlarmObservation], now: Date) -> [ResetAlarmEvent] {
        var events: [ResetAlarmEvent] = []
        let groups = Dictionary(grouping: observations) { "\($0.scope)|\($0.providerId)" }
        for groupKey in groups.keys.sorted() {
            guard let group = groups[groupKey] else { continue }
            events += processGroup(group, groupKey: groupKey, now: now)
        }
        prune(now: now)
        return events
    }

    // MARK: One provider in one scope

    private struct Transition {
        let observation: ResetAlarmObservation
        let previous: ResetAlarmTrackerState.Window
        let isMidWindow: Bool
        /// The mid-cycle rise landed below `vendorRestoreLevel`, so a change of
        /// plan is the likelier reason and the vendor did not reset it.
        let isPlanChange: Bool
        /// The quota came back to at least `vendorRestoreLevel`, so the vendor
        /// refilled it.  Kept apart from `isMidWindow` on purpose: a mid-cycle
        /// event that fell instead of rising is neither a refill nor a plan
        /// change, and saying so is the whole point of the split.
        let isVendorReset: Bool
    }

    private mutating func processGroup(
        _ group: [ResetAlarmObservation],
        groupKey: String,
        now: Date
    ) -> [ResetAlarmEvent] {
        var transitions: [Transition] = []
        // Duplicate readings of one window in one batch: keep the latest.
        var seen: [String: ResetAlarmObservation] = [:]
        for observation in group {
            if let existing = seen[observation.windowId],
               (existing.observedAt ?? .distantPast) > (observation.observedAt ?? .distantPast) {
                continue
            }
            seen[observation.windowId] = observation
        }
        for windowId in seen.keys.sorted() {
            guard let observation = seen[windowId] else { continue }
            if let transition = advance(observation, now: now) {
                transitions.append(transition)
            }
        }
        guard !transitions.isEmpty else { return [] }

        let largestPeriod = self.largestPeriod(groupKey: groupKey, batch: Array(seen.values), now: now)
        var events: [ResetAlarmEvent] = []
        for transition in transitions {
            let observation = transition.observation
            let isLargest = Self.isLargest(observation.periodSeconds, largestPeriod: largestPeriod)
            let reason: ResetAlarmEvent.Reason
            if transition.isPlanChange {
                // A change of plan outranks the ordinary new-period reading: the
                // owner asked to hear about it by name, and on the largest
                // window it would otherwise be filed as a routine rollover.
                reason = .planChange
            } else if isLargest {
                reason = .newPeriod
            } else if let minimum = transition.previous.minimumRemaining,
                      minimum <= ResetAlarmPolicy.nearCapThreshold {
                reason = .nearCap(minimumRemaining: minimum)
            } else if transition.isMidWindow {
                reason = .nearCap(minimumRemaining: transition.previous.minimumRemaining ?? (transition.previous.lastRemaining ?? 80.0))
            } else if sleptThroughMultiplePeriods(transition, now: now) {
                // The owner accepted 2026-11-06: a Mac asleep through several
                // quota resets must still hear that a reset happened.  The
                // smaller window's rollover already fires when it is polled on
                // its own;  a larger window in the same batch must not swallow
                // it.  Only two or more WHOLE missed cadences qualify - an
                // ordinary one-period reset of a smaller window stays quiet
                // unless it came near its cap, and a gradual rolling slide
                // never matches a whole multiple.
                reason = .newPeriod
            } else {
                continue
            }

            let fireKey = transition.isMidWindow
                ? "\(observation.providerId)|\(observation.windowLabel)|midwindow"
                : "\(observation.providerId)|\(observation.windowLabel)"
            let ended = transition.isMidWindow ? (observation.observedAt ?? now) : transition.previous.periodResetAt
            if alreadyFired(key: fireKey, periodResetAt: ended) { continue }
            state.recentFires.append(.init(key: fireKey, periodResetAt: ended, firedAt: now))
            events.append(ResetAlarmEvent(
                scope: observation.scope,
                providerId: observation.providerId,
                providerTitle: observation.providerTitle,
                windowId: observation.windowId,
                windowLabel: observation.windowLabel,
                periodSeconds: observation.periodSeconds ?? transition.previous.periodSeconds,
                endedPeriodResetAt: ended,
                remainingPercent: observation.remainingPercent,
                reason: reason,
                isVendorReset: transition.isVendorReset,
                isPlanChange: transition.isPlanChange))
        }
        // Largest first, so a combined notification leads with the new week.
        return events.sorted { lhs, rhs in
            if (lhs.reason == .newPeriod) != (rhs.reason == .newPeriod) { return lhs.reason == .newPeriod }
            return (lhs.periodSeconds ?? 0) > (rhs.periodSeconds ?? 0)
        }
    }


    /// Whether a fired transition spans two or more whole cadences: the Mac
    /// slept through several resets and the vendor's end moved by a whole
    /// multiple of the period (within drift tolerance; calendar months accept
    /// a 28-to-31-day span per period).  Mirrors the whole-multiple rule in
    /// the deadline-correction path.
    private func sleptThroughMultiplePeriods(_ transition: Transition, now: Date) -> Bool {
        guard let period = transition.observation.periodSeconds ?? transition.previous.periodSeconds,
              period > 0,
              let previousReset = transition.previous.periodResetAt,
              let reported = transition.observation.resetAt else { return false }
        // Nothing to tell without real quota readings on both sides: a window
        // never seen with a percentage stays quiet (pinned), and a masked
        // current reading must not alarm even with a readable past (pinned).
        guard transition.previous.minimumRemaining != nil,
              transition.observation.remainingPercent != nil else { return false }
        let readAt = transition.observation.observedAt ?? now
        guard readAt >= previousReset.addingTimeInterval(-60) else { return false }
        let jump = reported.timeIntervalSince(previousReset)
        let periods = (jump / period).rounded()
        guard periods >= 2 else { return false }
        let tolerance = ResetAlarmPolicy.resetDriftTolerance
        if (28 * 86_400...31 * 86_400).contains(period) {
            return jump >= periods * 28 * 86_400 - tolerance && jump <= periods * 31 * 86_400 + tolerance
        }
        return abs(jump - periods * period) <= tolerance
    }

    /// Folds one reading into its window's state, returning the previous state
    /// when the reading reveals a new period.
    private mutating func advance(_ observation: ResetAlarmObservation, now: Date) -> Transition? {
        let key = Self.windowKey(scope: observation.scope,
                                 providerId: observation.providerId,
                                 windowId: observation.windowId)
        let reading = observation.remainingPercent.flatMap { $0.isFinite ? min(max($0, 0), 100) : nil }
        // A stamp from the future is a clock error, not a newer reading: taking
        // it at face value would make every honest reading after it look old.
        let observedAt = observation.observedAt.flatMap {
            $0 <= now.addingTimeInterval(ResetAlarmPolicy.maximumFutureSkew) ? $0 : nil
        }

        func firstReading() -> ResetAlarmTrackerState.Window {
            .init(periodResetAt: observation.resetAt,
                  periodStartAt: observation.periodStartAt,
                  minimumRemaining: reading,
                  lastRemaining: reading,
                  lastObservedAt: observedAt,
                  lastSeenAt: now,
                  periodSeconds: observation.periodSeconds,
                  identity: observation.identity)
        }

        guard var window = state.windows[key] else {
            // First reading ever: remember it, never fire.
            state.windows[key] = firstReading()
            return nil
        }
        // The window now describes someone else's quota (Grok Bot's active
        // account changed): start over, because that account's reset time and
        // percentage are not a reset of this one.
        if let identity = observation.identity, let known = window.identity, identity != known {
            state.windows[key] = firstReading()
            return nil
        }
        if window.identity == nil { window.identity = observation.identity }
        window.lastSeenAt = now

        // A reading older than one already processed cannot say anything new.
        if let observed = observedAt, let last = window.lastObservedAt, observed < last {
            state.windows[key] = window
            return nil
        }

        // A producer may reuse a window ID while switching its cadence.  Its reset time and remaining percentage no longer share the old baseline.  Keep the new reading as a baseline instead of comparing across periods.
        if let observedPeriod = observation.periodSeconds,
           let previousPeriod = window.periodSeconds,
           abs(observedPeriod - previousPeriod) > ResetAlarmPolicy.resetDriftTolerance {
            state.windows[key] = firstReading()
            return nil
        }

        if let period = observation.periodSeconds { window.periodSeconds = period }

        let readAt = observedAt ?? now
        var isReset = false
        var isMidWindow = false
        var isPlanChange = false
        var isVendorReset = false
        var suppressAlarm = false
        var nextResetAt = window.periodResetAt

        if let previousReset = window.periodResetAt {
            let hasPassed = readAt >= previousReset.addingTimeInterval(-60)
            let nearOrPastBoundary = readAt >= previousReset.addingTimeInterval(-ResetAlarmPolicy.resetDriftTolerance)
            if let reported = observation.resetAt {
                let jump = reported.timeIntervalSince(previousReset)
                // A deadline correction needs a substantial quota rise or an elapsed full cadence.
                // A roll-immediately provider restarts each period when the last
                // one ends, so a Mac asleep through several periods wakes to an
                // end that moved by a whole multiple of the cadence.  Accept any
                // whole number of periods, not exactly one.  A wait-for-usage
                // provider's end does not move on a schedule, so it never matches
                // this shape; cadence alone is never proof.
                let advancedFullCadence = window.periodSeconds.map { period in
                    let tolerance = ResetAlarmPolicy.resetDriftTolerance
                    let periods = (jump / period).rounded()
                    guard periods >= 1 else { return false }
                    // Calendar months range from 28 to 31 days; fixed cadences use drift tolerance.
                    if (28 * 86_400...31 * 86_400).contains(period) {
                        return jump >= periods * 28 * 86_400 - tolerance && jump <= periods * 31 * 86_400 + tolerance
                    }
                    return abs(jump - periods * period) <= tolerance
                } ?? false
                // Some providers publish both sides of the period.  When they
                // do, an end-time correction by one cadence is not enough to
                // prove a reset: their explicit start must advance too.  This
                // prevents MiniMax's corrected weekly deadline from repeatedly
                // announcing a new week while its weekly period is unchanged.
                let explicitStartConfirmsPeriod = {
                    guard let current = observation.periodStartAt,
                          let previous = window.periodStartAt,
                          let period = window.periodSeconds else { return true }
                    let advance = current.timeIntervalSince(previous)
                    let tolerance = ResetAlarmPolicy.resetDriftTolerance
                    // Same whole-multiple rule as advancedFullCadence: a calendar-month
                    // window accepts a 28-to-31-day start advance per period;
                    // fixed cadences use drift tolerance.
                    let periods = (advance / period).rounded()
                    // An unmoved explicit start cannot confirm a rollover: the
                    // provider must publish the new period on both sides.
                    guard periods >= 1 else { return false }
                    if (28 * 86_400...31 * 86_400).contains(period) {
                        return advance >= periods * 28 * 86_400 - tolerance && advance <= periods * 31 * 86_400 + tolerance
                    }
                    return abs(advance - periods * period) <= tolerance
                }()
                let required = hasPassed
                    ? ResetAlarmPolicy.resetDriftTolerance
                    : max(ResetAlarmPolicy.resetDriftTolerance,
                          window.periodSeconds.map { $0 * ResetAlarmPolicy.earlyResetShareOfPeriod }
                              ?? ResetAlarmPolicy.earlyResetUnknownPeriod)
                // A provider that resets early may move the reset time by less
                // than `required`; the percentage jumping back up settles it.
                var climbed = false
                if let reading, let last = window.lastRemaining {
                    climbed = reading >= last + ResetAlarmPolicy.earlyResetRiseMargin
                }
                // A mid-window reset must move the end decisively — past the
                // period-share bound.  A smaller forward move plus a climb is
                // how a rolling window ages across a long gap (the Mac
                // asleep, MiniMax's five-hour meter):  the end slides once by
                // the whole gap and the percentage comes back with it, and
                // before any rolling evidence has had time to accumulate
                // that read as a vendor reset (CC-215, owner 2026-11-07:
                // 3:48 pm, 5:03 pm and later false MiniMax and Antigravity
                // 5h alerts).  Across a passed end the climb keeps settling
                // small early moves as before.
                // The deadline branch needs the quota to climb with it:  a
                // rolling window slides its end while usage ages out (CC-215),
                // and a stale or partially corrected deadline - the MiniMax
                // weekly deadline advancing only five days nine hours - adopts
                // silently.  After the end has passed, a deadline that
                // advanced a compatible full cadence, confirmed by an explicit
                // start when one is reported, proves a scheduled rollover on
                // its own;  a genuine refill with the end still ahead is
                // caught by the held-end courtesy and vendor-restore rules
                // below.
                // A courtesy reset that also rolls the window forward reissues
                // a fresh full period:  the new end sits one whole period from
                // now (a rolling climb leaves less than that) and the quota
                // came back by a restore-sized rise (owner 2026-10-08:  quota
                // restored before the window was due must alert).
                let freshPeriod = window.periodSeconds.map { period in
                    abs(reported.timeIntervalSince(readAt) - period)
                        <= ResetAlarmPolicy.resetDriftTolerance
                } ?? false
                let strongQuotaRestore = reading.flatMap { current in
                    window.lastRemaining.map { current >= $0 + ResetAlarmPolicy.vendorRestoreRise }
                } ?? false
                // A mid-window restore may also roll the window forward:  the
                // vendor reissues the period instead of holding it where it
                // was.  The evidence is the same shape the held-end rules
                // below trust, sized up — a restore-sized rise that lands
                // substantially restored.  A rolling slide cannot meet it:
                // its climb is gradual, so a single poll's rise past the
                // ceiling never carries a 30-point rise with it (CC-215's
                // false alerts moved a few points to a few tens of points
                // across the boundary, never thirty).  Owner 2026-11-07
                // (CC-218):  a reset that moved the window end was missed
                // entirely by the held-end rules.
                let rolledRestore = reading.flatMap { current in
                    window.lastRemaining.map {
                        current >= ResetAlarmPolicy.courtesyRestoreCeiling
                            && $0 <= ResetAlarmPolicy.courtesyRestoreCeiling
                            && current >= $0 + ResetAlarmPolicy.vendorRestoreRise
                    }
                } ?? false
                // A rolling window's end slides in step with the clock:
                // across any gap it advances by roughly the elapsed time, no
                // more - the rolling readers (MiniMax's five-hour and video
                // meters) recompute "resets in N seconds" every poll.  A real
                // reset moves the end by its own amount, independent of when
                // this Mac happened to read: a courtesy reset that reissues
                // the period lands the end one full period from the reset
                // moment, far more than the poll gap.  An end that advanced
                // by no more than the gap since the previous reading is the
                // rolling-window signature, so the early and mid-window reset
                // legs below must not claim it.  A reading without a
                // trustworthy gap cannot prove a slide, so the legs decide as
                // before.  The whole-cadence rollover leg is exempt: a
                // roll-immediately provider's end advances by whole periods
                // while the Mac sleeps, which is roughly the gap by
                // definition, and that leg is the accepted slept-through
                // behavior.
                // Both stamps must be real: a fallback `readAt` is Mac
                // processing time, not a provider-to-provider interval - the
                // same bar the mid-window rules below apply.
                let pollGap: TimeInterval?
                if observedAt != nil, let lastObserved = window.lastObservedAt {
                    pollGap = max(0, readAt.timeIntervalSince(lastObserved))
                } else {
                    pollGap = nil
                }
                // In step means in step: the end advanced by roughly the
                // elapsed gap - not far less (a real reset late in a long
                // sleep) and not far more (a reissue seen at the next poll).
                let slidWithTheClock = pollGap.map {
                    $0 > 0 && jump > 0 && abs(jump - $0) <= ResetAlarmPolicy.resetDriftTolerance
                } ?? false
                let forwardJump = (jump > required && climbed && (hasPassed || !slidWithTheClock))
                    || (nearOrPastBoundary && advancedFullCadence && explicitStartConfirmsPeriod)
                    || (!hasPassed && !slidWithTheClock && freshPeriod && strongQuotaRestore)
                    || (!hasPassed && !slidWithTheClock && rolledRestore)
                if forwardJump {
                    isReset = true
                    // When the window had *not* reached its own scheduled end,
                    // any reset is an early / mid-cycle vendor restore rather than
                    // an ordinary rollover unless it is a cadence rollover within
                    // drift tolerance of the scheduled boundary.
                    if !hasPassed && !(nearOrPastBoundary && advancedFullCadence && explicitStartConfirmsPeriod) {
                        isMidWindow = true
                    }
                    nextResetAt = reported
                } else if jump > -ResetAlarmPolicy.resetDriftTolerance || reported > readAt {
                    // Jitter, or a correction to a reset still ahead: follow it
                    // so slow drift never adds up to a false reset.
                    nextResetAt = reported
                }
            }
            // A vendor that hands a cap back does not roll the window: the period end
            // stays exactly where it was while the quota jumps.  By the time
            // this Mac reads again, that end is usually in the past — a laptop
            // asleep, a slow poll, a wake-up later than usual — and the plain
            // period-end rule below then claims it without marking it as a
            // restore, so the event has to clear the near-cap bar to alert.
            // Usage that was never near the cap produced no alert at all, which
            // is what the owner reported (2026-10-06: "codex and claude just
            // reset usage caps tonight randomly and I didn't get an alert").
            //
            // The tell is the *shape*, not the clock: a large rise while the
            // reported end does not move forwards.  A rolling reader's end
            // advances with each poll, so an end that held still or went
            // backwards means the window did not roll and the quota did.
            //
            // Checked before the ordinary period-end rule, because that rule
            // would otherwise claim the same reading first and the event would
            // be mislabelled as a plain reset.
            if !isReset, hasPassed, let reading, let last = window.lastRemaining,
               reading >= last + ResetAlarmPolicy.vendorRestoreRise,
               let reportedEnd = observation.resetAt,
               reportedEnd <= previousReset + ResetAlarmPolicy.resetDriftTolerance {
                isReset = true
                // The scheduled reset boundary already passed: treat an
                // unchanged/stale reset timestamp as a clock/calendar reset
                // rather than an out-of-the-ordinary mid-cycle vendor reset.
                nextResetAt = observation.resetAt.flatMap { $0 > readAt ? $0 : nil } ?? window.periodResetAt
            }
            // The old period is over and the percentage went back up, even
            // though the reader has not published the next reset time yet.
            if !isReset, hasPassed,
               observation.resetAt.map({ $0 <= previousReset + ResetAlarmPolicy.resetDriftTolerance }) ?? true,
               let reading, let last = window.lastRemaining,
               reading >= last + ResetAlarmPolicy.earlyResetRiseMargin {
                isReset = true
                nextResetAt = observation.resetAt.flatMap { $0 > readAt ? $0 : nil }
            }
            // A reset that lands before the window's own end: a courtesy reset the
            // owner performed, or a vendor one, where the quota goes from
            // mostly spent to nearly untouched between two consecutive checks.
            //
            // Owner request 2026-10-08: "can't the app tell if usage suddenly
            // jumps to almost 100% available between 2 checks that there was a
            // reset, whether done by the system or by a reset the user was
            // allowed to optionally use?  Please alert for that since if you
            // don't know it was reset and they do a courtesy reset then you can
            // start using again."
            //
            // The answer has to be yes: the consequence of missing one is
            // working against a cap that no longer exists.
            //
            // `!hasPassed` is what keeps this from being a false-positive
            // machine.  A window that simply reached the end of its period also
            // goes from spent to full, and the owner's standing rule is that a
            // smaller window stays quiet unless it came near its cap — so the
            // scheduled rollover must not be caught here.  What this catches is
            // the case that is otherwise invisible: quota restored *before* the
            // window was due to end, which no amount of near-cap reasoning can
            // distinguish from "nothing happened".
            // A rolling window (MiniMax's five-hour and video meters) ages
            // usage out, so its percentage climbs from spent towards full
            // with the period end sliding ahead the whole way — no vendor
            // did anything (CC-215, owner 2026-11-07: the false MiniMax
            // vendor-reset alert).  A real restore holds the end where it
            // was, so a rise only counts when this reading proves the end
            // held; an end that jumped forward is the resetAt-jump branch
            // above, and an unknown end says nothing and stays quiet.
            // A real restore holds the end where it was:  not within a
            // tolerance a rolling slide fits inside, but still — a five
            // minute poll slides a rolling end about five minutes, so the
            // held bar is one minute (sentry + kody, PR #378).
            let reportedEndHeld = observation.resetAt.map {
                abs($0.timeIntervalSince(previousReset)) <= 60
            } ?? false
            if !isReset, !hasPassed, reportedEndHeld, let reading, let last = window.lastRemaining,
               reading >= ResetAlarmPolicy.courtesyRestoreFloor,
               last <= ResetAlarmPolicy.courtesyRestoreCeiling {
                isReset = true
                isMidWindow = true
                nextResetAt = observation.resetAt.flatMap { $0 > readAt ? $0 : nil } ?? window.periodResetAt
            }
            // Mid-window reset: a quota that jumps back up while the period
            // is still running.  Three ways to see it, and none of them
            // requires the quota to land at 100%:
            //  - the quota is handed back, which shows as a large rise against
            //    a period end that did not move.
            //  - the quota jumps to full from anything less.
            //  - the quota was nearly spent and is now nearly untouched.
            if !isReset, !hasPassed, let reading, let last = window.lastRemaining {
                // "Held still" and "slid with the clock" are two separate
                // questions, and asking them as two separate questions keeps
                // the verdict independent of how often this Mac happens to
                // refresh.
                //
                // A reader that reports "resets in N seconds" recomputes it
                // from the current time, so a rolling window's end advances in
                // step with the clock — by roughly the gap since the last
                // reading, at a 5-minute cadence or a 30-second one alike.
                // A vendor restore leaves the end on the same instant.  The
                // test is therefore a ratio, not an absolute bound: scaling
                // the bound by the poll gap instead would make the same
                // restore fire at a slow cadence and vanish at a fast one,
                // which is a property of when the owner happened to press
                // refresh rather than anything the provider said.
                let endMoved = observation.resetAt.map { abs($0.timeIntervalSince(previousReset)) }
                // A reading that omits its period end says nothing about it.
                // Unknown must not be read as "held still".
                let periodEndHeld = endMoved.map {
                    $0 <= ResetAlarmPolicy.resetDriftTolerance
                } ?? false
                // A reader that reports "resets in N seconds" recomputes it
                // from the current time, so a rolling window's end advances in
                // step with the clock — by roughly the gap since the last
                // reading, at a 5-minute cadence or a 30-second one alike.
                // A vendor restore leaves the end on the same instant.  The
                // test is a ratio rather than an absolute bound: scaling a
                // bound by the poll gap would make the same restore fire at a
                // slow cadence and vanish at a fast one, which is a property
                // of when the owner pressed refresh rather than of anything
                // the provider said.
                let slidWithTheClock: Bool
                if observedAt != nil, let lastObserved = window.lastObservedAt {
                    let gap = max(0, readAt.timeIntervalSince(lastObserved))
                    slidWithTheClock = gap > 0 && (endMoved ?? 0) * 2 >= gap
                } else {
                    // No trustworthy gap.  Either the reading carries no stamp,
                    // the previous one did not, or this stamp was rejected as
                    // too far in the future to be a real clock — and then
                    // `readAt` falls back to `now`, so the gap can collapse to
                    // zero and report "definitely did not slide" when the truth
                    // is "cannot tell".  In every one of those cases any
                    // movement at all disqualifies the reading.  The iOS
                    // companion sends `observedAt: nil` on every observation,
                    // which makes the unstamped case its ordinary path rather
                    // than an edge case: without it a rolling reader there
                    // could slide up to the whole drift tolerance per poll and
                    // still read as held still.
                    slidWithTheClock = (endMoved ?? 0) > 0
                }
                // All three carries share one evidence bar: a rise against
                // an end that slid with the clock is the window rolling, not
                // a restore (CC-215).  An unknown end cannot prove a restore.
                // A reading at or above 99.5% counts as full only when the
                // prior reading was below it by a real margin:  a sub-point
                // rounding wobble near full (99.4 to 99.6) is not a vendor
                // handing the quota back.
                let jumpedToFull = periodEndHeld && !slidWithTheClock
                    && reading >= 99.5 && last <= 99.5 - ResetAlarmPolicy.riseEpsilon
                let surgedMidWindow = periodEndHeld && !slidWithTheClock
                    && last < 80.0 && reading >= 95.0
                let quotaHandedBack = periodEndHeld && !slidWithTheClock
                    && reading >= last + ResetAlarmPolicy.vendorRestoreRise
                if jumpedToFull || surgedMidWindow || quotaHandedBack {
                    isReset = true
                    isMidWindow = true
                    nextResetAt = observation.resetAt.flatMap { $0 > readAt ? $0 : nil } ?? window.periodResetAt
                }
            }
        } else {
            if let reported = observation.resetAt, reported > readAt {
                // No period end known — adopt the first reset time still ahead.
                nextResetAt = reported
            }
            if let reading, let last = window.lastRemaining {
                let jumpedToFull = reading >= 99.5
                    && last <= 99.5 - ResetAlarmPolicy.riseEpsilon
                let surgedMidWindow = last < 80.0 && reading >= 95.0
                if jumpedToFull || surgedMidWindow {
                    isReset = true
                }
            }
        }

        // A mid-cycle rise is a vendor reset only when the quota actually came
        // back to near full.  Owner ruling 2026-10-20: "we shouldn't consider
        // it vendor reset unless it jumps up a large amount and we see it
        // actually at 97-100% or something".
        //
        // A rise that lands below the floor is not a refill.  A plan change
        // moves the allowance up without the vendor resetting anything, and
        // the owner was told "vendor reset" about one of those (Muse Code, 0%
        // to 75% the day the plan was upgraded).  The alarm still fires: what
        // changes is the name it is given, because the owner has to be able to
        // tell a refill from an upgrade.
        if isMidWindow {
            if let reading {
                // A rise is the only evidence that quota was handed back at
                // all.  A window whose reported reset time jumped early can
                // also be a window whose quota went down, and calling that a
                // plan change would tell the owner the quota rose when the
                // opposite happened.
                let rose = window.lastRemaining.map {
                    reading > $0 + ResetAlarmPolicy.riseEpsilon
                } ?? false
                if reading >= ResetAlarmPolicy.vendorRestoreLevel {
                    // It came back to near full: the vendor refilled it.
                    isVendorReset = true
                } else if rose {
                    // It rose, but not to near full.  The allowance is bigger
                    // than it was, so a change of plan is the likelier reason.
                    isPlanChange = true
                }
                // Below the floor with no rise at all: the quota fell or held
                // still.  That is neither a refill nor an upgrade, so it is
                // left as an ordinary period reading and named as one.
            } else {
                // No readable percentage, so the quota cannot be seen to come
                // back and this cannot be called a vendor reset.  An Antigravity
                // five-hour window under a spent weekly cap reports no
                // percentage on purpose, and its own reset time still moves, so
                // without this a window whose number is known to be a lie can
                // still raise a reset alarm.  Owner 2026-10-19:
                // "Antigravity is saying vendor reset 5h quota early while the
                // 7d is still at cap and unchanged".
                //
                // A window whose number must not be believed raises no alarm at
                // all.  Clearing the mid-cycle flag alone would let the
                // ordinary rollover path claim it and report a reset nobody can
                // confirm while the weekly underneath it is still spent.
                isMidWindow = false
                suppressAlarm = true
            }
        }

        let previous = window
        if isReset {
            window.periodResetAt = nextResetAt
            window.minimumRemaining = reading
            window.lastRemaining = reading
        } else {
            window.periodResetAt = nextResetAt
            if let reading {
                window.minimumRemaining = min(window.minimumRemaining ?? reading, reading)
                window.lastRemaining = reading
            }
        }
        if let periodStartAt = observation.periodStartAt {
            window.periodStartAt = periodStartAt
        }
        // Assigned unconditionally, so it always means "the stamp carried by the
        // previous reading" and is nil when that reading was unstamped.  Only
        // ever writing it on a stamped reading would leave a stale anchor
        // behind for as long as the provider went without one, which would
        // measure the gap below in spans longer than a single interval.
        window.lastObservedAt = observedAt
        state.windows[key] = window
        // The window's own state is remembered either way: the reset time
        // moved, and the next reading must not rediscover the same reset.
        // What is withheld is the alarm.
        if suppressAlarm { return nil }
        guard isReset else { return nil }
        return Transition(observation: observation,
                          previous: previous,
                          isMidWindow: isMidWindow,
                          isPlanChange: isPlanChange,
                          isVendorReset: isVendorReset)
    }

    // MARK: Largest window

    /// The longest known period among this provider's windows in this scope:
    /// the ones in this batch, plus any seen recently, so a refresh that
    /// happens to miss the weekly window does not promote the five-hour one.
    private func largestPeriod(groupKey: String, batch: [ResetAlarmObservation], now: Date) -> TimeInterval? {
        var periods = batch.compactMap(\.periodSeconds)
        let prefix = groupKey + "|"
        for (key, window) in state.windows where key.hasPrefix(prefix) {
            guard now.timeIntervalSince(window.lastSeenAt) <= ResetAlarmPolicy.largestMemory,
                  let period = window.periodSeconds else { continue }
            periods.append(period)
        }
        return periods.max()
    }

    /// A window with a known period is the largest when nothing longer is
    /// known.  A window whose period is unknown is the largest only when no
    /// window of the provider has a known period — a lone plan meter.
    static func isLargest(_ period: TimeInterval?, largestPeriod: TimeInterval?) -> Bool {
        guard let largestPeriod else { return true }
        guard let period else { return false }
        return period >= largestPeriod - 1
    }

    // MARK: Bookkeeping

    private func alreadyFired(key: String, periodResetAt: Date?) -> Bool {
        state.recentFires.contains { fire in
            guard fire.key == key else { return false }
            switch (fire.periodResetAt, periodResetAt) {
            case let (a?, b?):
                return abs(a.timeIntervalSince(b)) <= ResetAlarmPolicy.resetDriftTolerance
            default:
                return false
            }
        }
    }

    private mutating func prune(now: Date) {
        state.windows = state.windows.filter {
            now.timeIntervalSince($0.value.lastSeenAt) <= ResetAlarmPolicy.retention
        }
        state.recentFires.removeAll { now.timeIntervalSince($0.firedAt) > ResetAlarmPolicy.retention }
    }
}

/// Classifies consecutive usage-history samples into scheduled clock/calendar
/// resets versus genuine mid-cycle vendor resets or likely plan changes.
public enum HistoryResetClassifier {
    public struct Classification: Equatable, Sendable {
        public let isScheduledReset: Bool
        public let isVendorReset: Bool
        public let isPlanChange: Bool
    }

    public static func classify(
        observedAt: Date,
        remainingPercent: Double,
        resetAt: Date?,
        periodStart: Date?,
        previousObservedAt: Date?,
        previousRemainingPercent: Double?,
        previousResetAt: Date?,
        previousPeriodStart: Date?
    ) -> Classification {
        let scheduledByResetAt = previousResetAt.map { oldReset in
            observedAt >= oldReset.addingTimeInterval(-ResetAlarmPolicy.resetDriftTolerance)
                && (previousObservedAt.map { oldReset > $0 } ?? true)
                && (
                    observedAt >= oldReset.addingTimeInterval(-60)
                    || resetAt.map { $0 > oldReset.addingTimeInterval(ResetAlarmPolicy.resetDriftTolerance) } ?? false
                )
        } ?? false
        let scheduledByPeriodStart = previousPeriodStart != nil && periodStart != nil && previousPeriodStart != periodStart
        let isScheduledReset = scheduledByResetAt || scheduledByPeriodStart
        guard !isScheduledReset else {
            return Classification(isScheduledReset: true, isVendorReset: false, isPlanChange: false)
        }
        guard let lastPercent = previousRemainingPercent, let oldReset = previousResetAt else {
            return Classification(isScheduledReset: false, isVendorReset: false, isPlanChange: false)
        }
        guard observedAt < oldReset.addingTimeInterval(-ResetAlarmPolicy.resetDriftTolerance) else {
            return Classification(isScheduledReset: false, isVendorReset: false, isPlanChange: false)
        }
        let slidWithTheClock: Bool = {
            guard let newReset = resetAt, newReset > oldReset, let prevTime = previousObservedAt else {
                return false
            }
            let gap = max(0, observedAt.timeIntervalSince(prevTime))
            let moved = newReset.timeIntervalSince(oldReset)
            return gap > 0 && abs(moved - gap) <= ResetAlarmPolicy.resetDriftTolerance
        }()
        guard !slidWithTheClock else {
            return Classification(isScheduledReset: false, isVendorReset: false, isPlanChange: false)
        }
        let jumpedToFull = remainingPercent >= 99.5 && lastPercent < 98.0
        let surgedMidWindow = lastPercent < 80.0 && remainingPercent >= 95.0
        let quotaHandedBack = remainingPercent >= lastPercent + ResetAlarmPolicy.vendorRestoreRise
        let resetDateJumpedEarly = resetAt.map { newReset in
            newReset > oldReset.addingTimeInterval(ResetAlarmPolicy.resetDriftTolerance)
        } ?? false
        let quotaIncreased = remainingPercent >= lastPercent + 5.0
        let endHeld = resetAt.map {
            abs($0.timeIntervalSince(oldReset)) <= ResetAlarmPolicy.resetDriftTolerance
        } ?? false
        let roseMidWindow = endHeld && (
            remainingPercent >= lastPercent + 15.0 || jumpedToFull || surgedMidWindow || quotaHandedBack
        )
        let rose = roseMidWindow || (resetDateJumpedEarly && quotaIncreased)
        guard rose else {
            return Classification(isScheduledReset: false, isVendorReset: false, isPlanChange: false)
        }
        let isVendorReset = remainingPercent >= ResetAlarmPolicy.vendorRestoreLevel
        return Classification(isScheduledReset: false, isVendorReset: isVendorReset, isPlanChange: !isVendorReset)
    }


    /// Display-only classification for the history panels. Alarm scheduling
    /// keeps its own rules. A known previous deadline is required to present
    /// a refill as early; the readings cannot establish who triggered it.
    public enum DisplayEvent: Equatable, Sendable {
        case earlyReset, nominalRefresh, likelyPlanChange
    }

    public static func displayEvent(previous: AnomalyDetector.Sample?,
                                    current: AnomalyDetector.Sample) -> DisplayEvent? {
        guard let previous,
              previous.providerKey == current.providerKey,
              previous.windowId == current.windowId,
              previous.accountKey == current.accountKey,
              previous.observedAt < current.observedAt,
              let before = previous.remainingPercent,
              let after = current.remainingPercent,
              (0...100).contains(before), (0...100).contains(after) else { return nil }

        let expected = previous.resetAt.flatMap { $0 > previous.observedAt ? $0 : nil }
        let early = expected.map {
            current.observedAt < $0.addingTimeInterval(-ResetAlarmPolicy.resetDriftTolerance)
        } ?? false
        let result = classify(
            observedAt: current.observedAt, remainingPercent: after,
            resetAt: current.resetAt, periodStart: early ? nil : current.periodStart,
            previousObservedAt: previous.observedAt, previousRemainingPercent: before,
            previousResetAt: expected, previousPeriodStart: early ? nil : previous.periodStart
        )
        if early {
            // Providers can change the period anchor as part of the reset.
            // This is early if it replenished quota before the old deadline.
            let startedEarly = current.periodStart.map {
                $0 > previous.observedAt && $0 <= current.observedAt && $0 != previous.periodStart
            } ?? false
            if result.isVendorReset ||
                (startedEarly && after >= ResetAlarmPolicy.vendorRestoreLevel && after >= before + 5) {
                return .earlyReset
            }
            return result.isPlanChange ? .likelyPlanChange : nil
        }
        return result.isScheduledReset ? .nominalRefresh : nil
    }
}
