import AgentFactoryCore
import AppKit
import Foundation
import UserNotifications

/// macOS notifications, one per event: state transitions are remembered per session id, so a reload
/// never re-notifies. Needs-you kinds are time-sensitive; all respect Focus.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    weak var app: AppModel?
    private var sentWaiting: [String: String] = [:]       // session id → `since` it was notified for
    private var sentAway: Set<String> = []                // "sid|since" re-sent at away-minutes
    private var sentCrash: Set<String> = []
    private var sentStale: Set<String> = []
    private var sentDone: Set<String> = []
    private var sentMerged: Set<String> = []
    private var sentTicketFlags: Set<String> = []
    private var seenNotes: [URL: Int] = [:]
    private var pendingNotes: [URL: [Note]] = [:]
    private var notesTimer: [URL: Date] = [:]
    private var primed: Set<URL> = []
    private var mergeChecks: [String: Bool] = [:]
    private var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    override init() {
        super.init()
        guard available else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        let review = UNNotificationAction(identifier: "review", title: "Review", options: [.foreground])
        let resume = UNNotificationAction(identifier: "resume", title: "Resume", options: [])
        let open = UNNotificationAction(identifier: "open", title: "Open", options: [.foreground])
        c.setNotificationCategories([
            UNNotificationCategory(identifier: "needs", actions: [review], intentIdentifiers: []),
            UNNotificationCategory(identifier: "crash", actions: [resume, open], intentIdentifiers: []),
            UNNotificationCategory(identifier: "plain", actions: [open], intentIdentifiers: []),
        ])
    }

    private func on(_ kind: String) -> Bool { app?.prefs.notify[kind] ?? true }

    func diff(_ r: RepoModel, old: Team, new: Team) {
        let first = !primed.contains(r.id)
        primed.insert(r.id)
        for s in new.sessions {
            let sid = "\(r.id.path)|\(s.sessionId)"  // per repo: ids and keys can repeat across repos
            // needs you: on entering the wait, then again at away-minutes
            if s.status.isWaiting {
                if sentWaiting[sid] != s.state.since {
                    sentWaiting[sid] = s.state.since
                    if !first, on("needs you") { needsYou(r, s, team: new, urgent: false) }
                }
                let key = "\(sid)|\(s.state.since)"
                if s.status == .needsYou, !sentAway.contains(key) {
                    sentAway.insert(key)
                    if on("needs you") { needsYou(r, s, team: new, urgent: true) }
                }
            } else {
                sentWaiting[sid] = nil
            }
            if s.status == .crashed, !sentCrash.contains(sid) {
                sentCrash.insert(sid)
                if !first, on("crashed") {
                    post(r, title: "\(s.displayName) crashed", body: "Its transcript is saved.", category: "crash",
                         info: ["session": s.id, "kind": "crash"])
                }
            } else if s.status != .crashed { sentCrash.remove(sid) }
            if case .stale(let m) = s.status, !sentStale.contains(sid) {
                sentStale.insert(sid)
                if !first, on("stale") { post(r, title: "\(s.displayName) is stale", body: "No activity for \(plural(m, "minute")).", info: ["session": s.id]) }
            } else if s.status == .working { sentStale.remove(sid) }
        }
        for t in new.snap.tickets {
            if t.status == "done", !t.fixedIn.isEmpty, !sentDone.contains("\(r.id.path)|\(t.key)") {
                sentDone.insert("\(r.id.path)|\(t.key)")
                if !first, old.snap.ticket(t.key)?.status != "done", on("merged") {
                    post(r, title: "✓ Merged into \(r.mainBranch)", body: "\(t.fixedIn.prefix(7)) · \(t.title)", info: ["screen": "board", "ticket": t.key])
                }
            }
            for (flag, kind, cond) in [("blocked", "blocked", t.status == "blocked"),
                                       ("untriaged", "untriaged", t.type == "bug" && t.status == "backlog")] where cond {
                let k = "\(r.id.path)|\(t.key)|\(flag)"
                if !sentTicketFlags.contains(k) {
                    sentTicketFlags.insert(k)
                    if !first, on(kind) { post(r, title: "\(t.key) \(flag)", body: t.title, info: ["ticket": t.key]) }
                }
            }
        }
        checkMergedNotClosed(r, team: new)
        // new shared notes, batched per minute
        let count = new.snap.notes.count
        if let prev = seenNotes[r.id], count > prev {
            pendingNotes[r.id, default: []] += new.snap.notes.suffix(count - prev).filter { $0.who != "human" }
            if notesTimer[r.id] == nil { notesTimer[r.id] = Date() }
        }
        seenNotes[r.id] = count
        if let t0 = notesTimer[r.id], Date().timeIntervalSince(t0) >= 60 {
            let batch = pendingNotes[r.id] ?? []
            pendingNotes[r.id] = []; notesTimer[r.id] = nil
            if !batch.isEmpty, on("notes") {
                post(r, title: batch.count == 1 ? "1 new shared note" : "\(batch.count) new shared notes",
                     body: "\(batch[0].who): \(batch[0].text)", info: ["screen": "notes"])
            }
        }
    }

    private func needsYou(_ r: RepoModel, _ s: TeamSession, team: Team, urgent: Bool) {
        var body = s.lastAction
        var info: [String: String] = ["session": s.id, "kind": "needs"]
        if team.isLandAsk(s), let key = team.askedTicket(s, paneText: app?.preview(s.name, in: r)) {
            body = "Land \(key) into \(r.mainBranch)?"
            if let t = team.snap.ticket(key), let h = team.snap.handoff(engineer: t.assignee, key: key) {
                let c = h.counts
                if !c.isEmpty { body += " · \(c["passed"] ?? 0) passed, \(c["failed"] ?? 0) failed" }
            }
            info["land"] = key
        }
        post(r, title: "\(s.displayName) needs you", body: body, category: "needs", info: info,
             level: .timeSensitive, sound: urgent)
    }

    /// An in-review ticket whose handoff COMMIT is already in <remote>/<main> while no land runs.
    private func checkMergedNotClosed(_ r: RepoModel, team: Team) {
        guard !team.snap.landLockHeld else { return }
        let ref = "\(team.snap.config.remote)/\(team.snap.config.mainBranch)"
        for t in team.snap.tickets where t.status == "in-review" {
            guard let h = team.snap.handoff(engineer: t.assignee, key: t.key), !h.commit.isEmpty else { continue }
            let k = "\(r.id.path)|\(t.key)|\(h.commit)"
            if mergeChecks[k] != nil { continue }
            mergeChecks[k] = false
            Task {
                let res = await r.git(["merge-base", "--is-ancestor", h.commit, ref])
                mergeChecks[k] = res.ok
                if res.ok, !sentMerged.contains(k), on("merged") {
                    sentMerged.insert(k)
                    post(r, title: "! \(t.key) merged but not closed", body: t.title, info: ["ticket": t.key, "session": t.lead])
                }
            }
        }
    }

    /// Called when <remote>/<main> moves (RepoModel watches the ref), so the merge check re-runs for
    /// tickets merged after their first check.
    func resetMergeChecks(_ r: RepoModel) {
        let prefix = "\(r.id.path)|"
        for k in mergeChecks.keys where k.hasPrefix(prefix) && mergeChecks[k] == false { mergeChecks.removeValue(forKey: k) }
    }

    func mergedNotClosed(_ r: RepoModel, _ key: String) -> Bool {
        mergeChecks.contains { $0.key.hasPrefix("\(r.id.path)|\(key)|") && $0.value }
    }

    private func post(_ r: RepoModel, title: String, body: String, category: String = "plain", info: [String: String],
                      level: UNNotificationInterruptionLevel = .active, sound: Bool = false) {
        guard available else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = String(body.prefix(200))
        c.categoryIdentifier = category
        c.interruptionLevel = level
        if sound { c.sound = .default }
        if (app?.repos.count ?? 0) > 1 { c.subtitle = r.name }
        var i = info; i["repo"] = r.id.path
        c.userInfo = i
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo as? [String: String] ?? [:]
        let action = response.actionIdentifier
        Task { @MainActor in
            self.handle(info, action: action)
            completionHandler()
        }
    }

    private func handle(_ info: [String: String], action: String) {
        guard let app else { return }
        if let p = info["repo"], let r = app.repos.first(where: { $0.root.path == p }) { app.selectedRepoID = r.id }
        if action == "resume", let s = info["session"], let r = app.repo {
            Task { await r.run(.agentResume(s)) }
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        if let key = info["land"] { app.open(.overview); app.openLand(key) }
        else if let key = info["ticket"] { app.open(.board); app.openTicket(key) }
        else if info["screen"] == "notes" { app.open(.notes) }
        else if info["screen"] == "board" { app.open(.board) }
        if let s = info["session"] { app.openTerminal(s) }
    }
}
