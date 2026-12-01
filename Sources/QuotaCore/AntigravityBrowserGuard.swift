import Foundation

/// Keeps a spawned Antigravity helper from opening a browser window.
///
/// The Antigravity IDE CLI (`agy`) is sign-in-capable.  When its saved login
/// is missing or rejected it drops into an interactive Google sign-in, and the
/// sign-in page is opened with the platform's `open` command -- a window on the
/// owner's screen, from a background refresh that has nowhere to put the flow.
/// The parent kills the child at the deadline, so the sign-in never completes,
/// the token is never stored, and the next tick opens another window (owner,
/// 2026-11-30:  a browser window every three minutes).
///
/// The npm `antigravity-usage` reader solves the same problem with a flag:
/// `login --no-browser` prints the URL instead of opening it.  The IDE CLI has
/// no such flag, so this type gives it the same protection from the outside:
/// the helper runs with a PATH whose `open` is a no-op, so a sign-in attempt
/// can print its URL and wait, but it can never open a window.
enum AntigravityBrowserGuard {
    /// The PATH a helper runs under when it must not open a browser.
    ///
    /// `open` and `xdg-open` resolve to a script that exits immediately, and
    /// the stub directory comes first so it wins over the system's own.  The
    /// cleanup removes the directory; the caller must call it.
    static func stubbedPath(base: String) throws -> (path: String, cleanup: () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codecaps-no-browser-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in ["open", "xdg-open"] {
                let script = directory.appendingPathComponent(name)
                try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return (path: "\(directory.path):\(base)", cleanup: {
            try? FileManager.default.removeItem(at: directory)
        })
    }

    /// The environment a helper runs under when it must not open a browser.
    ///
    /// `BROWSER` and `XDG_OPEN` are honoured by tools that read them, and the
    /// PATH carries the stub that catches the ones that do not.
    static func environment(path: String) -> [String: String] {
        ["PATH": path,
         "BROWSER": "/usr/bin/true",
         "XDG_OPEN": "/usr/bin/true"]
    }

    /// Whether the helper's own words mean it is trying to sign in.
    ///
    /// A helper that has to sign in says so before it opens anything, so the
    /// words are a signal that the sign-in is wanted and not merely missing.
    /// The caller uses it to stop asking:  the sign-in is the owner's, and a
    /// background refresh has no business starting one.
    static func mentionsSignIn(_ text: String) -> Bool {
        let lower = text.lowercased()
        let phrases = ["sign in", "sign-in", "signin", "log in", "login", "log-in",
                       "authenticate", "authorization", "not authenticated",
                       "please sign", "signin required"]
        return phrases.contains { lower.contains($0) }
    }
}
