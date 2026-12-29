import AgentFactoryCore
import CoreServices
import Foundation
import Observation

/// One entry in the Activity panel: every command the app ran on your behalf.
struct ActivityEntry: Identifiable {
    let id = UUID()
    let repo: String
    let command: String
    let started: Date
    var result: ProcessResult?
}

/// One repo's live model: the snapshot from its files, its team, its tmux panes, and the commands the
/// app runs there. Rebuilt on every file change (coalesced 150 ms) and every 3 s for time-based states.
@MainActor @Observable
final class RepoModel: Identifiable {
    let id: URL
    let root: URL
    private let loader: SnapshotLoader
    private(set) var snap: RepoSnapshot
    private(set) var team: Team
    private(set) var panes: [String: TmuxPane] = [:]       // @name → pane
    private(set) var tmuxRunning = false
    private(set) var reachable = true
    private(set) var lastLoaded = Date()
    let env: [String: String]
    let tmuxPath: String?
    let socket: String?
    weak var app: AppModel?

    private var watcher: FileWatcher?
    private var timer: Timer?
    private var pendingReload = false
    private var refreshing = false
    private var refreshAgain = false
    private var remoteRefStamp = ""
    /// Loads run one at a time, off the main thread (SnapshotLoader keeps a cache).
    private let loadQueue = DispatchQueue(label: "agent-factory.snapshot", qos: .userInitiated)
    static let activityLimit = 500

    init(root: URL, env: [String: String], tmuxPath: String?, socket: String?) {
        self.id = root
        self.root = root
        self.env = env
        self.tmuxPath = tmuxPath
        self.socket = socket
        loader = SnapshotLoader(root: root)
        let s = loader.load()
        snap = s
        team = Team(s)
        // Decision: watch agentops/ and only the parts of .git that say a branch moved (HEAD, refs,
        // packed-refs). Rejected: all of .git, where every fetch, index write and object reloaded.
        let git = root.appendingPathComponent(".git")
        watcher = FileWatcher(paths: [root.appendingPathComponent("agentops").path,
                                      git.appendingPathComponent("refs").path,
                                      git.appendingPathComponent("HEAD").path,
                                      git.appendingPathComponent("packed-refs").path]) { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        remoteRefStamp = remoteRef()
        Task { await self.refresh(loadFiles: false) }
        if let t = tmux { Task.detached { t.cleanupViewSessions() } }
    }

    var name: String { root.lastPathComponent }
    var mainBranch: String { snap.config.mainBranch }
    /// The team's tmux session, computed as the CLI does (AGENTOPS_TMUX_SESSION, then the config).
    var tmuxSession: String { snap.config.tmuxSession(env: env) }

    var tmux: TmuxBridge? {
        tmuxPath.map { TmuxBridge(tmux: $0, session: tmuxSession, socket: socket, env: env) }
    }

    func scheduleReload() {
        guard !pendingReload else { return }
        pendingReload = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.pendingReload = false
            self?.reload()
        }
    }

    /// Re-reads the repo's files and tmux panes off the main thread, then rebuilds the team.
    func reload() {
        reachable = FileManager.default.fileExists(atPath: root.appendingPathComponent("agentops").path)
        guard reachable else { return }
        let stamp = remoteRef()
        if stamp != remoteRefStamp {
            remoteRefStamp = stamp
            app?.notifier.resetMergeChecks(self)  // <remote>/<main> moved: re-check merged tickets
        }
        Task { await refresh(loadFiles: true) }
    }

    private func tick() { Task { await refresh(loadFiles: false) } }

    /// One refresh at a time; a request that comes in meanwhile runs once more afterwards.
    private func refresh(loadFiles: Bool) async {
        if refreshing { refreshAgain = refreshAgain || loadFiles; return }
        refreshing = true
        defer { refreshing = false }
        var load = loadFiles
        repeat {
            refreshAgain = false
            let loader = self.loader, queue = loadQueue, bridge = tmux
            let newSnap: RepoSnapshot? = load ? await withCheckedContinuation { cont in
                queue.async { cont.resume(returning: loader.load()) }
            } : nil
            let team = self.team
            let (list, running): ([TmuxPane], Bool) = await Task.detached {
                guard let bridge else { return ([], false) }
                // Only windows whose session isn't running yet: a team at work costs no captures.
                let l = bridge.markingTrust(bridge.panes()) {
                    !$0.name.isEmpty && !Team.nonAgentWindows.contains($0.name) && !team.isRunning($0.name)
                }
                return (l, !l.isEmpty || bridge.serverRunning)
            }.value
            if let newSnap { snap = newSnap; lastLoaded = Date() }
            tmuxRunning = running
            var map: [String: TmuxPane] = [:]
            for p in list where !p.name.isEmpty { map[p.name] = p }
            panes = map
            let old = self.team
            self.team = Team(snap, panes: panes)
            app?.teamChanged(self, from: old, to: self.team)
            load = refreshAgain
        } while refreshAgain || load
    }

