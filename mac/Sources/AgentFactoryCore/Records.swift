import Foundation

// Parsers for the harness's files. Each is a port of the Python reader named in its comment, and each
// is lenient: a malformed line is skipped, never thrown to the UI.

// MARK: - sessions.tsv (read_registry)

public struct RegistryRow: Equatable, Sendable, Hashable {
    public var fields: [String: String]
    public subscript(_ k: String) -> String { fields[k] ?? "" }
    public var name: String { self["name"] }
    public var role: String { self["role"] }
    public var sessionId: String { self["session_id"] }
    public var lead: String { self["lead"] }
    public var ticket: String { self["ticket"] }
    public var runtime: String { self["runtime"] }
    public var startedAt: String { self["started_at"] }
    public init(fields: [String: String]) { self.fields = fields }
}

public enum Registry {
    public static func parse(_ text: String?) -> [RegistryRow] {
        let lines = (text ?? "").lines
        guard let first = lines.first else { return [] }
        let header = first.components(separatedBy: "\t")
        var rows: [RegistryRow] = []
        for line in lines.dropFirst() where !line.trimmed.isEmpty {
            var values = line.components(separatedBy: "\t")
            if values.count < header.count { values += Array(repeating: "", count: header.count - values.count) }
            var f: [String: String] = [:]
            for (i, h) in header.enumerated() { f[h] = values[i] }
            rows.append(RegistryRow(fields: f))
        }
        return rows
    }

    /// sessions.tsv joined with this machine's sessions.local.tsv (port of `read_registry`): the shared
    /// file keeps `cwd` relative to the repo and no transcript path; the local file has both, absolute,
    /// keyed by (session_id, started_at). A relative cwd with no local row is made absolute.
    public static func merge(_ rows: [RegistryRow], local: String?, root: URL) -> [RegistryRow] {
        var mine: [String: RegistryRow] = [:]
        for r in parse(local) { mine[r.sessionId + "\t" + r.startedAt] = r }
        return rows.map { row in
            var f = row.fields
            if let m = mine[row.sessionId + "\t" + row.startedAt] {
                for k in ["cwd", "transcript_path"] where !m[k].isEmpty { f[k] = m[k] }
            }
            let cwd = f["cwd"] ?? ""
            if cwd == "." { f["cwd"] = root.path }
            else if !cwd.isEmpty, !cwd.hasPrefix("/") { f["cwd"] = root.appendingPathComponent(cwd).standardizedFileURL.path }
            return RegistryRow(fields: f)
        }
    }

    /// Latest row per name, in first-seen order (`latest_by_name` for every name).
    public static func latestByName(_ rows: [RegistryRow]) -> [String: RegistryRow] {
        var out: [String: RegistryRow] = [:]
        for r in rows where !r.name.isEmpty { out[r.name] = r }
        return out
    }

    /// Latest row per session id, in order of first appearance (`sessions()` in bin/status).
    public static func latestBySession(_ rows: [RegistryRow]) -> [RegistryRow] {
        var order: [String] = []
        var map: [String: RegistryRow] = [:]
        for r in rows {
            if map[r.sessionId] == nil { order.append(r.sessionId) }
            map[r.sessionId] = r
        }
        return order.compactMap { map[$0] }
    }

    /// Every lead that has ever run, oldest first (`leads()`).
    public static func leads(_ rows: [RegistryRow]) -> [String] {
        var seen: [String] = []
        for r in rows where r.role == "lead" && !r.name.isEmpty && !seen.contains(r.name) { seen.append(r.name) }
        return seen
    }
}

// MARK: - state/<sid>.json (read_state)

public struct SessionStateFile: Equatable, Sendable, Hashable {
    public var raw: [String: String]
    public var pid: Int?
    public subscript(_ k: String) -> String { raw[k] ?? "" }
    public var state: String { self["state"] }
    public var since: String { self["since"] }
    public var updatedAt: String { self["updated_at"] }
    public var lastAction: String { self["last_action"] }
    public var askedTool: String { self["asked_tool"] }
    public var askedCommand: String { self["asked_command"] }
    public var askedTicket: String { self["asked_ticket"] }
    public var sessionId: String { self["session_id"] }

    public init(raw: [String: String] = [:], pid: Int? = nil) { self.raw = raw; self.pid = pid }

