import Foundation
import XCTest
@testable import QuotaCore

/// The npm `antigravity-usage` reader's own saved login, resolved the way the
/// installed package (v0.2.9) resolves it.
///
/// The package writes a token that carries the Google account's email to the
/// PER-ACCOUNT path `…/antigravity-usage/accounts/<email>/tokens.json`, and
/// keeps the legacy `…/tokens.json` only for a token with no email.  CodeCaps
/// used to ask about the legacy path alone, so every modern sign-in looked
/// like no sign-in at all: the owner was told to sign in again minutes after
/// signing in, and the Antigravity rows read "unavailable" (owner,
/// 2026-11-30).
final class AntigravityCredentialStoreTests: XCTestCase {
    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func write(_ json: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
    }

    private func tokens(access: String, refresh: String?, expiresAt: Double?) -> String {
        var fields = ["\"accessToken\": \"\(access)\""]
        if let refresh { fields.append("\"refreshToken\": \"\(refresh)\"") }
        if let expiresAt { fields.append("\"expiresAt\": \(expiresAt)") }
        return "{" + fields.joined(separator: ", ") + "}"
    }

    /// A sign-in that wrote the active account's file is a saved login, even
    /// though the legacy file is absent.
    func testActiveAccountTokensAreASavedLogin() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = AntigravityCredentialStore.configDirectory(homeDirectory: home)
        try write(#"{"activeAccount": "jay@example.com"}"#,
                  at: directory.appendingPathComponent("config.json"))
        try write(tokens(access: "abc", refresh: "r", expiresAt: nil),
                  at: AntigravityCredentialStore.accountTokensPath(directory: directory, account: "jay@example.com"))

        XCTAssertEqual(AntigravityCredentialStore.activeAccount(homeDirectory: home), "jay@example.com")
        XCTAssertEqual(AntigravityCredentialStore.state(homeDirectory: home), .valid)
    }

    /// An expired access token the package can still refresh is a saved
    /// login:  the CLI renews it silently over HTTPS.
    func testExpiredTokenWithARefreshTokenIsRenewable() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = AntigravityCredentialStore.configDirectory(homeDirectory: home)
        try write(#"{"activeAccount": "jay@example.com"}"#,
                  at: directory.appendingPathComponent("config.json"))
        try write(tokens(access: "abc", refresh: "r", expiresAt: 1_600_000_000_000),
                  at: AntigravityCredentialStore.accountTokensPath(directory: directory, account: "jay@example.com"))

        XCTAssertEqual(AntigravityCredentialStore.state(homeDirectory: home), .renewable)
    }

    /// An expired token with no refresh token is no login at all:  the package
    /// would refuse it, so the reader must not spawn.
    func testExpiredTokenWithoutARefreshTokenIsNoLogin() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = AntigravityCredentialStore.configDirectory(homeDirectory: home)
        try write(#"{"activeAccount": "jay@example.com"}"#,
                  at: directory.appendingPathComponent("config.json"))
        try write(tokens(access: "abc", refresh: nil, expiresAt: 1_600_000_000_000),
                  at: AntigravityCredentialStore.accountTokensPath(directory: directory, account: "jay@example.com"))

        XCTAssertEqual(AntigravityCredentialStore.state(homeDirectory: home), .none)
    }

    /// A file the package cannot read is no login.
    func testUnparsableTokenFileIsNoLogin() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = AntigravityCredentialStore.configDirectory(homeDirectory: home)
        try write("not json at all", at: directory.appendingPathComponent("tokens.json"))

        XCTAssertEqual(AntigravityCredentialStore.state(homeDirectory: home), .none)
    }

    /// The legacy path still counts, for a token with no account email.
    func testLegacyTokenFileIsStillASavedLogin() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = AntigravityCredentialStore.configDirectory(homeDirectory: home)
        try write(tokens(access: "abc", refresh: "r", expiresAt: nil),
                  at: directory.appendingPathComponent("tokens.json"))

        XCTAssertEqual(AntigravityCredentialStore.state(homeDirectory: home), .valid)
    }

    /// A first sign-in that has not recorded an active account yet is still
    /// recognized through any account directory.
    func testAnyAccountCountsWhenNoActiveAccountIsRecorded() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = AntigravityCredentialStore.configDirectory(homeDirectory: home)
        try write(tokens(access: "abc", refresh: "r", expiresAt: nil),
                  at: AntigravityCredentialStore.accountTokensPath(directory: directory, account: "other@example.com"))

        XCTAssertNil(AntigravityCredentialStore.activeAccount(homeDirectory: home))
        XCTAssertEqual(AntigravityCredentialStore.state(homeDirectory: home), .valid)
    }

    /// No store at all is no login.
    func testNoStoreIsNoLogin() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertEqual(AntigravityCredentialStore.state(homeDirectory: home), .none)
    }
}
