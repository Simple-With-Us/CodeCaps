import Foundation

/// Pure parser for the two places Claude Code stores its OAuth credential.
///
/// Claude Code writes the live token to
/// `~/.claude/.credentials.json` on disk, and macOS also stores an item under
/// `service = "Claude Code-credentials"` in the login Keychain.  Both shapes
/// look the same: a top-level dict that may carry the OAuth record directly,
/// or carry it nested under `claudeAiOauth`.  Either way, the record needs
/// `accessToken` (or `access_token`) and an `expiresAt` that is still in the
/// future — anything else is treated as "no usable credential", and the caller
/// decides whether to surface a re-authorisation prompt or a signed-out
/// message.
///
/// The parser is split out from `LocalQuotaReader` so the JSON shape can be
/// covered by unit tests without standing up a real Keychain or file on disk.
public enum ClaudeOAuthParser {
    /// Returns the OAuth record from `root` if it is present, well-formed,
    /// and unexpired; `nil` otherwise.  `now` is injectable so tests do not
    /// need to mock the clock.
    public static func validOAuth(in root: [String: Any], now: Date) -> [String: Any]? {
        let value = oauthRecord(in: root)
        guard firstString(value, ["accessToken", "access_token"]) != nil else { return nil }
        if let expiry = firstTimestamp(value, ["expiresAt", "expires_at"]),
           let date = parseDate(expiry), date <= now { return nil }
        return value
    }

    /// Whether `root` holds a login that has expired but can still be renewed
    /// by Claude Code itself: an access token is present, its `expiresAt` has
    /// passed, and a non-empty refresh token exists whose own expiry (when
    /// recorded) is still ahead.  Claude Code only refreshes its 8-hour access
    /// token while a session runs, so an idle owner lands here.  Returns only a
    /// Bool — no token value ever leaves the parser.
    public static func isRenewable(in root: [String: Any], now: Date) -> Bool {
        let value = oauthRecord(in: root)
        guard firstString(value, ["accessToken", "access_token"]) != nil,
              firstString(value, ["refreshToken", "refresh_token"]) != nil,
              let expiry = firstTimestamp(value, ["expiresAt", "expires_at"]),
              let expiryDate = parseDate(expiry), expiryDate <= now else { return false }
        if let refreshExpiry = firstTimestamp(value, ["refreshTokenExpiresAt", "refresh_token_expires_at"]),
           let refreshDate = parseDate(refreshExpiry), refreshDate <= now { return false }
        return true
    }

    /// Whether Claude Code may be asked to refresh after Anthropic rejected the
    /// access token on a usage call.  Unlike `isRenewable`, the access token
    /// may still be unexpired locally when the server rotated or revoked it
    /// early; a non-empty refresh token is enough to try one renewal run.
    public static func canRenewAfterUsageRejection(in root: [String: Any], now: Date) -> Bool {
        let value = oauthRecord(in: root)
        guard firstString(value, ["accessToken", "access_token"]) != nil,
              firstString(value, ["refreshToken", "refresh_token"]) != nil else { return false }
        if let refreshExpiry = firstTimestamp(value, ["refreshTokenExpiresAt", "refresh_token_expires_at"]),
           let refreshDate = parseDate(refreshExpiry), refreshDate <= now { return false }
        return true
    }

    /// Whether a login should be renewed ahead of its expiry:  it carries
    /// an access token and a refresh token, its access expiry falls within
    /// `margin` of `now` (or has already passed), and its refresh expiry,
    /// when the record carries one, is still ahead.  Renewing inside the
    /// margin keeps the stored login valid at every moment another reader
    /// loads it, and the grant runs while the old access token still
    /// works; after a grant the expiry moves hours ahead, so this gate
    /// fires at most once per token lifetime.
    public static func renewalDue(in root: [String: Any], now: Date, within margin: TimeInterval) -> Bool {
        let value = oauthRecord(in: root)
        guard firstString(value, ["accessToken", "access_token"]) != nil,
              firstString(value, ["refreshToken", "refresh_token"]) != nil,
              let expiry = firstTimestamp(value, ["expiresAt", "expires_at"]),
              let date = parseDate(expiry) else { return false }
        guard date <= now.addingTimeInterval(margin) else { return false }
        if let refreshExpiry = firstTimestamp(value, ["refreshTokenExpiresAt", "refresh_token_expires_at"]),
           let refreshDate = parseDate(refreshExpiry), refreshDate <= now { return false }
        return true
    }

