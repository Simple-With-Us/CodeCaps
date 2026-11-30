import Foundation

/// Reads the npm `antigravity-usage` reader's own saved login, exactly the
/// way the installed package (v0.2.9) resolves it.
///
/// Why this exists: CodeCaps used to decide "is the user signed in to
/// Antigravity?" by asking whether one hard-coded file existed —
/// `~/Library/Application Support/antigravity-usage/tokens.json`.  That file
/// is the package's LEGACY path.  A successful `antigravity-usage login`
/// stores a token that carries the Google account's email, and the package
/// writes such a token to the PER-ACCOUNT path
/// `…/antigravity-usage/accounts/<email>/tokens.json`, recording the active
/// account in `…/antigravity-usage/config.json`.  So the legacy file is
/// absent for every modern sign-in, and CodeCaps concluded the reader was
/// signed out on every tick: the owner was told to sign in again minutes
/// after signing in, and the Antigravity rows fell back to "unavailable"
/// (owner, 2026-11-30).
///
/// The package resolves its own login in this order (dist/index.js,
/// `loadTokens()` / `hasTokens()`): the active account's token file, then the
/// legacy file.  This type mirrors that order, and also reads the token's
/// state so a token the CLI can still refresh is never mistaken for a
/// missing one.
public enum AntigravityCredentialStore {
    /// What the package's own saved login can support.
    public enum State: Equatable, Sendable {
        /// No saved login at all: the reader has nothing to refresh, and the
        /// only way forward is an interactive sign-in the app must not start.
        case none
        /// A saved login whose access token has expired but which still
        /// carries a refresh token.  The CLI refreshes it silently over HTTPS,
        /// so the reader may run.
        case renewable
        /// A saved login with a live access token.
        case valid

        /// Whether the reader may be spawned at all.
        public var permitsReading: Bool { self != .none }
    }

    /// The package's config directory on macOS.
    public static func configDirectory(homeDirectory: URL) -> URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("antigravity-usage", isDirectory: true)
    }

    /// The account the package will use when no account is named: the active
    /// one it recorded in `config.json`.
    public static func activeAccount(homeDirectory: URL) -> String? {
        let path = configDirectory(homeDirectory: homeDirectory)
            .appendingPathComponent("config.json", isDirectory: false).path
        guard let object = readJSONObject(atPath: path) else { return nil }
        guard let account = (object["activeAccount"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !account.isEmpty else { return nil }
        return account
    }

    /// The state of the package's saved login for this Mac.
    ///
    /// The active account wins, exactly as the package's own `loadTokens()`
    /// does; when `config.json` names none, any account with a usable token
    /// counts, so a first sign-in that has not recorded an active account yet
    /// is still recognized.
    public static func state(homeDirectory: URL) -> State {
        let directory = configDirectory(homeDirectory: homeDirectory)
        if let active = activeAccount(homeDirectory: homeDirectory),
           let state = state(ofTokensAt: accountTokensPath(directory: directory, account: active).path) {
            return state
        }
        if let state = state(ofTokensAt: directory.appendingPathComponent("tokens.json", isDirectory: false).path) {
            return state
        }
        // No active account (or its file is gone): any account with a usable
        // token is a saved login the package can use.
        if let accounts = try? FileManager.default.contentsOfDirectory(
            at: directory.appendingPathComponent("accounts", isDirectory: true),
            includingPropertiesForKeys: nil) {
            for account in accounts where account.hasDirectoryPath {
                if let state = state(ofTokensAt: account.appendingPathComponent("tokens.json", isDirectory: false).path) {
                    return state
                }
            }
        }
        return .none
    }

    /// The token file for one account, using the package's own file-name
    /// rule (every character outside ASCII `a-z A-Z 0-9 @ . _ -` becomes `_`).
    static func accountTokensPath(directory: URL, account: String) -> URL {
        let safe = account.map { character -> Character in
            character.isASCII && (character.isLetter || character.isNumber) || "@._-".contains(character) ? character : "_"
        }
        return directory
            .appendingPathComponent("accounts", isDirectory: true)
            .appendingPathComponent(String(safe), isDirectory: true)
            .appendingPathComponent("tokens.json", isDirectory: false)
    }

    /// The state of one token file, or `nil` when there is no usable token
    /// there.  A file that cannot be parsed, or that carries no access token,
    /// is treated as no login: the package would refuse to use it too.
    static func state(ofTokensAt path: String) -> State? {
        guard let object = readJSONObject(atPath: path) else { return nil }
        let accessToken = (object["accessToken"] as? String) ?? (object["access_token"] as? String) ?? ""
        guard !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let refreshToken = (object["refreshToken"] as? String) ?? (object["refresh_token"] as? String) ?? ""
        let expiresAt = (object["expiresAt"] as? Double) ?? (object["expires_at"] as? Double)
        guard let expiresAt else { return .valid }
        // The package stores epoch milliseconds; a seconds value is the other
        // common spelling, and both are read as the instant they name.
        let milliseconds = expiresAt > 100_000_000_000 ? expiresAt : expiresAt * 1000
        let expires = Date(timeIntervalSince1970: milliseconds / 1000)
        if expires > Date() { return .valid }
        // Expired, but the package can refresh it silently over HTTPS.
        return refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .renewable
    }

    /// A bounded read of one small JSON file.  A credential file is never
    /// large; a bigger one is refused rather than loaded.
    private static func readJSONObject(atPath path: String) -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              data.count <= 1_048_576 else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }
}
