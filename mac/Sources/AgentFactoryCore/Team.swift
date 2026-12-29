import Foundation

/// A session's status chip. Exactly the states session_events.py writes, plus the two the dashboard
/// derives (crashed, stale) and the waiting split at away-minutes.
public enum SessionStatus: Equatable, Sendable, Hashable {
    case starting, working, waitingOnYou, needsYou, idle, ended, crashed, stale(minutes: Int), unknown

    public var glyph: String {
        switch self {
        case .starting: "↻"
        case .working: "●"
        case .waitingOnYou: "◔"
        case .needsYou: "▲"
        case .idle: "○"
        case .ended: "–"
        case .crashed: "✕"
        case .stale: "◷"
        case .unknown: "?"
        }
    }

    public var word: String {
        switch self {
        case .starting: "starting"
        case .working: "working"
        case .waitingOnYou: "waiting on you"
        case .needsYou: "needs you"
        case .idle: "idle"
        case .ended: "ended"
        case .crashed: "crashed"
        case .stale(let m): "stale \(m)m"
        case .unknown: "unknown"
        }
    }

    public var isWaiting: Bool { self == .waitingOnYou || self == .needsYou }
    public var isLive: Bool { self != .ended && self != .crashed }
}

/// One session as the app shows it: its latest registry row joined with its live state.
public struct TeamSession: Identifiable, Equatable, Sendable, Hashable {
    public var id: String            // the name, or the session id for a hand-started session
    public var name: String          // "" for a session started by hand
    public var row: RegistryRow
    public var state: SessionStateFile
    public var status: SessionStatus
    public var sinceMinutes: Int?
    public var unreadable: Bool
    public var lead: String
    public var paneDead: Bool
    /// Claude Code asks whether the folder is trusted; the session starts only after a yes.
    public var asksTrust = false

    public var sessionId: String { row.sessionId }
    public var role: String { row.role }
    public var ticket: String { row.ticket.isEmpty ? state["ticket"] : row.ticket }
    public var runtime: String { Roles.runtimeName(row.runtime) }
    public var model: String { row["model"] }
    public var effort: String { row["effort"] }
    public var lastAction: String { state.lastAction }
    public var displayName: String { name.isEmpty ? "you · \(sessionId.prefix(8))" : name }
    public var isLead: Bool { role == "lead" }
    public var isHuman: Bool { name.isEmpty }
}

/// The time-dependent and process-dependent inputs to the rules, so tests can fix them.
public struct Clock: Sendable {
    public var now: Date
    public var pidAlive: @Sendable (Int) -> Bool
    public init(now: Date = Date(), pidAlive: @escaping @Sendable (Int) -> Bool = Clock.realPidAlive) {
        self.now = now; self.pidAlive = pidAlive
    }

    /// `pid_alive`: kill(pid, 0); EPERM counts as alive.
    public static let realPidAlive: @Sendable (Int) -> Bool = { pid in
        if kill(pid_t(pid), 0) == 0 { return true }
        return errno == EPERM
    }
}

public let staleMinutes = 20       // STALE_MIN in bin/status
public let stuckHours = 2          // STUCK_HOURS in bin/status

public struct Team: Sendable {
    public let snap: RepoSnapshot
    public let sessions: [TeamSession]         // every session, oldest start first (ended included)
    public let byName: [String: TeamSession]
    public let clock: Clock

