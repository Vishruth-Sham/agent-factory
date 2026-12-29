import Foundation

public struct TmuxPane: Equatable, Sendable, Hashable {
    public var paneId: String, windowId: String, windowName: String
    public var name: String, ticket: String, status: String
    public var dead: Bool
    public var deadStatus: Int?
    /// Claude Code's "do you trust this folder?" is on screen (RepoModel looks; `panes()` does not).
    public var asksTrust = false
}

/// Claude Code's first question in a folder it has not run in, as `asks_trust` in harness/lib/screen.py
/// reads it: both answers within the last few lines of the screen.
public func screenAsksTrust(_ screen: String) -> Bool {
    let last = screen.components(separatedBy: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(6)
    func has(_ answer: String) -> Bool {
        last.contains { $0.matches("^\\s*(?:❯\\s*)?(?:\\d\\.\\s+)?\(answer)\\b") }
    }
    return has("Yes, I trust this folder") && has("No, exit")
}

/// Runs a program and collects its output. Arguments are always an array: nothing goes through a shell.
public struct ProcessResult: Sendable {
    public var code: Int32
    public var out: String
    public var err: String
    public var ok: Bool { code == 0 }
}

public func runProcess(_ exe: String, _ args: [String], cwd: URL? = nil, env: [String: String]? = nil,
                       stdin: String? = nil, timeout: TimeInterval = 60) -> ProcessResult {
    let p = Process()
    // waitUntilExit() spins the run loop, which lets SwiftUI re-enter a view update half way through
    // (and crash) when this runs from a view's body. Wait on the termination handler instead.
    let exited = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in exited.signal() }
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    if let cwd { p.currentDirectoryURL = cwd }
    if let env { p.environment = env }
    let out = Pipe(), err = Pipe(), inp = Pipe()
    p.standardOutput = out
    p.standardError = err
    p.standardInput = stdin == nil ? FileHandle.nullDevice : inp
    do { try p.run() } catch { return ProcessResult(code: 127, out: "", err: "\(exe): \(error.localizedDescription)") }
    if let stdin {
        inp.fileHandleForWriting.write(stdin.data(using: .utf8) ?? Data())
        try? inp.fileHandleForWriting.close()
    }
    // Read both pipes while the process runs so a large output can't block it.
    var o = Data(), e = Data()
    let group = DispatchGroup()
    group.enter(); DispatchQueue.global().async { o = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    group.enter(); DispatchQueue.global().async { e = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    if group.wait(timeout: .now() + timeout) == .timedOut {
        p.terminate()
        // A child that ignores SIGTERM must not hang the caller: SIGKILL after a short grace.
        if exited.wait(timeout: .now() + 2) == .timedOut { kill(p.processIdentifier, SIGKILL) }
        else { exited.signal() }
    }
    exited.wait()
    return ProcessResult(code: p.terminationStatus, out: String(decoding: o, as: UTF8.self), err: String(decoding: e, as: UTF8.self))
}

/// The app's side of tmux: pane discovery, previews, history, and the view sessions behind the live
/// terminal. Every call goes to the team's tmux server (`-L socket` only in tests and the demo).
public struct TmuxBridge: Sendable {
    public var tmux: String
    public var session: String
    public var socket: String?
    public var env: [String: String]

    /// tmux 3.8 prints a tab (or any non-printable) in a -F format as `_`, so fields are split on this.
    public static let sep = "|~|"

    public init(tmux: String, session: String, socket: String? = nil, env: [String: String]) {
        self.tmux = tmux; self.session = session; self.socket = socket; self.env = env
    }

    var base: [String] { socket.map { ["-L", $0] } ?? [] }

    @discardableResult
    public func run(_ args: [String]) -> ProcessResult { runProcess(tmux, base + args, env: env, timeout: 10) }

    public var serverRunning: Bool { run(["has-session", "-t", "=\(session)"]).ok }

    public func version() -> (major: Int, minor: Int)? {
        let v = run(["-V"]).out
        guard let m = v.firstMatch("(\\d+)\\.(\\d+)"), let a = Int(m[1] ?? ""), let b = Int(m[2] ?? "") else { return nil }
        return (a, b)
    }

    public func panes() -> [TmuxPane] {
        let f = ["#{pane_id}", "#{window_id}", "#{window_name}", "#{@name}", "#{@ticket}", "#{@status}",
                 "#{pane_dead}", "#{pane_dead_status}"].joined(separator: Self.sep)
        let r = run(["list-panes", "-s", "-t", "=\(session):", "-F", f])
        guard r.ok else { return [] }
        return r.out.lines.compactMap { line in
            let p = line.components(separatedBy: Self.sep)
            guard p.count >= 8 else { return nil }
            return TmuxPane(paneId: p[0], windowId: p[1], windowName: p[2], name: p[3], ticket: p[4], status: p[5],
                            dead: p[6] == "1", deadStatus: Int(p[7]))
        }
    }

    /// The last `lines` lines of a pane, with colour escapes (`-e`) for a terminal-styled preview.
    public func capture(_ pane: String, lines: Int = 40, escapes: Bool = true) -> String {
        run(["capture-pane", "-p", "-J"] + (escapes ? ["-e"] : []) + ["-t", pane, "-S", "-\(lines)"]).out
    }

    /// `panes`, with `asksTrust` read from the screen of each live pane that `check` picks.
    public func markingTrust(_ panes: [TmuxPane], check: (TmuxPane) -> Bool) -> [TmuxPane] {
        panes.map { p in
            guard !p.dead, check(p) else { return p }
            var q = p
            q.asksTrust = screenAsksTrust(run(["capture-pane", "-p", "-t", p.paneId]).out)
            return q
        }
    }

    /// A pane's whole scrollback, plain text, for the History view.
    public func history(_ pane: String) -> String { run(["capture-pane", "-p", "-J", "-S", "-", "-t", pane]).out }

    /// The single command that creates a private view session grouped with the team session and attaches
    /// to it; checked on this Mac's tmux by TermCheck (Phase 1). The attaching client sets
    /// destroy-unattached on itself, so the view session goes when the client does.
    ///
    /// Decision: never attach with `-f read-only`. On tmux 3.8 a read-only client on the server makes
    /// every `send-keys` to it fail ("client is read-only"), so Approve, Deny, Tell it and af msg broke
    /// while the human watched. Watch mode drops keys and mouse input inside the app instead.
    public func viewCommand(viewName: String, windowId: String) -> [String] {
        base + ["new-session", "-t", "=\(session)", "-s", viewName]
            + [";", "set", "destroy-unattached", "on", ";", "set", "status", "off", ";", "select-window", "-t", windowId]
    }

    public func selectWindow(viewName: String, windowId: String) {
        run(["select-window", "-t", "=\(viewName):\(windowId)"])
    }

    /// At launch: kill any of the app's view sessions left with no client (the app quit or crashed).
    public func cleanupViewSessions() {
        let r = run(["list-sessions", "-F", "#{session_name}\(Self.sep)#{session_attached}"])
        for line in r.out.lines {
            let p = line.components(separatedBy: Self.sep)
            if p.count == 2, p[0].hasPrefix("afapp-"), p[1] == "0" { run(["kill-session", "-t", "=\(p[0])"]) }
        }
    }

    /// v1.1 one-click approval: send keys only if the pane still shows the same prompt.
    public func sendKeys(_ pane: String, _ keys: [String]) { run(["send-keys", "-t", pane] + keys) }
}
