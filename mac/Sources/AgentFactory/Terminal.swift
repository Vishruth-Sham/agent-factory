import AgentFactoryCore
import AppKit
import SwiftTerm
import SwiftUI

/// One live view onto the team's tmux: a private view session grouped with the team session, attached
/// in SwiftTerm. Watch attaches read-only; Type re-attaches without -f read-only on the same window.
/// Switching agents re-runs select-window on the same view session, so it is instant.
@MainActor @Observable
final class TerminalSlot {
    enum Mode { case watch, type }
    private(set) var mode: Mode = .watch
    private(set) var agent: String?
    private(set) var running = false
    private(set) var lastKey = Date()
    let view: LocalProcessTerminalView
    private var viewName: String?
    private var windowId: String?
    private weak var repo: RepoModel?
    private static var counter = 0
    private var keyMonitor: Any?
    private var autoReturn: Timer?
    private let delegate = SlotDelegate()
    var autoReturnMinutes: Int = 5

    init(fontSize: Double = 12) {
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        view.font = Theme.terminalFont(fontSize)
        view.nativeBackgroundColor = NSColor(white: 0.08, alpha: 1)
        view.nativeForegroundColor = NSColor(white: 0.9, alpha: 1)
        view.processDelegate = delegate
        delegate.onExit = { [weak self] in Task { @MainActor in self?.running = false } }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if let self, self.mode == .type, e.window === self.view.window, e.window?.firstResponder === self.view {
                self.lastKey = Date()
            }
            return e
        }
        autoReturn = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.mode == .type else { return }
                if Date().timeIntervalSince(self.lastKey) > Double(self.autoReturnMinutes * 60) { self.setMode(.watch) }
            }
        }
    }

    /// Show `agent` (its pane's window). Re-uses the attached view session when the mode is unchanged.
    func show(_ agent: String, in repo: RepoModel) {
        guard let tmux = repo.tmux, let pane = repo.pane(for: agent) else { stop(); self.agent = agent; return }
        let sameRepo = self.repo === repo
        self.repo = repo
        self.agent = agent
        if running, sameRepo, let v = viewName {
            if windowId != pane.windowId {
                windowId = pane.windowId
                tmux.selectWindow(viewName: v, windowId: pane.windowId)
            }
            return
        }
        start(tmux: tmux, windowId: pane.windowId, env: repo.env)
    }

    func setMode(_ m: Mode) {
        guard m != mode else { return }
        mode = m
        lastKey = Date()
        guard let repo, let tmux = repo.tmux, let agent, let pane = repo.pane(for: agent) else { return }
        stop()
        start(tmux: tmux, windowId: pane.windowId, env: repo.env)
        if m == .type {
            // after the new client attaches, so typing goes to the terminal at once
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.mode == .type else { return }
                self.view.window?.makeFirstResponder(self.view)
            }
        }
    }

    private func start(tmux: TmuxBridge, windowId: String, env: [String: String]) {
        stop()
        Self.counter += 1
        let name = "afapp-\(getpid())-\(Self.counter)"
        viewName = name
        self.windowId = windowId
        var e = env
        e["TERM"] = "xterm-256color"
        e.removeValue(forKey: "TMUX")
        view.startProcess(executable: tmux.tmux, args: tmux.viewCommand(viewName: name, windowId: windowId, readOnly: mode == .watch),
                          environment: e.map { "\($0.key)=\($0.value)" })
        running = true
    }

    /// Ends the client; destroy-unattached removes the view session. The agent's window is never touched.
    func stop() {
        if running { view.terminate() }
        running = false
        viewName = nil
    }

    func close() {
        stop()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        autoReturn?.invalidate()
    }
}

private final class SlotDelegate: LocalProcessTerminalViewDelegate {
    var onExit: (() -> Void)?
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) { onExit?() }
}

struct TerminalHost: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView {
        let c = NSView()
        c.wantsLayer = true
        return c
    }
    func updateNSView(_ c: NSView, context: Context) {
        if view.superview !== c {
            view.removeFromSuperview()
            view.frame = c.bounds
            view.autoresizingMask = [.width, .height]
            c.addSubview(view)
        }
    }
}

/// A non-interactive terminal for previews: the last 40 lines of a pane, with colour.
struct PanePreview: NSViewRepresentable {
    let text: String
    var fontSize: CGFloat = 10
    final class Coordinator { var last: [String] = [] }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> TerminalView {
        let t = TerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
        t.font = Theme.terminalFont(fontSize)
        t.nativeBackgroundColor = NSColor(white: 0.08, alpha: 1)
        t.nativeForegroundColor = NSColor(white: 0.88, alpha: 1)
        t.allowMouseReporting = false
        return t
    }
    func updateNSView(_ t: TerminalView, context: Context) {
        // capture-pane pads to the window's height; drop the blank tail so the prompt stays in view
        var lines = text.components(separatedBy: "\n")
        while let last = lines.last, last.replacingOccurrences(of: "\u{1b}[0m", with: "").trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        guard context.coordinator.last != lines else { return }
        context.coordinator.last = lines
        // a preview is read-only: no cursor box
        t.feed(text: "\u{1b}[?25l\u{1b}[2J\u{1b}[3J\u{1b}[H" + lines.joined(separator: "\r\n"))
    }
}