    /// `panes`: live tmux panes by @name, to count a dead pane as crashed.
    public init(_ snap: RepoSnapshot, clock: Clock = Clock(), panes: [String: TmuxPane] = [:]) {
        self.snap = snap
        self.clock = clock
        let latestName = Registry.latestByName(snap.registry)
        var rows: [RegistryRow] = []
        var seenNames = Set<String>()
        for r in Registry.latestBySession(snap.registry) {
            if r.name.isEmpty { rows.append(r); continue }
            guard !seenNames.contains(r.name), let latest = latestName[r.name] else { continue }
            seenNames.insert(r.name)
            rows.append(latest)
        }
        // A Codex window registers at its first prompt: a pane with @name and no row shows as starting.
        for (name, _) in panes where !name.isEmpty && latestName[name] == nil && !Team.nonAgentWindows.contains(name) {
            rows.append(RegistryRow(fields: ["name": name, "role": snap.roles.inferRole(name), "session_id": "pane:\(name)"]))
        }
        let ticketsByKey = Dictionary(snap.tickets.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [TeamSession] = []
        for r in rows {
            var st = snap.states[r.sessionId] ?? SessionStateFile()
            let pane = r.name.isEmpty ? nil : panes[r.name]
            if pane?.asksTrust == true { st = SessionStateFile(raw: ["last_action": Team.trustAsk]) }
            let status = Team.status(st, row: r, clock: clock, away: snap.awayMinutes, pane: pane)
            var lead = r.lead
            if lead.isEmpty, r.role != "lead", let t = ticketsByKey[r.ticket.uppercased()] { lead = t.lead }
            out.append(TeamSession(id: r.name.isEmpty ? r.sessionId : r.name, name: r.name, row: r, state: st,
                                   status: status, sinceMinutes: ISOTime.minutesSince(st.since, now: clock.now),
                                   unreadable: snap.unreadableStates.contains(r.sessionId), lead: lead,
                                   paneDead: pane?.dead ?? false, asksTrust: pane?.asksTrust ?? false))
        }
        out.sort { $0.row.startedAt < $1.row.startedAt }
        sessions = out
        byName = Dictionary(out.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
    }

    public static let trustAsk = "Claude Code asks: do you trust this folder?"

    /// Whether `name`'s hooks say it runs. If not, its window may be showing the trust question.
    public func isRunning(_ name: String) -> Bool {
        guard let s = byName[name], !s.asksTrust else { return false }
        switch s.status {
        case .working, .waitingOnYou, .needsYou, .idle, .stale: return true
        case .starting, .ended, .crashed, .unknown: return false
        }
    }

    public static let nonAgentWindows: Set<String> = ["dashboard", "needs-me"]

    public static func status(_ st: SessionStateFile, row: RegistryRow, clock: Clock, away: Int, pane: TmuxPane?) -> SessionStatus {
        if pane?.asksTrust == true { return .waitingOnYou }
        if row.sessionId.hasPrefix("pane:") { return pane?.dead == true ? .crashed : .starting }
        let raw = st.state
        if raw != "ended" {
            if let pid = st.pid, pid > 0, !clock.pidAlive(pid) { return .crashed }
            if pane?.dead == true { return .crashed }
        }
        switch raw {
        case "starting": return .starting
        case "working":
            if let m = ISOTime.minutesSince(st.updatedAt, now: clock.now), m >= staleMinutes { return .stale(minutes: m) }
            return .working
        case "waiting for you":
            let m = ISOTime.minutesSince(st.since, now: clock.now)
            return (m ?? 0) >= away ? .needsYou : .waitingOnYou
        case "idle": return .idle
        case "ended": return .ended
        default: return .unknown
        }
    }

    // MARK: groups

    public var live: [TeamSession] { sessions.filter { $0.status != .ended } }
    public var leads: [TeamSession] { sessions.filter { $0.isLead && $0.status != .ended } }
    public var allLeadNames: [String] { Registry.leads(snap.registry) }

    /// Waiting on the human, oldest wait first.
    public var needsYou: [TeamSession] {
        sessions.filter { $0.status.isWaiting }.sorted { ($0.sinceMinutes ?? 0) > ($1.sinceMinutes ?? 0) }
    }

    public var crashed: [TeamSession] { sessions.filter { $0.status == .crashed } }

    /// Engineers and other non-leads under `lead` (registry lead, else their ticket's lead).
    public func members(of lead: String) -> [TeamSession] {
        live.filter { !$0.isLead && !$0.isHuman && $0.lead == lead }.sorted { $0.name < $1.name }
    }

    /// Sessions with no lead that are not leads: qa, debug, cto, ops, the scrum master, you.
    public var noTeam: [TeamSession] {
        live.filter { !$0.isLead && ($0.lead.isEmpty || !allLeadNames.contains($0.lead)) }
    }

    // MARK: tickets

    public func openTicket(of name: String) -> Ticket? {
        snap.tickets.first { $0.assignee == name && ["in-progress", "blocked", "in-review"].contains($0.status) }
    }

    public func blockedBy(_ t: Ticket) -> [String] {
        snap.links(t).filter { $0.kind == "blocked-by" }.map(\.other)
    }

    // MARK: assign (port of bin/assign)

    public struct Engineer: Equatable, Sendable, Hashable {
        public var name: String, lead: String, state: String, busy: [String], free: Bool, since: String
    }

    public var engineers: [Engineer] {
        var latest: [(String, RegistryRow)] = []
        for row in snap.registry where !row.name.isEmpty
            && (row.role == "engineer" || snap.roles.inferRole(row.name) == "engineer") {
            if let i = latest.firstIndex(where: { $0.0 == row.name }) { latest[i].1 = row } else { latest.append((row.name, row)) }
        }
        return latest.map { name, row in
            let st = snap.states[row.sessionId] ?? SessionStateFile()
            var state = st.raw["state"] ?? "unknown"
            if state != "ended", let pid = st.pid, pid > 0, !clock.pidAlive(pid) { state = "crashed" }
            let busy = snap.tickets.filter { $0.assignee == name && ["in-progress", "blocked", "in-review"].contains($0.status) }.map(\.key)
            let lead = row.lead.isEmpty ? (snap.tickets.first { $0.assignee == name && !$0.lead.isEmpty }?.lead ?? "") : row.lead
            return Engineer(name: name, lead: lead, state: state, busy: busy,
                            free: ["idle", "starting"].contains(state) && busy.isEmpty, since: st.since)
        }
    }

    public var waitingTickets: [Ticket] {
        let order = ["blocker": 0, "high": 1, "medium": 2, "low": 3]
        return snap.tickets.filter { $0.type != "epic" && ["todo", "backlog"].contains($0.status) && $0.assignee.isEmpty }
            .sorted { (order[$0.priority] ?? 9, $0.key) < (order[$1.priority] ?? 9, $1.key) }
    }

    /// Scrum-master proposals still open: `PROPOSE <KEY> → <eng>` to a lead, with the lead's reply if any.
    public struct Proposal: Equatable, Sendable, Hashable {
        public var key: String, engineer: String, lead: String, at: String, reply: String?
    }

    public var proposals: [Proposal] {
        var out: [Proposal] = []
        for m in snap.messages where m.from == "scrum-master" {
            guard let p = m.text.firstMatch("PROPOSE (\(snap.config.keyPattern)) → (\\S+)"),
                  let key = p[1], let eng = p[2] else { continue }
            if let t = snap.ticket(key), !t.assignee.isEmpty { continue }
            let reply = snap.messages.last { $0.from == m.to && $0.to == "scrum-master" && $0.at >= m.at && $0.text.contains(key) }
            out.removeAll { $0.key == key }
            out.append(Proposal(key: key, engineer: eng, lead: m.to, at: m.at, reply: reply?.text))
        }
        return out
    }

    // MARK: status --brief (port, for the stand-up's Needs attention)

    public var brief: [String] {
        var out: [String] = []
        let leadOfTicket = Dictionary(snap.tickets.map { ($0.key, $0.lead) }, uniquingKeysWith: { a, _ in a })
        for s in Registry.latestBySession(snap.registry) {
            let st = snap.states[s.sessionId] ?? SessionStateFile()
            let status = Team.status(st, row: s, clock: clock, away: snap.awayMinutes, pane: nil)
            let name = s.name.isEmpty ? String(s.sessionId.prefix(8)) : s.name
            if s.role == "lead" { continue }
            _ = leadOfTicket
            switch status {
            case .crashed: out.append("\(name): crashed (no SessionEnd). Resume: af agent resume \(name)")
            case .stale(let m): out.append("\(name): stale (\(m)m quiet) on \(s.ticket.isEmpty ? "no ticket" : s.ticket)")
            case .waitingOnYou, .needsYou: out.append("\(name): waiting for the human")
            default: break
            }
        }
        for t in snap.tickets {
            if t.type == "bug" && t.status == "backlog" {
                out.append("untriaged: \(t.key) \(t.title)")
            } else if ["in-progress", "blocked"].contains(t.status) {
                if let m = ISOTime.minutesSince(t.updated, now: clock.now), m >= stuckHours * 60 {
                    out.append("stuck: \(t.key) \(t.status) for \(m / 60)h (\(t.assignee.isEmpty ? "unassigned" : t.assignee))")
                }
                if t.status == "blocked" {
                    let on = blockedBy(t)
                    out.append("blocked: \(t.key) (\(t.assignee)) on \(on.isEmpty ? "?" : on.joined(separator: ", "))")
                }
            } else if t.status == "in-review" {
                out.append("review waiting: \(t.key) from \(t.assignee)")
            }
        }
        return out
    }

    // MARK: land

    /// The ticket a waiting lead asks to land, in the spec's order: the state file's asked_ticket,
    /// then last_action / asked_command naming `af land <KEY>` (or the old `bin/land`) or `ticket close <KEY>`, then the
    /// command on the lead's visible prompt, then the lead's only in-review ticket.
    public func askedTicket(_ s: TeamSession, paneText: String? = nil) -> String? {
        if !s.state.askedTicket.isEmpty { return s.state.askedTicket.uppercased() }
        let kp = snap.config.keyPattern
        let gate = "(?:bin/land|land|ticket close|ticket move)\\s+(\(kp))"
        for text in [s.state.askedCommand, s.lastAction, paneText ?? ""] {
            if let m = text.firstMatch(gate), let k = m[1] { return k.uppercased() }
        }
        let mine = snap.tickets.filter { $0.status == "in-review" && $0.lead == s.name }
        return mine.count == 1 ? mine[0].key : nil
    }

    /// Whether a waiting session is at an approval gate for land or a ticket close.
    public func isLandAsk(_ s: TeamSession) -> Bool {
        guard s.status.isWaiting else { return false }
        let text = s.state.askedCommand + " " + s.lastAction
        return text.hasPrefix("Approval gate") || text.contains("Approval gate")
            || text.matches("bin/land|\\baf land|ticket close|ticket move \\S+ done")
    }
}
