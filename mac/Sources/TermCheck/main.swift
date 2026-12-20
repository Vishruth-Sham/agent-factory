// Phase 1 check: does the app's live-terminal command work inside SwiftTerm on this Mac's tmux?
//
//   scripts/fake-team.sh afcheck && swift run TermCheck afcheck
//
// Runs the view-session command from the spec in a real LocalProcessTerminalView (in an off-screen
// window), against the fake team, with a second plain tmux client attached as a stand-in for iTerm,
// and checks each claim the spec makes. Prints one line per check and exits non-zero on a failure.
import AppKit
import Foundation
import SwiftTerm

let socket = CommandLine.arguments.dropFirst().first ?? "afcheck"
let tmuxPath = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
    .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "tmux"
let sep = "|~|"

@discardableResult
func tmux(_ args: String...) -> (code: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tmuxPath)
    p.arguments = ["-L", socket] + args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    try? p.run()
    p.waitUntilExit()
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines))
}

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  (\(detail))")")
    if !ok { failures += 1 }
}

func sleep(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

func windowId(named name: String) -> String? {
    let rows = tmux("list-panes", "-s", "-t", "agents", "-F", "#{window_id}\(sep)#{@name}").out
    for line in rows.split(separator: "\n") {
        let parts = line.components(separatedBy: sep)
        if parts.count == 2, parts[1] == name { return parts[0] }
    }
    return nil
}

final class Delegate: LocalProcessTerminalViewDelegate {
    var exited = false
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) { exited = true }
}

func screen(_ v: LocalProcessTerminalView) -> String {
    String(data: v.getBufferAsData(), encoding: .utf8) ?? ""
}