    /// nil when the file is not JSON (half-written): the caller keeps the last good value.
    public static func parse(_ data: Data) -> SessionStateFile? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var raw: [String: String] = [:]
        var pid: Int?
        for (k, v) in obj {
            switch v {
            case let s as String: raw[k] = s
            case let n as NSNumber:
                raw[k] = n.stringValue
                if k == "pid" { pid = n.intValue }
            default: break
            }
        }
        if pid == nil, let s = raw["pid"], let n = Int(s) { pid = n }
        return SessionStateFile(raw: raw, pid: pid)
    }

    /// Files in state/ that are not a session's state (the watcher ignores them).
    public static func isStateFileName(_ name: String) -> Bool {
        name.hasSuffix(".json") && !name.hasPrefix(".") && !name.hasPrefix("inbox-")
            && !name.hasSuffix(".turn.jsonl") && !name.hasSuffix(".tmp")
    }
}

// MARK: - tickets/<KEY>-<slug>.md (parse_ticket, ticket_links)

public struct TicketEntry: Equatable, Sendable, Hashable {
    public var at: String
    public var who: String
    public var text: String
}

public struct Ticket: Equatable, Sendable, Identifiable, Hashable {
    public var fields: [String: String]
    public var body: String
    public var path: String
    public var id: String { key }
    public subscript(_ k: String) -> String { fields[k] ?? "" }
    public var key: String { self["key"] }
    public var type: String { self["type"] }
    public var title: String { self["title"] }
    public var status: String { self["status"] }
    public var priority: String { self["priority"] }
    public var assignee: String { self["assignee"] }
    public var lead: String { self["lead"] }
    public var epic: String { self["epic"] }
    public var reporter: String { self["reporter"] }
    public var fixedIn: String { self["fixed_in"] }
    /// The lead's test command; land runs it and refuses a handoff whose command differs.
    public var verify: String { self["verify"] }
    public var updated: String { self["updated"] }
    public var created: String { self["created"] }

    public static func parse(_ text: String, path: String = "") -> Ticket {
        let (head, _, body) = text.partition("\n---\n")
        var f: [String: String] = [:]
        for line in head.lines where line.contains(":") {
            let (k, _, v) = line.partition(":")
            f[k.trimmed] = v.trimmed
        }
        return Ticket(fields: f, body: body, path: path)
    }

    /// `ticket_links`: (kind, other key) pairs.
    public func links(keyPattern: String) -> [Link] {
        self["links"].components(separatedBy: ";").compactMap { part in
            guard let m = part.trimmed.firstMatch("^(blocks|blocked-by|relates|caused-by|parent)\\s+(\(keyPattern))"),
                  let kind = m[1], let other = m[2] else { return nil }
            return Link(kind: kind, other: other)
        }
    }

    public struct Link: Equatable, Sendable, Hashable { public var kind: String; public var other: String }

    func section(_ name: String) -> String {
        let (_, found, rest) = body.partition("## \(name)\n")
        guard found else { return "" }
        if let r = rest.range(of: "\n## ") { return String(rest[..<r.lowerBound]) }
        return rest
    }

    /// The `## Description` section as written.
    public var description: String { section("Description").trimmed }

    /// `- <time> · <who> · <text>` entries; later lines of an entry are indented by two spaces.
    static func entries(_ text: String) -> [TicketEntry] {
        var out: [TicketEntry] = []
        for line in text.lines {
            if line.hasPrefix("- "), let m = line.firstMatch("^- (\\S+) · (\\S+) · (.*)$") {
                out.append(TicketEntry(at: m[1] ?? "", who: m[2] ?? "", text: m[3] ?? ""))
            } else if line.hasPrefix("  "), !out.isEmpty {
                out[out.count - 1].text += "\n" + line.dropFirst(2)
            }
        }
        return out
    }

    public var comments: [TicketEntry] { Ticket.entries(section("Comments")) }
    public var history: [TicketEntry] { Ticket.entries(section("History")) }

    /// First line of the Description without markdown or its leading label (`description()` in bin/status).
    public var summaryLine: String {
        let (_, found, rest) = body.partition("## Description")
        guard found, let first = rest.lines.map(\.trimmed).first(where: { !$0.isEmpty }), !first.hasPrefix("## ") else { return "" }
        var s = first.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        if let m = s.firstMatch("^(Goal\\.|Repro:)\\s*"), let all = m[0] { s.removeFirst(all.count) }
        return s
    }

    public static let statuses = ["backlog", "todo", "in-progress", "blocked", "in-review", "done", "wontfix"]

    /// TRANSITIONS in bin/ticket.
    public static let transitions: [String: Set<String>] = [
        "backlog": ["todo", "in-progress", "blocked", "wontfix"],
        "todo": ["backlog", "in-progress", "blocked", "wontfix"],
        "in-progress": ["blocked", "in-review", "todo", "wontfix"],
        "blocked": ["in-progress", "todo", "wontfix"],
        "in-review": ["in-progress", "done", "wontfix"],
        "done": ["in-progress"],
        "wontfix": ["todo"],
    ]