    /// The resolved OAuth record for a credentials root, under the
    /// mixed-record policy documented at `oauthRecord(in:)`.  This is the
    /// one resolution every consumer uses — the read path through the
    /// eligibility checks above, the credential renewer through this
    /// accessor — so no consumer resolves the two shapes its own way.
    /// The result is empty when no record is usable: no access token
    /// anywhere, or two complete records whose access tokens conflict.
    public static func resolvedRecord(in root: [String: Any]) -> [String: Any] {
        oauthRecord(in: root)
    }

    /// Which shape the stored record in `root` takes.  Value-free by
    /// construction — the result names a shape and nothing else — so the
    /// read path can log it at the read boundary and a shape mismatch is
    /// never mistaken for a signed-out user (CC-262).
    public enum RecordShape: String, Sendable {
        /// The record is carried by the `claudeAiOauth` wrapper alone.
        case nested
        /// The record is carried at the root of the stored dictionary alone.
        case flat
        /// Both places carry the record and they agree — the same access
        /// token — so the two shapes read as one record.
        case mixed
        /// Both places carry a complete record and the access tokens
        /// differ.  No record is usable; the store disagrees with itself
        /// and no consumer may silently pick one side.
        case conflicting
        /// Neither place carries an OAuth record.
        case absent
    }

    /// The shape of the record in `root`, resolved by the same
    /// mixed-record policy `oauthRecord(in:)` applies: a wrapper counts
    /// only when it carries an access token of its own, so an empty or
    /// tokenless wrapper beside a valid flat record reports `flat`, and
    /// two complete records report `mixed` when they agree and
    /// `conflicting` when they do not.
    public static func recordShape(in root: [String: Any]) -> RecordShape {
        let nested = root["claudeAiOauth"] as? [String: Any]
        let nestedToken = nested.flatMap { firstString($0, ["accessToken", "access_token"]) }
        let flatToken = firstString(root, ["accessToken", "access_token"])
        if let nestedToken, let flatToken {
            return nestedToken == flatToken ? .mixed : .conflicting
        }
        if nestedToken != nil { return .nested }
        if flatToken != nil { return .flat }
        return .absent
    }

