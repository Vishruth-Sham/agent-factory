import AgentFactoryCore
import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) var app
    @Local private var slot = TerminalSlot()
    @Environment(\.openWindow) var openWindow

    var body: some View {
        @Bindable var app = app
        Group {
            if let problem = app.startupProblem {
                BlockingCard(problem: problem)
            } else if let repo = app.repo {
                NavigationSplitView {
                    Sidebar(repo: repo).navigationSplitViewColumnWidth(min: 208, ideal: 232, max: 280)
                } detail: {
                    HSplitView {
                        VStack(spacing: 0) {
                            if !repo.reachable {
                                EmptyCard(title: "Can’t reach \(repo.name)", message: "Last read \(repo.lastLoaded.formatted(date: .omitted, time: .shortened)).",
                                          action: ("Locate…", { OpenRepo.run(app) }))
                            } else {
                                ScreenView(repo: repo)
                            }
                        }
                        .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.bg)
                        if app.rightPane != .none {
                            RightPaneView(repo: repo, slot: slot, popOut: { id in openWindow(id: "terminal", value: PopKey(repo: repo.root.path, session: id).raw) })
                                .frame(minWidth: 380, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                                .transition(.move(edge: .trailing))
                        }
                    }
                }
                .toolbar { Toolbar(repo: repo) }
                .navigationTitle("")
            } else {
                NoRepoView()
            }
        }
        .sheet(item: $app.composeTo) { t in if let r = app.repo { Composer(repo: r, target: t) } }
        .sheet(isPresented: $app.newTicketSheet) { if let r = app.repo { NewTicketSheet(repo: r) } }
        .sheet(isPresented: $app.showSearch) { if let r = app.repo { SearchSheet(repo: r) } }
        .alert(item: $app.lastError) { e in
            Alert(title: Text("A command failed"), message: Text("\(e.command)\n\n\(e.message)"),
                  primaryButton: .default(Text("Retry")) { if let r = e.repo { Task { await r.run(e.retry) } } },
                  secondaryButton: .cancel(Text("OK")))
        }
        .onChange(of: app.rightPane) { if app.rightPane != .terminal { slot.stop() } }
        .onChange(of: app.selectedRepoID) { slot.stop() }
    }
}

struct Toolbar: ToolbarContent {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    var title: String { app.headerTitle.isEmpty ? app.screen.rawValue : app.headerTitle }
    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                if let t = app.selectedTicket {
                    Button(app.screen.rawValue) { app.selectedTicket = nil }.buttonStyle(.plain)
                        .font(Theme.headline).foregroundStyle(Theme.textSecondary)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                    Text(t).font(Theme.headline)
                } else if let l = app.landTicket {
                    Button(app.screen.rawValue) { app.landTicket = nil }.buttonStyle(.plain)
                        .font(Theme.headline).foregroundStyle(Theme.textSecondary)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                    Text(l.isEmpty ? "Land" : "Land \(l)").font(Theme.headline)
                } else {
                    Text(title).font(Theme.headline)
                    if !app.headerFacts.isEmpty {
                        Text(app.headerFacts).font(Theme.caption).foregroundStyle(Theme.textSecondary).monospacedDigit().lineLimit(1)
                    }
                }
            }
            .padding(.leading, Space.xs)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { app.showSearch = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11))
                    Text("Search").font(Theme.caption)
                    Spacer()
                    Text("⌘K").font(Theme.micro).foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.border))
                }
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, Space.s).frame(width: 180, height: 26)
                .background(Theme.surface2, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            }
            .buttonStyle(.plain).help("Search tickets, agents, notes (⌘K)")
            primary
            Button { withAnimation(.snappy(duration: 0.28)) { app.rightPane = app.rightPane == .terminal ? .none : .terminal } } label: {
                Image(systemName: "terminal")
            }.buttonStyle(.icon).help("Show or hide the live terminal (⌘⌥T)").accessibilityLabel("Show or hide the live terminal (⌘⌥T)")
        }
    }

    @ViewBuilder var primary: some View {
        // never empty: an empty toolbar group crashes SwiftUI's toolbar layout on macOS 27
        if let l = app.landTicket {
            Button("Open ticket") { app.openTicket(l) }.buttonStyle(.ghost).disabled(l.isEmpty)
        } else if app.selectedTicket != nil {
            Button("Comment") { NotificationCenter.default.post(name: .focusComment, object: nil) }.buttonStyle(.ghost)
        } else {
            switch app.screen {
            case .board: Button { app.newTicketSheet = true } label: { HStack(spacing: 4) { Image(systemName: "plus"); Text("New ticket") } }.buttonStyle(.primary)
            case .start: Button("Cancel") { app.open(.map) }.buttonStyle(.ghost)
            default: Button { app.open(.start) } label: { HStack(spacing: 4) { Image(systemName: "plus"); Text("Start session") } }.buttonStyle(.primary)
            }
        }
    }
}