    public static func canMove(from: String, to: String) -> Bool { transitions[from]?.contains(to) ?? false }
}

// MARK: - notes.md (read_notes)

public struct Note: Equatable, Sendable, Hashable, Identifiable {
    public var at: String, who: String, ticket: String, text: String
    public var id: String { at + who + text.prefix(40) }

    public static func parse(_ text: String?) -> [Note] {
        var out: [Note] = []
        for line in (text ?? "").lines {
            if let m = line.firstMatch("^- (\\S+) · (\\S+)(?: · \\[([^\\]]+)\\])? · (.*)$") {
                out.append(Note(at: m[1] ?? "", who: m[2] ?? "", ticket: m[3] ?? "", text: m[4] ?? ""))
            } else if line.hasPrefix("  "), !out.isEmpty {
                out[out.count - 1].text += "\n" + line.dropFirst(2)
            }
        }
        return out
    }
}

// MARK: - worklog/<sender>.md (log_message)

public struct Message: Equatable, Sendable, Hashable, Identifiable {
    public var at: String, from: String, to: String, text: String
    public var queued: Bool
    public var id: String { "\(at)|\(from)|\(to)|\(text.prefix(40))" }

    /// `### <time> · <from> → <to>[ · queued][ · msg <id>]` then the text.
    public static func parse(_ text: String?) -> [Message] {
        var out: [Message] = []
        var body: [String] = []
        func flush() {
            if !out.isEmpty { out[out.count - 1].text = body.joined(separator: "\n").trimmed }
            body = []
        }
        for line in (text ?? "").lines {
            if line.hasPrefix("### "), let m = line.firstMatch("^### (\\S+) · (\\S+) → (\\S+)(.*)$") {
                flush()
                let rest = m[4] ?? ""
                out.append(Message(at: m[1] ?? "", from: m[2] ?? "", to: m[3] ?? "", text: "",
                                   queued: rest.contains("· queued")))
            } else if !out.isEmpty {
                body.append(line)
            }
        }
        flush()
        return out
    }

    /// `[WEB-003] text` → ("WEB-003", "text").
    public var ticketAndText: (String, String) {
        if let m = text.firstMatch("^\\[([A-Z]+-\\d+)\\] ?([\\s\\S]*)$") { return (m[1] ?? "", m[2] ?? "") }
        return ("", text)
    }
}

/// state/inbox-<name>.jsonl: messages queued for a session.
public struct InboxItem: Equatable, Sendable, Hashable {
    public var at: String, from: String, ticket: String, text: String
    public static func parse(_ text: String?) -> [InboxItem] {
        (text ?? "").lines.compactMap { line in
            guard let d = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
            return InboxItem(at: o["at"] as? String ?? "", from: o["from"] as? String ?? "",
                             ticket: o["ticket"] as? String ?? "", text: o["text"] as? String ?? "")
        }
    }
}

// MARK: - conversations/<name>/<date>.md (write_turn)

public struct ConversationTurn: Equatable, Sendable, Hashable, Identifiable {
    public var at: String
    public var who: String          // "human" or "message from <name>"
    public var to: String
    public var session: String
    public var prompt: String
    public var actions: [String]
    public var answer: String
    public var id: String { at + session + prompt.prefix(30) }

    public var fromName: String {
        who.hasPrefix("message from ") ? String(who.dropFirst("message from ".count)) : who
    }

    /// One row type per action label, as the Sessions log shows them.
    public static func kind(of action: String) -> String {
        if action.hasPrefix("✗ refused") { return "✗ refused" }
        if action.hasPrefix("✗ failed") { return "✗ failed" }
        let head = action.partition(":").0.trimmed
        return head.isEmpty ? "action" : head
    }

    public static func parse(_ text: String?) -> [ConversationTurn] {
        var out: [ConversationTurn] = []
        let chunks = (text ?? "").components(separatedBy: "\n---\n")
        for chunk in chunks {
            let lines = chunk.lines
            guard let hi = lines.firstIndex(where: { $0.hasPrefix("### ") }),
                  let m = lines[hi].firstMatch("^### (\\S+) · (.+?) → (\\S+) · session (\\S+)") else { continue }
            var prompt: [String] = [], actions: [String] = [], answer: [String] = []
            var mode = 0
            for line in lines[(hi + 1)...] {
                if line == "**What it did:**" { mode = 1; continue }
                if line == "**Answer:**" { mode = 2; continue }
                switch mode {
                case 0: if line.hasPrefix(">") { prompt.append(line.hasPrefix("> ") ? String(line.dropFirst(2)) : String(line.dropFirst())) }
                case 1: if line.hasPrefix("- ") { actions.append(String(line.dropFirst(2))) }
                default: answer.append(line)
                }
            }
            var a = answer.joined(separator: "\n").trimmed
            if a == "_(none)_" { a = "" }
            out.append(ConversationTurn(at: m[1] ?? "", who: m[2] ?? "", to: m[3] ?? "", session: m[4] ?? "",
                                        prompt: prompt.joined(separator: "\n"), actions: actions, answer: a))
        }
        return out
    }
}

