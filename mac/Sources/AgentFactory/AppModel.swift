import AgentFactoryCore
import AppKit
import Foundation
import Observation
import UserNotifications

enum Screen: String, CaseIterable, Identifiable, Hashable {
    case map = "Agents", overview = "Overview", teams = "Teams", board = "Board", assign = "Assign", notes = "Shared notes"
    case messages = "Messages", sessions = "Sessions", standup = "Stand-up", start = "Start session"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .map: "point.3.connected.trianglepath.dotted"
        case .overview: "square.grid.2x2"
        case .teams: "person.2"
        case .board: "rectangle.split.3x1"
        case .assign: "arrow.triangle.branch"
        case .notes: "note.text"
        case .messages: "bubble.left.and.bubble.right"
        case .sessions: "terminal"
        case .standup: "sun.max"
        case .start: "plus.circle"
        }
    }
}

extension Screen {
    /// The sidebar's screens: the redesign's six, or all of them with classic screens on.
    static func nav(classic: Bool) -> [Screen] {
        classic ? [.map, .overview, .teams, .board, .assign, .messages, .notes, .sessions, .standup]
                : [.map, .board, .messages, .notes, .sessions, .standup]
    }
}

enum RightPane: Equatable { case none, inspector, terminal }

/// Where the app is: which repo, which screen, what's selected, what's in the right-hand pane.
@MainActor @Observable
final class AppModel {
    var repos: [RepoModel] = []
    /// Switching repos drops everything picked in the old one: session names, ticket keys and
    /// terminals belong to one repo, and the next repo may have an agent with the same name.
    var selectedRepoID: URL? {
        didSet {
            guard oldValue != selectedRepoID, oldValue != nil else { return }
            selectedSession = nil; selectedTicket = nil; landTicket = nil; typeRequest = nil; composeTo = nil
            if rightPane == .terminal { rightPane = .none }
        }
    }
    var screen: Screen = .map { didSet { if screen != oldValue { headerTitle = ""; headerFacts = "" } } }
    /// The current screen's title and one line of facts, shown in the toolbar (set by ScreenHeader).
    var headerTitle = ""
    var headerFacts = ""
    var selectedTicket: String?            // ticket detail open
    var selectedSession: String?           // session id/name with terminal or inspector
    var rightPane: RightPane = .none
    var landTicket: String?                // Land screen open for this key
    var typeRequest: String?               // open this session's terminal in Type mode
    var activity: [ActivityEntry] = []
    var showActivity = false
    var showSearch = false
    var lastError: CommandError?
    var composeTo: ComposeTarget?
    var newTicketSheet = false
    var startPreset: StartPreset?
    var startupProblem: String?
    var harnessError = ""                  // why ~/.agent-factory couldn't be installed
    let env: [String: String]
    let tmuxPath: String?
    let socket: String?
    let prefs = Prefs()
    let notifier = Notifier()

    init() {
        env = LoginEnvironment.capture()
        tmuxPath = LoginEnvironment.which("tmux", env: env)
        socket = ProcessInfo.processInfo.environment["AFAPP_TMUX_SOCKET"]
        if tmuxPath == nil { startupProblem = "tmux" }
        else if LoginEnvironment.which("python3", env: env) == nil { startupProblem = "python3" }
        else if let t = tmuxPath, let v = TmuxBridge(tmux: t, session: "agents", env: env).version(), (v.major, v.minor) < (3, 2) {
            startupProblem = "tmux-old"
        }
        // Decision: install in the background. Rejected: running the installer inside init, on the
        // main thread, before the first window could draw.
        if startupProblem == nil { Task { await self.installHarnessInBackground() } }
        notifier.app = self
        var paths = prefs.repoPaths
        if let extra = ProcessInfo.processInfo.environment["AFAPP_REPO"] { paths.insert(extra, at: 0) }
        for p in paths { _ = addRepo(URL(fileURLWithPath: p), remember: false) }
        selectedRepoID = repos.first?.id
    }

    var repo: RepoModel? { repos.first { $0.id == selectedRepoID } ?? repos.first }

