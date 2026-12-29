import Foundation
import XCTest
@testable import QuotaCore

/// CC-263:  CodeCaps reads Claude Code's saved login and leaves every write and
/// renewal of it to Claude Code.  No test here touches a real Keychain.
final class ClaudeLoginReadOnlyTests: XCTestCase {
    private static let ownItem = ["find-generic-password", "-s", "Claude Code-credentials", "-a", "someone", "-w"]
    private static let anyItem = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]

    /// Runs the read against canned answers and returns what it asked for.
    private func read(_ answers: [SecurityCLIOutcome]) -> (outcome: SecurityCLIOutcome, commands: [[String]]) {
        var remaining = answers
        var commands: [[String]] = []
        let outcome = ClaudeCredentialSource.readClaudeLogin(account: "someone") { command in
            commands.append(command.arguments)
            return remaining.removeFirst()
        }
        return (outcome, commands)
    }

    func testTheUsersOwnItemIsReadFirst() {
        let login = Data("login".utf8)
        let result = read([.found(login)])
        XCTAssertEqual(result.outcome, .found(login))
        XCTAssertEqual(result.commands, [Self.ownItem])
    }

    func testTheReadWithoutAnAccountRunsOnlyWhenTheUserHasNoItem() {
        let other = Data("other".utf8)
        let result = read([.notFound, .found(other)])
        XCTAssertEqual(result.outcome, .found(other))
        XCTAssertEqual(result.commands, [Self.ownItem, Self.anyItem])
    }

    func testARefusedOrFailedReadOfTheUsersItemDoesNotFallBack() {
        for answer in [SecurityCLIOutcome.denied, .timedOut, .failed] {
            let result = read([answer])
            XCTAssertEqual(result.outcome, answer)
            XCTAssertEqual(result.commands, [Self.ownItem])
        }
    }

    /// Without `USER`, Claude Code may look its login up under another
    /// account.  A stand-in `claude` records what the real child was given.
    func testTheClaudeRenewalRunGivesTheChildTheUserName() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("codecaps-login-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appendingPathComponent("claude")
        try Data("#!/bin/sh\nprintf '%s' \"$USER\" > \"$HOME/seen-user\"\n".utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)

        await LocalQuotaReader.makeClaudeCodeRenewalRun(homeDirectory: home)()

        let seen = try String(contentsOf: home.appendingPathComponent("seen-user"), encoding: .utf8)
        XCTAssertEqual(seen, NSUserName())
    }

    /// `security add-generic-password`, given the secret at its prompt, keeps
    /// the first 128 bytes and exits 0, which destroyed the saved login.
    /// CodeCaps has no reason to write that login by any route.
    func testNothingUnderSourcesAddsAKeychainItemWithTheSecurityTool() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("add-generic-password"), file.lastPathComponent)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 0, "no source files found at \(sources.path)")
    }
}
