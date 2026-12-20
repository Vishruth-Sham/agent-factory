import Foundation

/// The user's login-shell environment, captured once at launch: a GUI app inherits neither
/// /opt/homebrew/bin nor the variables agents rely on (SSH_AUTH_SOCK, API keys, CODEX_HOME).
/// AGENT_*, AGENTOPS_* (but AGENTOPS_TMUX_SESSION, which the CLI honours too), TMUX and TMUX_PANE
/// are removed so the scripts always record the actor as `human`, even if the app was opened from an
/// agent's shell.
public enum LoginEnvironment {
    public static func capture(timeout: TimeInterval = 4) -> [String: String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        // A slow shell profile must not freeze the launch for long: after `timeout` the app goes on
        // with its own environment and the usual tool folders on PATH.
        let r = runProcess(shell, ["-l", "-i", "-c", "env -0"], timeout: timeout)
        var env: [String: String] = [:]
        if r.ok {
            for item in r.out.split(separator: "\0") {
                let (k, found, v) = String(item).partition("=")
                if found, !k.isEmpty, !k.contains("\n") { env[k] = v }
            }
        }
        if env["PATH"] == nil { env = ProcessInfo.processInfo.environment }
        return clean(env)
    }

    public static func clean(_ input: [String: String]) -> [String: String] {
        var env = input
        for k in env.keys where k.hasPrefix("AGENT_") || (k.hasPrefix("AGENTOPS_") && k != "AGENTOPS_TMUX_SESSION")
            || k == "TMUX" || k == "TMUX_PANE" || k == "AF_HUMAN_TOKEN" {
            env.removeValue(forKey: k)
        }
        let path = env["PATH"] ?? ""
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].filter { !path.split(separator: ":").map(String.init).contains($0) }
        env["PATH"] = ([path] + extra).filter { !$0.isEmpty }.joined(separator: ":")
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env
    }

    /// `which`, against the captured PATH.
    public static func which(_ program: String, env: [String: String]) -> String? {
        for dir in (env["PATH"] ?? "").split(separator: ":") {
            let p = "\(dir)/\(program)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }
}

/// One `af` call: the command, its arguments as an array, and text for stdin (`--file -`).
public struct HarnessCommand: Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var program: String          // "agent", "ticket", "msg", "note", "report", "who", "transcripts"
    public var args: [String]
    public var stdin: String?

    public init(_ program: String, _ args: [String], stdin: String? = nil) {
        self.program = program; self.args = args; self.stdin = stdin
    }

    public var display: String {
        (["af", program] + args.map { $0.contains(" ") || $0.isEmpty ? "'\($0)'" : $0 }).joined(separator: " ")
            + (stdin != nil ? " < text" : "")
    }

    public static func == (a: Self, b: Self) -> Bool { a.program == b.program && a.args == b.args && a.stdin == b.stdin }

    // agent ------------------------------------------------------------------------------------
    public struct StartOptions: Equatable, Sendable {
        public var name = "", role = "", lead = "", ticket = "", model = "", effort = "", runtime = "", prompt = ""
        public init() {}
    }

    public static func agentStart(_ o: StartOptions) -> HarnessCommand {
        var a = ["start", o.name]
        if !o.role.isEmpty { a += ["--role", o.role] }
        if !o.lead.isEmpty { a += ["--lead", o.lead] }
        if !o.ticket.isEmpty { a += ["--ticket", o.ticket] }
        if !o.model.isEmpty { a += ["--model", o.model] }
        if !o.effort.isEmpty { a += ["--effort", o.effort] }
        if !o.runtime.isEmpty { a += ["--runtime", o.runtime] }
        if !o.prompt.isEmpty { a += ["--prompt", String(o.prompt.prefix(2000))] }
        return HarnessCommand("agent", a)
    }
    public static func agentResume(_ name: String) -> HarnessCommand { HarnessCommand("agent", ["resume", name]) }
    public static func agentUp() -> HarnessCommand { HarnessCommand("agent", ["up"]) }
    public static func agentDown(checkpoint: Bool) -> HarnessCommand { HarnessCommand("agent", ["down"] + (checkpoint ? ["--checkpoint"] : [])) }
    public static func agentOpen() -> HarnessCommand { HarnessCommand("agent", ["open"]) }

    // ticket -----------------------------------------------------------------------------------
    public struct NewTicket: Equatable, Sendable {
        public var type = "task", title = "", epic = "", component = "", priority = "medium"
        public var assignee = "", lead = "", links = "", body = ""
        public init() {}
    }

    public static func ticketNew(_ t: NewTicket) -> HarnessCommand {
        var a = ["new", "--type", t.type, "--title", t.title, "--priority", t.priority]
        if !t.epic.isEmpty { a += ["--epic", t.epic] }
        if !t.component.isEmpty { a += ["--component", t.component] }
        if !t.assignee.isEmpty { a += ["--assignee", t.assignee] }
        if !t.lead.isEmpty { a += ["--lead", t.lead] }
        if !t.links.isEmpty { a += ["--links", t.links] }
        if !t.body.isEmpty { a += ["--body-file", "-"] }
        return HarnessCommand("ticket", a, stdin: t.body.isEmpty ? nil : t.body)
    }
    public static func ticketMove(_ key: String, _ status: String, reason: String? = nil) -> HarnessCommand {
        HarnessCommand("ticket", ["move", key, status] + (reason.map { ["--reason", $0] } ?? []))
    }
    public static func ticketAssign(_ key: String, _ name: String, lead: String? = nil) -> HarnessCommand {
        HarnessCommand("ticket", ["assign", key, name] + (lead.flatMap { $0.isEmpty ? nil : ["--lead", $0] } ?? []))
    }
    public static func ticketComment(_ key: String, _ text: String) -> HarnessCommand {
        HarnessCommand("ticket", ["comment", key, "--file", "-"], stdin: text)
    }
    public static func ticketLink(_ key: String, _ kind: String, _ other: String) -> HarnessCommand {
        HarnessCommand("ticket", ["link", key, kind, other])
    }

    // msg, note, report ------------------------------------------------------------------------
    public static func msg(_ to: String, _ text: String, ticket: String? = nil) -> HarnessCommand {
        HarnessCommand("msg", [to] + (ticket.flatMap { $0.isEmpty ? nil : ["--ticket", $0] } ?? []) + ["--file", "-"], stdin: text)
    }
    /// `af answer <name> --show --json`: the approval prompt the agent shows right now; sends nothing.
    public static func answerShow(_ name: String) -> HarnessCommand { HarnessCommand("answer", [name, "--show", "--json"]) }
    /// `af answer <name> approve|deny --expect-digest <digest of the whole prompt the user saw> --json`.
    /// The digest covers every line, so a prompt that changed below its first line is refused.
    public static func answer(_ name: String, approve: Bool, digest: String?) -> HarnessCommand {
        HarnessCommand("answer", [name, approve ? "approve" : "deny"] + (digest.map { ["--expect-digest", $0] } ?? []) + ["--json"])
    }
    public static func noteAdd(_ text: String, ticket: String? = nil) -> HarnessCommand {
        HarnessCommand("note", ["add", "--file", "-"] + (ticket.flatMap { $0.isEmpty ? nil : ["--ticket", $0] } ?? []), stdin: text)
    }
    public static func report(date: String? = nil) -> HarnessCommand { HarnessCommand("report", date.map { ["--date", $0] } ?? []) }
    public static func who() -> HarnessCommand { HarnessCommand("who", []) }
    public static func transcriptsCheck() -> HarnessCommand { HarnessCommand("transcripts", ["check"]) }
}