extension Notification.Name { static let focusComment = Notification.Name("focusComment") }

struct Breadcrumb: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    var body: some View {
        HStack(spacing: 4) {
            crumb(repo.name) { app.open(.map) }
                .help(repo.root.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            sep; crumb(app.screen.rawValue) { app.selectedTicket = nil; app.landTicket = nil }
            if let t = app.selectedTicket { sep; crumb(t) {} }
            if let l = app.landTicket { sep; crumb(l.isEmpty ? "Land" : "Land \(l)") {} }
            Spacer()
            if !repo.tmuxRunning {
                Text("Team not running (tmux session \(repo.tmuxSession))").font(Theme.small).foregroundStyle(.secondary)
            }
        }
        .font(Theme.small).padding(.horizontal, 14).padding(.vertical, 6)
    }
    var sep: some View { Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary) }
    func crumb(_ s: String, _ action: @escaping () -> Void) -> some View {
        Button(s, action: action).buttonStyle(.plain).foregroundStyle(.secondary)
    }
}

struct ScreenView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    var body: some View {
        if repo.snap.oldInstall {
            RepoSetupCard(repo: repo, migrate: true)
        } else if !repo.snap.harnessInstalled {
            RepoSetupCard(repo: repo, migrate: false)
        } else if let key = app.landTicket {
            LandView(repo: repo, key: key)
        } else if let key = app.selectedTicket {
            TicketDetail(repo: repo, key: key)
        } else {
            switch app.screen {
            case .map: MapView(repo: repo)
            case .overview: OverviewView(repo: repo)
            case .teams: TeamsView(repo: repo)
            case .board: BoardView(repo: repo)
            case .assign: AssignView(repo: repo)
            case .notes: NotesView(repo: repo)
            case .messages: MessagesView(repo: repo)
            case .sessions: SessionsView(repo: repo)
            case .standup: StandupView(repo: repo)
            case .start: StartSessionView(repo: repo)
            }
        }
    }
}

struct RightPaneView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let slot: TerminalSlot
    let popOut: (String) -> Void
    var body: some View {
        switch app.rightPane {
        case .terminal:
            if let s = app.selectedSession {
                TerminalPaneView(repo: repo, sessionID: s, slot: slot, popOut: { slot.stop(); popOut(s); app.rightPane = .none })
            } else {
                EmptyCard(title: "No session selected", message: "Click any agent to watch its terminal.")
            }
        case .inspector: Inspector(repo: repo)
        case .none: EmptyView()
        }
    }
}

struct Inspector: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let key = app.selectedTicket, let t = repo.snap.ticket(key) {
                    Text(t.key).font(Theme.h2)
                    Text(t.title).font(Theme.body)
                    TicketFields(repo: repo, ticket: t)
                } else if let id = app.selectedSession, let s = repo.team.byName[id] {
                    Text(s.displayName).font(Theme.h2)
                    StatusChip(status: s.status)
                    SessionFacts(repo: repo, s: s)
                } else {
                    Text("Nothing selected").foregroundStyle(.secondary)
                }
            }.padding()
        }
    }
}