// MARK: - handoffs/<engineer>/<KEY>.md

public struct Handoff: Equatable, Sendable {
    public var text: String
    public func field(_ k: String) -> String {
        text.firstMatch("^\(k):\\s*(.+)$", options: .anchorsMatchLines)?[1]?.trimmed ?? ""
    }
    public var commit: String { field("COMMIT").split(separator: " ").first.map(String.init) ?? "" }
    public var verify: String { field("VERIFY").trimmingCharacters(in: CharacterSet(charactersIn: "`")) }

    /// executed=, passed=, failed=, skipped= from the RESULT line.
    public var counts: [String: Int] {
        var out: [String: Int] = [:]
        for m in field("RESULT").allMatches("(executed|passed|failed|skipped)=(\\d+)") {
            if let k = m[1], let v = m[2], let n = Int(v) { out[k] = n }
        }
        return out
    }

    /// Port of `handoff_problems`; `commitExists` runs `git cat-file -e <sha>^{commit}`.
    public func problems(keyPattern: String, prefix: String, commitExists: (String) -> Bool) -> [String] {
        var problems: [String] = []
        var found: [String: String] = [:]
        for k in ["TICKET", "COMMIT", "VERIFY", "RESULT"] {
            let m = text.firstMatch("^\(k):\\s*(.+)$", options: .anchorsMatchLines)?[1]
            if let m { found[k] = m }
            if m == nil || m!.trimmed.isEmpty || m!.trimmed.hasPrefix("<") {
                problems.append("\(k): missing (a line starting '\(k):')")
            }
        }
        if let c = found["COMMIT"] {
            let sha = c.trimmed.split(separator: " ").first.map(String.init) ?? ""
            if !sha.fullMatch("[0-9a-f]{40}") {
                problems.append("COMMIT: must be the full 40-character SHA")
            } else if !commitExists(sha) {
                problems.append("COMMIT: \(sha.prefix(10)) is not a commit in this repository")
            }
        }
        if let r = found["RESULT"], !r.matches("\\d+\\s+(passed|failed|tests?)|executed=\\d+") {
            problems.append("RESULT: paste the runner's own summary line with counts (the VERIFY RESULT line from af verify)")
        }
        if let t = found["TICKET"], !t.matches(keyPattern) {
            problems.append("TICKET: must name a ticket key like \(prefix)-012")
        }
        return problems
    }
}

// MARK: - reports/<date>.md (bin/report)

public struct StandupReport: Equatable, Sendable {
    public var day: String
    public var text: String

    public func section(_ name: String) -> String {
        let (_, found, rest) = text.partition("## \(name)")
        guard found else { return "" }
        let body = rest.drop(while: { $0 != "\n" })
        if let r = body.range(of: "\n## ") { return String(body[..<r.lowerBound]).trimmed }
        return String(body).trimmed
    }

    public var generatedLine: String {
        text.lines.first(where: { $0.hasPrefix("_Generated") })?.trimmingCharacters(in: CharacterSet(charactersIn: "_")) ?? ""
    }

    /// `**status** (n)` groups of `- KEY · title · who` lines in ## Tickets.
    public var ticketsByStatus: [(status: String, lines: [String])] {
        var out: [(String, [String])] = []
        for line in section("Tickets").lines {
            if let m = line.firstMatch("^\\*\\*(\\S+)\\*\\* \\(\\d+\\)") { out.append((m[1] ?? "", [])) }
            else if line.hasPrefix("- "), !out.isEmpty { out[out.count - 1].1.append(String(line.dropFirst(2))) }
        }
        return out
    }

    public var changesToday: [String] {
        section("Changes today").lines.filter { $0.hasPrefix("- ") && $0 != "- none" }.map { String($0.dropFirst(2)) }
    }

    /// Sum of counts across "## Test runs today".
    public var testCounts: [String: Int] {
        var out: [String: Int] = [:]
        for m in section("Test runs today").allMatches("(\\d+) (passed|failed|skipped|error|errors)") {
            if let n = Int(m[1] ?? ""), let w = m[2] { out[w, default: 0] += n }
        }
        return out
    }

    public var leadNotes: String { section("Notes (lead)") }
}
