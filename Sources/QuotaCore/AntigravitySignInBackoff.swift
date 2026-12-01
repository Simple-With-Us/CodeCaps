import Foundation

/// Remembers that the Antigravity IDE CLI asked for a sign-in, so a refresh
/// stops asking.
///
/// The CLI can only read its quota with a saved login.  When it has none it
/// says so and starts the interactive flow, which is the owner's to finish.
/// A background refresh must not start that flow, and it must not keep
/// asking either:  the owner was told to sign in again minutes after signing
/// in, because every three-minute tick raised the same request (owner,
/// 2026-11-30).
///
/// So the request is recorded once, and the helper is left alone for the
/// interval.  The Antigravity quota then comes from the running IDE's own
/// language server, and the weekly reading returns on its own once the owner
/// has finished the sign-in outside CodeCaps.
///
/// A helper that merely could not answer -- a slow CLI, a crash -- is a
/// different thing, and it is kept apart:  it is not reported as a sign-in
/// (the owner would run a sign-in that was never asked for), but the helper
/// is still left alone for a few minutes so a broken helper is not respawned
/// on every tick.
public final class AntigravitySignInBackoff: @unchecked Sendable {
    /// The process-wide instance:  every reader on this Mac shares it, so one
    /// sign-in request is one request and not one per reader.
    public static let shared = AntigravitySignInBackoff()

    private let lock = NSLock()
    private var lastAsked: Date?
    private var lastUnanswered: Date?
    private let interval: TimeInterval
    private let unansweredInterval: TimeInterval

    public init(interval: TimeInterval = 60 * 60, unansweredInterval: TimeInterval = 5 * 60) {
        self.interval = interval
        self.unansweredInterval = unansweredInterval
    }

    /// Whether the helper may be asked for its quota again.
    public func mayProbe(now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let lastAsked, now.timeIntervalSince(lastAsked) < interval { return false }
        if let lastUnanswered, now.timeIntervalSince(lastUnanswered) < unansweredInterval { return false }
        return true
    }

    /// Records that the helper asked for a sign-in.
    public func noteSignInAsked(now: Date) {
        lock.lock()
        lastAsked = now
        lock.unlock()
    }

    /// Records that the helper could not answer, without it having asked for
    /// a sign-in.
    public func noteUnanswered(now: Date) {
        lock.lock()
        lastUnanswered = now
        lock.unlock()
    }

    /// Whether a sign-in was asked for and is still unanswered, so the app
    /// can say what is missing instead of reporting the platform as broken.
    public func wantsSignIn(now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let lastAsked else { return false }
        return now.timeIntervalSince(lastAsked) < interval
    }
}