@MainActor func run() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    guard tmux("has-session", "-t", "agents").code == 0 else {
        print("no fake team on socket \(socket): run scripts/fake-team.sh \(socket) first"); exit(2)
    }
    print("tmux: \(tmux("-V").out)")

    // 1. A second client, attached the way `agent attach --plain` does: the stand-in for iTerm.
    let iterm = Process()
    iterm.executableURL = URL(fileURLWithPath: "/usr/bin/script")
    iterm.arguments = ["-q", "/dev/null", tmuxPath, "-L", socket, "attach", "-t", "agents:dashboard"]
    iterm.standardInput = Pipe()
    iterm.standardOutput = FileHandle.nullDevice
    try? iterm.run()
    sleep(1.0)
    let before = tmux("display", "-p", "-t", "agents", "#{window_name}").out
    check("stand-in iTerm client attached on dashboard", before == "dashboard", before)
    let clientsBefore = tmux("list-clients", "-t", "agents").out

    guard let cart = windowId(named: "eng-cart"), let search = windowId(named: "eng-search") else {
        print("fake team is missing eng-cart / eng-search"); exit(2)
    }

    let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 900, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let delegate = Delegate()

    func viewCommand(readOnly: Bool, viewName: String, target: String) -> [String] {
        var args = ["-L", socket, "new-session", "-t", "agents", "-s", viewName]
        if readOnly { args += ["-f", "read-only"] }
        args += [";", "set", "destroy-unattached", "on", ";", "set", "status", "off",
                 ";", "select-window", "-t", target]
        return args
    }
    var env = ProcessInfo.processInfo.environment
    env["TERM"] = "xterm-256color"
    env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
    env.removeValue(forKey: "TMUX"); env.removeValue(forKey: "TMUX_PANE")
    let envList = env.map { "\($0.key)=\($0.value)" }

    // 2. Watch: the view session, created and attached in one step. Not tmux-read-only: on tmux 3.8
    // a read-only client makes every send-keys to the server fail; the app drops input itself.
    let watchName = "afapp-\(getpid())-1"
    let tv = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
    tv.processDelegate = delegate
    window.contentView = tv
    window.orderFront(nil)
    tv.startProcess(executable: tmuxPath, args: viewCommand(readOnly: false, viewName: watchName, target: cart),
                    environment: envList)
    sleep(1.5)
    check("view session exists after attach (destroy-unattached didn't kill it)",
          tmux("has-session", "-t", watchName).code == 0)
    check("SwiftTerm shows the agent's window", screen(tv).contains("eng-cart · WEB-002"),
          String(screen(tv).prefix(80)).replacingOccurrences(of: "\n", with: "⏎"))
    let after = tmux("display", "-p", "-t", "agents", "#{window_name}").out
    check("team session's current window didn't move", after == "dashboard", after)
    check("`agent open` attached test unchanged by the app's client",
          tmux("list-clients", "-t", "agents").out == clientsBefore)
    let ro = tmux("list-clients", "-t", watchName, "-F", "#{client_readonly}").out
    check("app client is not tmux-read-only", ro == "0", ro)

    // What af answer and af msg do while the human watches: type into a pane from outside.
    let typed = tmux("send-keys", "-t", cart, "zzanswer", "Enter")
    sleep(0.8)
    check("send-keys works while a Watch view is attached", typed.code == 0, typed.out)
    check("…and reaches the agent", tmux("capture-pane", "-p", "-t", cart).out.contains("zzanswer"))

    // 3. Switching agents: select-window on the same view session, no re-attach.
    tmux("select-window", "-t", "\(watchName):\(search)")
    sleep(0.8)
    check("switch to eng-search by select-window", screen(tv).contains("eng-search · WEB-003"))
    check("team session's current window still didn't move",
          tmux("display", "-p", "-t", "agents", "#{window_name}").out == "dashboard")

    // 4. Size: looking at a window resizes it (window-size latest).
    let size = tmux("display", "-p", "-t", search, "#{window_width}x#{window_height}").out
    print("info  eng-search window size while the app shows it: \(size) (team default 240x60)")

    // 5. Close: the view session goes, the agent's window stays.
    tv.terminate()
    sleep(1.0)
    check("view session removed when its client ends", tmux("has-session", "-t", watchName).code != 0)
    check("agent windows untouched", windowId(named: "eng-cart") != nil && windowId(named: "eng-search") != nil)

    // 6. Type: same command without -f read-only.
    let typeName = "afapp-\(getpid())-2"
    let tv2 = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
    tv2.processDelegate = delegate
    window.contentView = tv2
    tv2.startProcess(executable: tmuxPath, args: viewCommand(readOnly: false, viewName: typeName, target: cart),
                     environment: envList)
    sleep(1.5)
    tv2.send(txt: "hello-from-app\r")
    sleep(0.8)
    check("Type: keystrokes reach the agent", tmux("capture-pane", "-p", "-t", cart).out.contains("hello-from-app"))
    check("team session's current window still didn't move (Type)",
          tmux("display", "-p", "-t", "agents", "#{window_name}").out == "dashboard")

    // 7. A leftover view session with no client (app crashed): found and killed at launch.
    let orphan = "afapp-99999-1"
    tmux("new-session", "-d", "-t", "agents", "-s", orphan)
    let sessions = tmux("list-sessions", "-F", "#{session_name}\(sep)#{session_attached}").out
    var killed: [String] = []
    for line in sessions.split(separator: "\n") {
        let p = line.components(separatedBy: sep)
        if p.count == 2, p[0].hasPrefix("afapp-"), p[1] == "0" { tmux("kill-session", "-t", p[0]); killed.append(p[0]) }
    }
    check("launch cleanup kills only client-less afapp-* sessions",
          killed == [orphan] && tmux("has-session", "-t", typeName).code == 0, killed.joined(separator: ","))

    tv2.terminate()
    iterm.terminate()
    sleep(0.8)
    check("Type view session removed on close", tmux("has-session", "-t", typeName).code != 0)

    // 8. Pane discovery format: tabs come back as '_' on tmux 3.8, so the app uses a printable separator.
    let tabbed = tmux("list-panes", "-t", "agents:dashboard", "-F", "a\tb").out
    print("info  tab in a -F format prints as \(tabbed == "a\tb" ? "a tab" : "'\(tabbed)'")")

    print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}

MainActor.assumeIsolated { run() }