    func installHarnessInBackground() async {
        let env = self.env
        guard let python = LoginEnvironment.which("python3", env: env) else { return }
        guard let installer = Harness.installer(env: env) else {
            if !Harness.isInstalled(env: env) {
                harnessError = "This copy of the app has no agent-factory inside it (build it with mac/scripts/build-app.sh, or set AFAPP_HARNESS to an agent-factory checkout)."
                startupProblem = "harness"
            }
            return
        }
        let r = await Task.detached { Harness.install(installer: installer, python: python, env: env) }.value
        if !r.ok {
            harnessError = (r.err.isEmpty ? r.out : r.err).trimmingCharacters(in: .whitespacesAndNewlines)
            if !Harness.isInstalled(env: env) { startupProblem = "harness" }
        }
        for repo in repos { repo.reload() }
    }

    /// Installs or updates agent-factory's code in ~/.agent-factory from the copy inside the app.
    /// Nothing of it goes into any repo.
    func installHarness() {
        guard let python = LoginEnvironment.which("python3", env: env) else { return }
        if let installer = Harness.installer(env: env) {
            let r = Harness.install(installer: installer, python: python, env: env)
            if !r.ok {
                harnessError = (r.err.isEmpty ? r.out : r.err).trimmingCharacters(in: .whitespacesAndNewlines)
                if !Harness.isInstalled(env: env) { startupProblem = "harness" }
            }
        } else if !Harness.isInstalled(env: env) {
            harnessError = "This copy of the app has no agent-factory inside it (build it with mac/scripts/build-app.sh, or set AFAPP_HARNESS to an agent-factory checkout)."
            startupProblem = "harness"
        }
    }

    /// Runs `af <args…>` (agent-factory's one command) outside any repo model: set up, migrate.
    func af(_ args: [String], cwd: URL) async -> ProcessResult {
        let env = self.env, exe = Harness.af(env: env).path
        return await Task.detached { runProcess(exe, args, cwd: cwd, env: env, timeout: 120) }.value
    }

    /// A folder is valid when it is a git repo whose main checkout is set up (agentops/config).
    /// A repo set up before the code moved out is added too, and shows Migrate.
    enum AddResult { case added(RepoModel), notGit, notSetUp(URL), oldInstall(URL) }

    func mainCheckout(_ url: URL) -> URL? {
        let git = LoginEnvironment.which("git", env: env) ?? "/usr/bin/git"
        let r = runProcess(git, ["-C", url.path, "rev-parse", "--path-format=absolute", "--git-common-dir"], env: env, timeout: 5)
        guard r.ok else { return nil }
        return URL(fileURLWithPath: r.out.trimmingCharacters(in: .whitespacesAndNewlines)).deletingLastPathComponent().standardizedFileURL
    }

    func addRepo(_ url: URL, remember: Bool = true, allowOld: Bool = true) -> AddResult {
        guard let main = mainCheckout(url) else { return .notGit }
        switch RepoSetup.of(main) {
        case .notSetUp: return .notSetUp(main)
        case .oldInstall where !allowOld: return .oldInstall(main)
        default: break
        }
        if let existing = repos.first(where: { $0.root == main }) { selectedRepoID = existing.id; return .added(existing) }
        let m = RepoModel(root: main, env: env, tmuxPath: tmuxPath, socket: socket)
        m.app = self
        repos.append(m)
        selectedRepoID = m.id
        if remember, !prefs.repoPaths.contains(main.path) { prefs.repoPaths.append(main.path) }
        return .added(m)
    }

    /// `af init <repo>`: settings files, empty record folders and .gitignore lines; no code.
    /// `makeGit` first makes the folder a git repository.
    func setUpRepo(_ main: URL, makeGit: Bool = false) async -> ProcessResult {
        let r = await af(["init", main.path] + (makeGit ? ["--git"] : []), cwd: main)
        if r.ok { _ = addRepo(main) }
        return r
    }

    /// `af migrate <repo>`: takes an old install's code out of the repo (refused while its team runs).
    func migrateRepo(_ main: URL) async -> ProcessResult {
        let r = await af(["migrate", main.path], cwd: main)
        repos.first { $0.root == main }?.reload()
        return r
    }