/// The right-hand live terminal pane: header with agent details and controls, then the terminal.
struct TerminalPaneView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let sessionID: String
    let slot: TerminalSlot
    var popOut: (() -> Void)?
    @Local private var showHistory = false

    var session: TeamSession? { repo.team.byName[sessionID] ?? repo.team.sessions.first { $0.sessionId == sessionID } }

    var body: some View {
        VStack(spacing: 0) {
            header
            if slot.mode == .type, let s = session {
                Text("Typing into \(s.displayName)")
                    .font(Theme.small.weight(.medium)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 3).background(Theme.accent)
            }
            content
        }
        .sheet(isPresented: $showHistory) {
            if let s = session, let p = repo.pane(for: s.name) { HistoryView(repo: repo, pane: p, name: s.displayName) }
        }
        .onAppear { attach(); takeTypeRequest() }
        .onChange(of: app.typeRequest) { takeTypeRequest() }
        .onChange(of: sessionID) { attach() }
        .onChange(of: repo.pane(for: session?.name ?? "")?.windowId) { attach() }
    }

    private func takeTypeRequest() {
        guard let r = app.typeRequest, r == sessionID else { return }
        app.typeRequest = nil
        attach()
        slot.setMode(.type)
    }

    private func attach() {
        guard let s = session, !s.isHuman else { slot.stop(); return }
        slot.autoReturnMinutes = app.prefs.typeAutoReturnMinutes
        if repo.pane(for: s.name)?.dead == true { slot.stop(); return }
        slot.show(s.name, in: repo)
    }

    @ViewBuilder var header: some View {
        if let s = session {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(s.displayName).font(Theme.body.weight(.semibold))
                        StatusChip(status: s.status)
                        RuntimeBadge(runtime: s.runtime, show: repo.snap.roles.hasRuntimeColumn)
                    }
                    Text([s.role, s.lead.isEmpty ? nil : "lead \(s.lead)", s.ticket.isEmpty ? nil : s.ticket].compactMap { $0 }.joined(separator: " · "))
                        .font(Theme.small).foregroundStyle(.secondary)
                }
                Spacer()
                if !s.isHuman, repo.pane(for: s.name) != nil {
                    Picker("", selection: Binding(get: { slot.mode == .type }, set: { slot.setMode($0 ? .type : .watch) })) {
                        Text("Watch").tag(false); Text("Type").tag(true)
                    }
                    .pickerStyle(.segmented).frame(width: 120).help("⌘⌥E")
                    .keyboardShortcut("e", modifiers: [.command, .option])
                }
                Menu {
                    Button("Message…") { app.composeTo = ComposeTarget(to: s.name, ticket: s.ticket) }.disabled(!repo.snap.hasMsg || s.isHuman)
                    Button("History") { showHistory = true }.disabled(repo.pane(for: s.name) == nil)
                    Button("Open in iTerm") { Task { await repo.run(.agentOpen()) } }
                    if let popOut { Button("Pop out") { popOut() } }
                    if s.status == .crashed || s.status == .ended { Button("Resume") { Task { await repo.run(.agentResume(s.name)) } } }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).frame(width: 30)
            }
            .padding(10)
            Divider()
        }
    }

    @ViewBuilder var content: some View {
        if let s = session {
            if s.isHuman {
                EmptyCard(title: "This session isn’t in the team’s tmux", message: "It was started by hand. Its log is under Sessions.")
            } else if !repo.tmuxRunning {
                EmptyCard(title: "tmux isn’t running.", message: "The team’s tmux session \(repo.snap.config.tmuxSession) is not up.",
                          action: ("Bring team up", { Task { await repo.run(.agentUp()) } }))
            } else if let p = repo.pane(for: s.name) {
                if p.dead {
                    ZStack(alignment: .bottom) {
                        PanePreview(text: repo.tmux?.capture(p.paneId, lines: 60) ?? "").opacity(0.45)
                        HStack {
                            Text("exited\(p.deadStatus.map { " (\($0))" } ?? "")").font(Theme.body.weight(.medium))
                            Button("Resume") { Task { await repo.run(.agentResume(s.name)) } }.buttonStyle(.borderedProminent).tint(Theme.accent)
                        }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding()
                    }
                } else {
                    TerminalHost(view: slot.view).frame(minWidth: 400)
                }
            } else {
                EmptyCard(title: "Not running", message: "No tmux window is named \(s.name).",
                          action: (s.row.sessionId.isEmpty ? "Start" : "Resume", {
                              Task { await repo.run(s.row.sessionId.isEmpty ? .agentStart({ var o = HarnessCommand.StartOptions(); o.name = s.name; return o }()) : .agentResume(s.name)) }
                          }))
            }
        } else {
            EmptyCard(title: "No session selected", message: "Click any agent to watch its terminal.")
        }
    }
}

/// tmux capture-pane of the pane's whole scrollback, read-only, with search and copy.
struct HistoryView: View {
    let repo: RepoModel
    let pane: TmuxPane
    let name: String
    @Environment(\.dismiss) var dismiss
    @Local private var text = ""
    @Local private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("History · \(name)").font(Theme.title)
                Spacer()
                TextField("Search", text: $query).textFieldStyle(.roundedBorder).frame(width: 200)
                Button("Refresh") { load() }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                Text(filtered).font(Theme.monoSmall).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .padding().frame(minWidth: 760, minHeight: 520)
        .onAppear { load() }
    }

    var filtered: String {
        guard !query.isEmpty else { return text }
        return text.components(separatedBy: "\n").filter { $0.localizedCaseInsensitiveContains(query) }.joined(separator: "\n")
    }

    func load() { text = repo.tmux?.history(pane.paneId) ?? "" }
}
