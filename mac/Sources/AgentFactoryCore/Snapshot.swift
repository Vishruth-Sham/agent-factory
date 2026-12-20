import Foundation

/// Everything the app knows about one repo's team, read from agentops/ (records and settings; the code is in ~/.agent-factory).
/// A pure value: the views and rules read it; `SnapshotLoader` builds it from disk.
public struct RepoSnapshot: Sendable {
    public var root: URL                       // the main checkout
    public var config = HarnessConfig()
    public var roles = Roles(byRole: [:], hasRuntimeColumn: false)
    public var ownership = Ownership(rules: [])
    public var awayMinutes = 10
    public var registry: [RegistryRow] = []
    public var states: [String: SessionStateFile] = [:]     // session id → state
    public var unreadableStates: Set<String> = []           // session ids whose file didn't parse (last good kept)
    public var tickets: [Ticket] = []
    public var notes: [Note] = []
    public var messages: [Message] = []                     // every worklog entry, oldest first
    public var inbox: [String: [InboxItem]] = [:]
    public var reportDays: [String] = []                    // newest first
    public var conversationDays: [String: [String]] = [:]   // name → days, newest first
    public var handoffs: [String: Handoff] = [:]            // "eng/KEY" → handoff
    public var landLockHeld = false
    public var harnessInstalled = false   // set up for agent-factory: agentops/config exists
    public var oldInstall = false         // agent-factory's code still inside the repo: needs `af migrate`
    public var hasMsg = false
    public var loadedAt = Date()

    public init(root: URL) { self.root = root }

    public var agentops: URL { root.appendingPathComponent("agentops") }
    public var repoName: String { root.lastPathComponent }

    public func ticket(_ key: String) -> Ticket? {
        let k = key.uppercased()
        return tickets.first { $0.key == k }
    }

    public func handoff(engineer: String, key: String) -> Handoff? { handoffs["\(engineer)/\(key)"] }

    public func links(_ t: Ticket) -> [Ticket.Link] { t.links(keyPattern: config.keyPattern) }
}

/// Reads a repo's files into a snapshot. Keeps parsed results keyed by path and modification date, so
/// a reload re-parses only the files that changed, and keeps a state file's last good value when it
/// is half-written.
public final class SnapshotLoader: @unchecked Sendable {
    public let root: URL
    private var cache: [String: (Date, Any)] = [:]
    private var lastGoodState: [String: SessionStateFile] = [:]
    private let fm = FileManager.default

    public init(root: URL) { self.root = root }

    private func mtime(_ url: URL) -> Date? {
        (try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    private func cached<T>(_ url: URL, _ parse: (String?) -> T) -> T {
        let m = mtime(url) ?? .distantPast
        if let (d, v) = cache[url.path], d == m, let v = v as? T { return v }
        let v = parse(readText(url))
        cache[url.path] = (m, v)
        return v
    }

    private func list(_ url: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    public func load() -> RepoSnapshot {
        var s = RepoSnapshot(root: root)
        let ao = s.agentops
        s.harnessInstalled = fm.fileExists(atPath: ao.appendingPathComponent("config").path)
        s.oldInstall = fm.fileExists(atPath: ao.appendingPathComponent("bin/agent").path)
        s.hasMsg = Harness.isInstalled() || fm.fileExists(atPath: ao.appendingPathComponent("bin/msg").path)
        s.config = cached(ao.appendingPathComponent("config"), HarnessConfig.parse)
        s.roles = cached(ao.appendingPathComponent("roles.tsv"), Roles.parse)
        let ownership = ao.appendingPathComponent("ownership.tsv")  // .claude/ownership.tsv before 2.0
        s.ownership = cached(fm.fileExists(atPath: ownership.path) ? ownership : root.appendingPathComponent(".claude/ownership.tsv"), Ownership.parse)
        s.awayMinutes = cached(ao.appendingPathComponent("away-minutes")) { Int(($0 ?? "").trimmed) ?? 10 }
        let shared = cached(ao.appendingPathComponent("sessions.tsv"), Registry.parse)
        s.registry = Registry.merge(shared, local: readText(ao.appendingPathComponent("sessions.local.tsv")), root: root)

        let stateDir = ao.appendingPathComponent("state")
        for name in list(stateDir) {
            let url = stateDir.appendingPathComponent(name)
            if name.hasPrefix("inbox-"), name.hasSuffix(".jsonl") {
                let who = String(name.dropFirst("inbox-".count).dropLast(".jsonl".count))
                s.inbox[who] = cached(url, InboxItem.parse)
                continue
            }
            if name == "land.lock" { s.landLockHeld = landLockHeld(url); continue }
            guard SessionStateFile.isStateFileName(name) else { continue }
            let sid = String(name.dropLast(".json".count))
            let parsed: SessionStateFile? = cached(url) { text in
                text.flatMap { $0.data(using: .utf8) }.flatMap(SessionStateFile.parse)
            }
            if let parsed {
                lastGoodState[sid] = parsed
                s.states[sid] = parsed
            } else {
                s.unreadableStates.insert(sid)
                if let last = lastGoodState[sid] { s.states[sid] = last }
            }
        }

        let tdir = ao.appendingPathComponent("tickets")
        let prefix = s.config.ticketPrefix + "-"
        s.tickets = list(tdir).filter { $0.hasPrefix(prefix) && $0.hasSuffix(".md") }.map { name in
            let url = tdir.appendingPathComponent(name)
            return cached(url) { Ticket.parse($0 ?? "", path: url.path) }
        }

        s.notes = cached(ao.appendingPathComponent("notes.md"), Note.parse)

        let wdir = ao.appendingPathComponent("worklog")
        s.messages = list(wdir).filter { $0.hasSuffix(".md") }
            .flatMap { cached(wdir.appendingPathComponent($0), Message.parse) }
            .sorted { $0.at < $1.at }

        s.reportDays = list(ao.appendingPathComponent("reports")).filter { $0.hasSuffix(".md") }
            .map { String($0.dropLast(3)) }.sorted(by: >)

        let cdir = ao.appendingPathComponent("conversations")
        for who in list(cdir) where !who.hasPrefix(".") {
            s.conversationDays[who] = list(cdir.appendingPathComponent(who)).filter { $0.hasSuffix(".md") }
                .map { String($0.dropLast(3)) }.sorted(by: >)
        }

        let hdir = ao.appendingPathComponent("handoffs")
        for eng in list(hdir) where !eng.hasPrefix(".") {
            for f in list(hdir.appendingPathComponent(eng)) where f.hasSuffix(".md") {
                let url = hdir.appendingPathComponent(eng).appendingPathComponent(f)
                s.handoffs["\(eng)/\(f.dropLast(3))"] = cached(url) { Handoff(text: $0 ?? "") }
            }
        }
        s.loadedAt = Date()
        return s
    }

    /// Held when another process has a flock on the file (land holds it while a real land runs).
    private func landLockHeld(_ url: URL) -> Bool {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { flock(fd, LOCK_UN); return false }
        return true
    }

    public func conversation(name: String, day: String) -> [ConversationTurn] {
        cached(root.appendingPathComponent("agentops/conversations/\(name)/\(day).md"), ConversationTurn.parse)
    }

    public func report(day: String) -> StandupReport? {
        let url = root.appendingPathComponent("agentops/reports/\(day).md")
        guard let t = readText(url) else { return nil }
        return StandupReport(day: day, text: t)
    }
}