    /// Decodes the raw JSON bytes of a credentials file (or a Keychain
    /// payload) into a dictionary, returning `nil` for anything that is not
    /// valid JSON.  Caps the input size so a hostile file cannot make the
    /// parser allocate without bound.
    public static func parse(_ data: Data) -> [String: Any]? {
        guard data.count <= 1_048_576 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: - Helpers (kept file-local; the parser is small enough that
    // duplicating them is cheaper than threading them through a shared file.)

    /// The one OAuth record in `root`, under the mixed-record policy every
    /// consumer of the stored credential shares — this parser for the read
    /// path, `ClaudeOAuthRefresh` for renewal, and the Usage-Monitor
    /// collector (UM-1705), which enforces the same rules:
    ///
    /// - Each side's access token is resolved independently: the record
    ///   nested under `claudeAiOauth`, and the record the root itself
    ///   carries flat.
    /// - A wrapper carrying no access token — empty, tokenless, or not a
    ///   dictionary at all — never shadows a valid flat record.
    /// - Both sides carry an access token and the tokens agree: the two
    ///   shapes are one record, read with the token record's fields first
    ///   and the other shape's fields filling the gaps — the fallback
    ///   order the collector applies to expiry and plan type.
    /// - Both sides carry an access token and the tokens differ: the
    ///   store holds two complete records naming different credentials,
    ///   and no record is usable.  The resolution is empty — never a
    ///   silent choice of one side — and `recordShape(in:)` reports the
    ///   store as `conflicting`, a defined failure distinct from a
    ///   missing credential.
    /// - Exactly one side carries an access token: that side's record,
    ///   with the other side's fields filling its gaps the same way.
    ///
    /// Every eligibility decision above runs on this resolved record, so
    /// usable, renewable and rejected-token cases are decided the same way
    /// whatever shape — or mixture of shapes — the record was stored in.
    private static func oauthRecord(in root: [String: Any]) -> [String: Any] {
        let nested = root["claudeAiOauth"] as? [String: Any]
        let nestedToken = nested.flatMap { firstString($0, ["accessToken", "access_token"]) }
        let flatToken = firstString(root, ["accessToken", "access_token"])
        if let nestedToken, let flatToken, nestedToken != flatToken {
            return [:]
        }
        if let nested, nestedToken != nil {
            return merged(primary: nested, fallback: root)
        }
        if flatToken != nil {
            return merged(primary: root, fallback: nested ?? [:])
        }
        return [:]
    }

    /// The spellings of the record's logical fields, camelCase first.
    /// A stored record may spell a field either way, and the two shapes
    /// of a mixed record may spell the same field differently.
    private static let logicalFields: [[String]] = [
        ["accessToken", "access_token"],
        ["refreshToken", "refresh_token"],
        ["expiresAt", "expires_at"],
        ["refreshTokenExpiresAt", "refresh_token_expires_at"],
        ["subscriptionType", "subscription_type"],
        ["rateLimitTier", "rate_limit_tier"],
    ]

    /// `primary`'s fields over `fallback`'s, resolved per logical field:
    /// the record that carries the access token decides a field whenever
    /// it carries any spelling of it, and the other shape only fills the
    /// fields it lacks entirely.  Merging raw keys instead would let
    /// both spellings of one field survive — a fallback `expiresAt`
    /// shadowing the primary's `expires_at` purely because the readers
    /// check the camelCase spelling first.  The Usage-Monitor collector
    /// reads both of the primary record's spellings before any fallback
    /// field (UM-1705); resolving the merge at the logical-field level
    /// gives every consumer of the resolved record the same rule, for
    /// the expiry and refresh fields as much as for the token itself.
    /// The `claudeAiOauth` wrapper key itself is never part of the
    /// resolved record.
    private static func merged(primary: [String: Any], fallback: [String: Any]) -> [String: Any] {
        var result = fallback
        result.removeValue(forKey: "claudeAiOauth")
        for group in logicalFields where group.contains(where: { primary[$0] != nil }) {
            for key in group {
                result.removeValue(forKey: key)
            }
        }
        for (key, value) in primary where key != "claudeAiOauth" {
            result[key] = value
        }
        return result
    }

    private static func firstString(_ root: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let string = root[key] as? String,
               !string.contains("\r"), !string.contains("\n"),
               !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return string.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func firstTimestamp(_ root: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let string = root[key] as? String,
               !string.isEmpty { return string }
            if let number = root[key] as? NSNumber,
               CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite {
                return String(number.doubleValue)
            }
        }
        return nil
    }

    /// Parses the expiry timestamp the way Claude Code writes it.  ISO 8601
    /// first (with or without fractional seconds), then a bare Unix timestamp
    /// in seconds or milliseconds.  Anything above 1e10 is taken as ms and
    /// divided by 1000, matching the `LocalQuotaReader.validTimestamp` rule
    /// that distinguishes "year 2286 in seconds" (clearly invalid) from
    /// "year 2001 in milliseconds" (clearly a real timestamp).
    private static func parseDate(_ value: String) -> Date? {
        if let date = isoFormatter.date(from: value) { return date }
        if let date = isoFormatterWithFraction.date(from: value) { return date }
        if let seconds = Double(value), seconds.isFinite {
            if abs(seconds) > 10_000_000_000 { return Date(timeIntervalSince1970: seconds / 1000) }
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let isoFormatterWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