/// A terminal torn off into its own window.
/// A popped-out terminal's window value: the repo path and the session, so the window stays on its
/// own repo's agent whichever repo the main window shows.
struct PopKey {
    let repo: String, session: String
    var raw: String { repo + "\u{1F}" + session }
    init(repo: String, session: String) { self.repo = repo; self.session = session }
    init(raw: String) {
        let p = raw.components(separatedBy: "\u{1F}")
        if p.count == 2 { repo = p[0]; session = p[1] } else { repo = ""; session = raw }
    }
}

struct PoppedTerminal: View {
    @Environment(AppModel.self) var app
    let key: PopKey
    @Local private var slot = TerminalSlot()
    init(sessionID raw: String) { key = PopKey(raw: raw) }
    var repo: RepoModel? { key.repo.isEmpty ? app.repo : app.repos.first { $0.root.path == key.repo } }
    var body: some View {
        Group {
            if let r = repo { TerminalPaneView(repo: r, sessionID: key.session, slot: slot) }
            else { EmptyCard(title: "Repo closed", message: "This terminal's repo is no longer open in the app.") }
        }
        .frame(minWidth: 820, minHeight: 520)
        .navigationTitle(title)
        .onDisappear { slot.close() }
    }
    var title: String {
        guard let r = repo, let s = r.team.byName[key.session] else { return key.session }
        return [s.displayName, r.root.lastPathComponent, s.role, s.lead.isEmpty ? nil : "lead \(s.lead)", s.ticket.isEmpty ? nil : s.ticket, s.runtime]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// Set up (no agentops/config yet) or Migrate (agent-factory's code still inside the repo).
struct RepoSetupCard: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let migrate: Bool
    @Local private var busy = false
    @Local private var output = ""

    var body: some View {
        VStack(spacing: 10) {
            if migrate {
                EmptyCard(title: "\(repo.name) still has agent-factory’s code inside it.",
                          message: "Migrate takes the old code out of the repo (hooks, role prompts, skills, agentops/bin and lib, scripts/verify), keeps any file you edited and lists it, splits sessions.tsv and moves the project section into CLAUDE.md. Tickets and records are not touched. It leaves one commit for you to make. Stop the team first.",
                          action: action)
            } else {
                EmptyCard(title: "\(repo.name) isn’t set up for agent-factory.",
                          message: "Set Up adds the team’s settings and empty record folders under agentops/ and a few .gitignore lines. agent-factory’s code stays in ~/.agent-factory.",
                          action: action)
            }
            if !output.isEmpty {
                ScrollView { Text(output).font(Theme.mono).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxWidth: 640, maxHeight: 260).padding(.bottom, Space.l)
            }
        }
    }

    var action: (String, () -> Void)? {
        if busy { return nil }
        let path = repo.root.path
        return migrate ? ("Migrate", { start(["migrate", path]) }) : ("Set Up", { start(["init", path]) })
    }

    func start(_ args: [String]) {
        Task { await go(args) }
    }

    func go(_ args: [String]) async {
        busy = true
        let r = await app.af(args, cwd: repo.root)
        output = [r.out, r.err].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        busy = false
        repo.reload()
    }
}

struct BlockingCard: View {
    @Environment(AppModel.self) var app
    let problem: String
    var body: some View {
        switch problem {
        case "harness": EmptyCard(title: "agent-factory couldn’t be installed.", message: "The app installs agent-factory’s code in ~/.agent-factory. \(app.harnessError)")
        case "tmux": EmptyCard(title: "tmux isn’t installed.", message: "The app needs tmux 3.2 or later on your PATH. Install it with Homebrew: brew install tmux")
        case "tmux-old": EmptyCard(title: "tmux is too old.", message: "The live terminal needs tmux 3.2 or later (new-session -f). Upgrade with: brew upgrade tmux")
        default: EmptyCard(title: "python3 isn’t installed.", message: "agent-factory’s scripts need python3 on your PATH. Install it from python.org or with Homebrew.")
        }
    }
}

struct NoRepoView: View {
    @Environment(AppModel.self) var app
    var body: some View {
        EmptyCard(title: "Open a repo", message: "Choose a git repository. If it isn’t set up for agent-factory yet, the app sets it up (settings and record folders only; no code goes into the repo).",
                  action: ("Open Repo…", { OpenRepo.run(app) }))
    }
}