    func removeRepo(_ r: RepoModel) {
        repos.removeAll { $0.id == r.id }
        prefs.repoPaths.removeAll { $0 == r.root.path }
        if selectedRepoID == r.id { selectedRepoID = repos.first?.id }
    }

    // MARK: navigation

    func open(_ s: Screen) { screen = s; selectedTicket = nil; landTicket = nil }

    func openTicket(_ key: String) { selectedTicket = key; landTicket = nil; if screen == .start { screen = .board } }

    func openLand(_ key: String?) { landTicket = key ?? ""; selectedTicket = nil }

    /// Clicking any agent anywhere opens its live terminal on the right.
    func openTerminal(_ sessionID: String) {
        selectedSession = sessionID
        rightPane = .terminal
    }

    func openSession(_ sessionID: String) { screen = .sessions; selectedSession = sessionID; selectedTicket = nil; landTicket = nil }

    func jumpToOldestNeed() {
        guard let r = repo, let s = r.team.needsYou.first else { return }
        if r.team.isLandAsk(s) { openLand(r.team.askedTicket(s, paneText: preview(s.name, in: r))) }
        openTerminal(s.id)
    }

    func preview(_ name: String, in r: RepoModel) -> String? {
        guard let p = r.pane(for: name), let t = r.tmux else { return nil }
        return t.capture(p.paneId, lines: 40, escapes: false)
    }

    // MARK: needs-you, notifications

    var needsYouCount: Int { repos.reduce(0) { $0 + $1.team.needsYou.count } }
    var anyCrashed: Bool { repos.contains { !$0.team.crashed.isEmpty } }

    func teamChanged(_ r: RepoModel, from old: Team, to new: Team) {
        notifier.diff(r, old: old, new: new)
    }
}

struct ComposeTarget: Identifiable {
    var id: String { to }
    var to: String
    var ticket: String = ""
    var text: String = ""
}

struct StartPreset: Identifiable {
    let id = UUID()
    var role: String = ""
    var lead: String = ""
    var ticket: String = ""
    var name: String = ""
}

/// App preferences (UserDefaults). The harness's files are never copied here.
@MainActor @Observable
final class Prefs {
    private let d = UserDefaults.standard
    var repoPaths: [String] { didSet { d.set(repoPaths, forKey: "repos") } }
    var notesSeen: String { didSet { d.set(notesSeen, forKey: "notesSeen") } }
    var messagesSeen: String { didSet { d.set(messagesSeen, forKey: "messagesSeen") } }
    var notify: [String: Bool] { didSet { d.set(notify, forKey: "notify") } }
    var terminalFontSize: Double { didSet { d.set(terminalFontSize, forKey: "termFont") } }
    var typeAutoReturnMinutes: Int { didSet { d.set(typeAutoReturnMinutes, forKey: "typeReturn") } }
    var showMenuBar: Bool { didSet { d.set(showMenuBar, forKey: "menuBar") } }
    /// Show Overview, Teams and Assign in the sidebar too (the redesign folds them into Agents and Board).
    var classicScreens: Bool { didSet { d.set(classicScreens, forKey: "classicScreens") } }

    static let notifyKinds = ["needs you", "crashed", "merged", "notes", "stale", "blocked", "untriaged"]

    init() {
        repoPaths = d.stringArray(forKey: "repos") ?? []
        notesSeen = d.string(forKey: "notesSeen") ?? ""
        messagesSeen = d.string(forKey: "messagesSeen") ?? ""
        notify = (d.dictionary(forKey: "notify") as? [String: Bool])
            ?? ["needs you": true, "crashed": true, "merged": true, "notes": true, "stale": false, "blocked": false, "untriaged": false]
        terminalFontSize = d.object(forKey: "termFont") as? Double ?? 12
        typeAutoReturnMinutes = d.object(forKey: "typeReturn") as? Int ?? 5
        showMenuBar = d.object(forKey: "menuBar") as? Bool ?? true
        classicScreens = d.bool(forKey: "classicScreens")
    }
}