    /// What <remote>/<main> points at, read from the ref files (no process).
    private func remoteRef() -> String {
        let git = root.appendingPathComponent(".git")
        let ref = git.appendingPathComponent("refs/remotes/\(snap.config.remote)/\(snap.config.mainBranch)")
        let loose = (try? String(contentsOf: ref, encoding: .utf8)) ?? ""
        let packed = (try? FileManager.default.attributesOfItem(atPath: git.appendingPathComponent("packed-refs").path)[.modificationDate] as? Date)
            .map { "\($0.timeIntervalSince1970)" } ?? ""
        return loose + "|" + packed
    }

    func pane(for name: String) -> TmuxPane? { panes[name] }

    func conversation(_ name: String, day: String) -> [ConversationTurn] { loader.conversation(name: name, day: day) }
    func report(_ day: String) -> StandupReport? { loader.report(day: day) }

    // MARK: commands

    /// Runs one `af` command (~/.agent-factory/current/bin/af) with cwd = the main checkout, the
    /// captured login environment and text on stdin; records it in the Activity panel; reloads afterwards.
    @discardableResult
    func run(_ c: HarnessCommand, reportErrors: Bool = true) async -> ProcessResult {
        let exe = Harness.af(env: env).path
        let entry = ActivityEntry(repo: name, command: c.display, started: Date())
        app?.activity.insert(entry, at: 0)
        if let a = app, a.activity.count > Self.activityLimit { a.activity.removeLast(a.activity.count - Self.activityLimit) }
        let env = commandEnv(c), root = self.root
        let r = await Task.detached { runProcess(exe, [c.program] + c.args, cwd: root, env: env, stdin: c.stdin, timeout: 120) }.value
        if let i = app?.activity.firstIndex(where: { $0.id == entry.id }) { app?.activity[i].result = r }
        reload()
        if !r.ok, reportErrors { app?.lastError = CommandError(command: c.display, result: r, retry: c, repo: self) }
        return r
    }

    /// A read-only `af` call that is not worth an Activity entry (polled while an agent waits).
    func peek(_ c: HarnessCommand) async -> ProcessResult {
        let exe = Harness.af(env: env).path, env = commandEnv(c), root = self.root
        return await Task.detached { runProcess(exe, [c.program] + c.args, cwd: root, env: env, stdin: c.stdin, timeout: 15) }.value
    }

    /// The environment for one command: `af answer` also gets the human token, which shows it was
    /// the person at this Mac who pressed the button (agent sessions are refused without it).
    private func commandEnv(_ c: HarnessCommand) -> [String: String] {
        var e = env
        if c.program == "answer", let token = Harness.humanToken(env: env) { e["AF_HUMAN_TOKEN"] = token }
        return e
    }

    /// Read-only git in the main checkout.
    func git(_ args: [String]) async -> ProcessResult {
        let env = self.env, root = self.root
        let git = LoginEnvironment.which("git", env: env) ?? "/usr/bin/git"
        return await Task.detached { runProcess(git, ["-C", root.path] + args, env: env, timeout: 30) }.value
    }

    func commitExists(_ sha: String) -> Bool {
        let git = LoginEnvironment.which("git", env: env) ?? "/usr/bin/git"
        return runProcess(git, ["-C", root.path, "cat-file", "-e", "\(sha)^{commit}"], env: env, timeout: 5).ok
    }

    func handoffProblems(_ h: Handoff) -> [String] {
        h.problems(keyPattern: snap.config.keyPattern, prefix: snap.config.ticketPrefix, commitExists: commitExists)
    }

    /// The only harness file the app writes directly (Settings).
    func setAwayMinutes(_ n: Int) {
        try? "\(n)\n".write(to: root.appendingPathComponent("agentops/away-minutes"), atomically: true, encoding: .utf8)
        reload()
    }
}

struct CommandError: Identifiable {
    let id = UUID()
    let command: String
    let result: ProcessResult
    let retry: HarnessCommand
    weak var repo: RepoModel?
    var message: String {
        let e = result.err.trimmingCharacters(in: .whitespacesAndNewlines)
        return e.isEmpty ? result.out.trimmingCharacters(in: .whitespacesAndNewlines) : e
    }
}

/// FSEvents on a repo's agentops/ and .git/, coalesced by the stream's own 150 ms latency.
final class FileWatcher {
    private var stream: FSEventStreamRef?
    private let callback: () -> Void

    init(paths: [String], callback: @escaping () -> Void) {
        self.callback = callback
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue().callback()
        }
        stream = FSEventStreamCreate(nil, cb, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, DispatchQueue.global(qos: .utility))
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
    }
}