/// What `msg` printed: delivered into the pane, or queued in the inbox.
public enum Delivery: Equatable, Sendable {
    case delivered, queued, failed(String)
    public static func from(_ r: ProcessResult) -> Delivery {
        guard r.ok else { return .failed((r.err.isEmpty ? r.out : r.err).trimmed) }
        return r.out.contains("queued") ? .queued : .delivered
    }
}

/// What `af answer --json` printed: the prompt on screen, and what was sent (or why nothing was).
public struct AnswerResult: Decodable, Equatable, Sendable {
    public var ok: Bool
    public var refused: String?
    public var question: String?
    public var title: String?
    public var detail: [String]?
    public var summary: String?
    public var options: [String]?
    public var sent: String?
    public var chose: String?
    public var answer: String?
    public var cleared: Bool?
    /// Fingerprint of the whole prompt (pass back as --expect-digest).
    public var digest: String?
    /// False when the prompt can't be read whole (top off screen, a dashed line inside the command):
    /// Approve is refused; open the terminal.
    public var complete: Bool?
    public var problem: String?
    /// The command the shell guard recorded when it asked (land, ticket close), if any.
    public var asked_command: String?

    /// Approve is offered only for a prompt read whole that shows what it asks about.
    public var approvable: Bool { ok && complete != false && !(detail ?? []).isEmpty }

    public init(refused: String) { ok = false; self.refused = refused }

    /// Nil when the command printed no JSON (an old harness without `answer`, or a crash).
    public static func from(_ r: ProcessResult) -> AnswerResult? {
        guard let line = r.out.split(separator: "\n").last(where: { $0.hasPrefix("{") }) else { return nil }
        return try? JSONDecoder().decode(AnswerResult.self, from: Data(line.utf8))
    }

    /// "Bash command · touch x" — the prompt as one line for a card.
    public var oneLine: String {
        [title, summary].compactMap { $0 }.filter { !$0.isEmpty }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: " · ")
    }
}

/// `@name` mentions in text, for tagging.
public func mentions(in text: String) -> [String] {
    var out: [String] = []
    for m in text.allMatches("(?:^|[\\s(])@([A-Za-z][\\w.-]*[\\w])") {
        if let n = m[1], !out.contains(n) { out.append(n) }
    }
    return out
}
