import Foundation
import Testing
@testable import AgentFactoryCore

/// Swift ports against answers produced by the Python code (scripts/make-fixtures.py), so the two
/// can't drift silently.
struct Golden {
    static let dir = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
    static let repo = dir.appendingPathComponent("shop-web")
    static let answers: [String: Any] = {
        let d = try! Data(contentsOf: dir.appendingPathComponent("answers.json"))
        return try! JSONSerialization.jsonObject(with: d) as! [String: Any]
    }()
    static let snap = SnapshotLoader(root: repo).load()
    static let dead = 999_999
    static let clock = Clock(now: ISOTime.parse((answers["tickets"] as! [String: [String: String]])["WEB-002"]!["updated"])!
                                 .addingTimeInterval(60), pidAlive: { $0 != dead })
    static var team: Team { Team(snap, clock: clock) }
    static func a<T>(_ k: String) -> T { answers[k] as! T }
}

@Test func config() {
    let want: [String: String] = Golden.a("config")
    #expect(Golden.snap.config.values == want)
    #expect(Golden.snap.config.ticketPrefix == "WEB")
}

@Test func roles() {
    let want: [String: [String: Any]] = Golden.a("roles")
    #expect(Set(Golden.snap.roles.byRole.keys) == Set(want.keys))
    for (role, w) in want {
        let r = Golden.snap.roles.byRole[role]!
        #expect(r.model == w["model"] as! String && r.effort == w["effort"] as! String)
        #expect(r.worktree == w["worktree"] as! Bool && r.runtime == w["runtime"] as! String)
    }
    #expect(Golden.snap.roles.hasRuntimeColumn)
}

@Test func inferRole() {
    let want: [String: String] = Golden.a("infer_role")
    for (name, role) in want { #expect(Golden.snap.roles.inferRole(name) == role, "\(name)") }
}

@Test func registry() {
    #expect(Golden.snap.registry.count == Golden.a("registry_rows") as Int)
    let want: [String: String] = Golden.a("latest_by_name")
    #expect(Registry.latestByName(Golden.snap.registry).mapValues(\.sessionId) == want)
    #expect(Registry.leads(Golden.snap.registry) == Golden.a("leads") as [String])
}

@Test func tickets() {
    let want: [String: [String: String]] = Golden.a("tickets")
    let bodies: [String: String] = Golden.a("ticket_bodies")
    #expect(Set(Golden.snap.tickets.map(\.key)) == Set(want.keys))
    for t in Golden.snap.tickets {
        #expect(t.fields == want[t.key]!, "\(t.key)")
        #expect(t.body == bodies[t.key]!)
    }
    let links: [String: [[String]]] = Golden.a("links")
    for t in Golden.snap.tickets {
        #expect(Golden.snap.links(t).map { [$0.kind, $0.other] } == links[t.key]!)
    }
    let t2 = Golden.snap.ticket("web-002")!
    #expect(t2.comments.count == 1 && t2.comments[0].text.contains("\n@eng-cart check rounding."))
    #expect(t2.history.last?.text == "status in-progress → in-review")
    #expect(t2.summaryLine == "Apply line discounts before summing.")
}

@Test func transitions() {
    let want: [String: [String]] = Golden.a("transitions")
    #expect(Ticket.transitions.mapValues { $0.sorted() } == want)
}

@Test func notes() {
    let want: [[String: String]] = Golden.a("notes")
    #expect(Golden.snap.notes.map { ["at": $0.at, "who": $0.who, "ticket": $0.ticket, "text": $0.text] } == want)
}

@Test func handoffs() {
    let want: [String: [String]] = Golden.a("handoff_problems")
    let commits: [String] = Golden.a("commits")
    let s = Golden.snap
    for (key, eng) in [("WEB-002", "eng-cart"), ("WEB-003", "eng-search")] {
        let got = s.handoff(engineer: eng, key: key)!.problems(keyPattern: s.config.keyPattern, prefix: "WEB",
                                                               commitExists: { commits.contains($0) })
        #expect(got == want[key]!, "\(key)")
    }
    #expect(s.handoff(engineer: "eng-cart", key: "WEB-002")!.counts == ["executed": 12, "passed": 12, "failed": 0, "skipped": 0])
}

@Test func engineersAndWaiting() {
    let want: [[String: Any]] = Golden.a("engineers")
    let got = Golden.team.engineers
    #expect(got.count == want.count)
    for (g, w) in zip(got, want) {
        #expect(g.name == w["name"] as! String && g.lead == w["lead"] as! String && g.state == w["state"] as! String)
        #expect(g.busy == w["busy"] as! [String] && g.free == w["free"] as! Bool, "\(g.name)")
    }
    #expect(Golden.team.waitingTickets.map(\.key) == Golden.a("waiting_tickets") as [String])
}

@Test func sessionStates() {
    let want: [String: String] = Golden.a("status_states")
    let team = Golden.team
    let words: [String: String] = ["dead (crashed)": "crashed", "waiting for you": "waiting on you"]
    for (name, state) in want {
        let s = team.byName[name] ?? team.sessions.first { $0.sessionId == name }
        #expect(s?.status.word == (words[state] ?? state), "\(name)")
    }
    #expect(team.needsYou.map(\.name) == ["lead-web"])
    #expect(team.crashed.map(\.name) == ["qa"])
    #expect(team.byName["s-human01"]?.displayName == "you · s-human0")
}

@Test func brief() {
    let want: String = Golden.a("brief")
    #expect(Golden.team.brief == want.lines)
}

@Test func ownershipAndProtected() {
    let owns: [String: Bool] = Golden.a("owns")
    for (k, v) in owns {
        let (n, _, p) = k.partition(" ")
        #expect(Golden.snap.ownership.owns(n, p) == v, "\(k)")
    }
    let prot: [String: Bool] = Golden.a("is_protected")
    for (p, v) in prot { #expect(Golden.snap.config.isProtected(p) == v, "\(p)") }
}

@Test func messagesAndInbox() {
    let s = Golden.snap
    #expect(s.messages.count == 4)
    let q = s.messages.first { $0.from == "human" }!
    #expect(q.to == "eng-search" && q.queued && q.ticketAndText == ("WEB-003", "keep the debounce under 200 ms"))
    #expect(s.inbox["eng-search"]?.first?.text == "keep the debounce under 200 ms")
    #expect(Golden.team.proposals.map(\.key) == ["WEB-003"] || Golden.team.proposals.isEmpty)
    #expect(s.awayMinutes == Golden.a("away_minutes") as Int)
}

@Test func conversation() {
    let day = Golden.snap.conversationDays["eng-search"]!.first!
    let turns = SnapshotLoader(root: Golden.repo).conversation(name: "eng-search", day: day)
    #expect(turns.count == 2)
    #expect(turns[0].who == "human" && turns[0].prompt == "Start on WEB-003." && turns[0].answer == "Done: debounce is 150 ms.")
    #expect(turns[0].actions == ["changed: src/search/box.js", "commit: abc1234 Debounce"])
    #expect(turns[1].fromName == "human" && turns[1].who == "message from human")
    #expect(ConversationTurn.kind(of: turns[1].actions[0]) == "✗ refused")
}

@Test func report() {
    let day = Golden.snap.reportDays.first!
    let r = SnapshotLoader(root: Golden.repo).report(day: day)!
    #expect(r.generatedLine.hasPrefix("Generated "))
    #expect(r.ticketsByStatus.map(\.status) == ["in-review", "in-progress", "blocked", "todo", "backlog", "wontfix"])
    #expect(!r.changesToday.isEmpty)
}

@Test func halfWrittenStateKeepsRow() {
    #expect(Golden.snap.unreadableStates.contains("s-half"))
    #expect(Golden.snap.states["s-x.4242"] == nil)
}

@Test func timeRules() {
    let s = Golden.snap
    let lead = Golden.team.byName["lead-web"]!
    let since = ISOTime.parse(lead.state.since)!
    let later = Team(s, clock: Clock(now: since.addingTimeInterval(11 * 60), pidAlive: { $0 != Golden.dead }))
    #expect(later.byName["lead-web"]!.status == .needsYou)
    let search = later.byName["eng-search"]!
    #expect(search.status == .working)
    let stale = Team(s, clock: Clock(now: since.addingTimeInterval(25 * 60), pidAlive: { $0 != Golden.dead }))
    if case .stale = stale.byName["eng-search"]!.status {} else { Issue.record("expected stale") }
}

@Test func landAsk() {
    let t = Golden.team
    let lead = t.byName["lead-web"]!
    #expect(t.isLandAsk(lead))
    #expect(t.askedTicket(lead) == "WEB-002")
    var bare = lead
    bare.state.raw["asked_ticket"] = ""; bare.state.raw["asked_command"] = ""
    #expect(t.askedTicket(bare, paneText: "Bash(agentops/bin/land WEB-002)") == "WEB-002")
    #expect(t.askedTicket(bare) == "WEB-002")   // the lead's only in-review ticket
}

@Test func commandsAndMentions() {
    var o = HarnessCommand.StartOptions()
    o.name = "eng-pay"; o.lead = "lead-web"; o.ticket = "WEB-007"
    #expect(HarnessCommand.agentStart(o).args == ["start", "eng-pay", "--lead", "lead-web", "--ticket", "WEB-007"])
    #expect(HarnessCommand.msg("eng-cart", "hi", ticket: "WEB-002").args == ["eng-cart", "--ticket", "WEB-002", "--file", "-"])
    #expect(mentions(in: "@eng-cart please, and (@lead-web). email a@b.c") == ["eng-cart", "lead-web"])
    let env = LoginEnvironment.clean(["PATH": "/usr/bin", "AGENT_NAME": "x", "TMUX": "y", "HOME": "/h"])
    #expect(env["AGENT_NAME"] == nil && env["TMUX"] == nil && env["PATH"]!.hasPrefix("/usr/bin:/opt/homebrew/bin"))
}

@Test func registryKeepsMachinePathsLocal() {
    let shared = (try? String(contentsOf: Golden.repo.appendingPathComponent("agentops/sessions.tsv"), encoding: .utf8)) ?? ""
    #expect(!shared.isEmpty && !shared.contains("/REPO"))   // the committed half has no machine paths
    let rows = Registry.merge(
        Registry.parse("started_at\tname\tsession_id\tcwd\ttranscript_path\nT1\teng-a\ts-1\t.worktrees/eng-a\t\nT2\tlead\ts-2\t.\t\nT3\tqa\ts-3\t.worktrees/qa\t\n"),
        local: "session_id\tstarted_at\tcwd\ttranscript_path\ns-1\tT1\t/Users/me/r/.worktrees/eng-a\t/Users/me/t.jsonl\n",
        root: URL(fileURLWithPath: "/r"))
    #expect(rows[0]["cwd"] == "/Users/me/r/.worktrees/eng-a")
    #expect(rows[0]["transcript_path"] == "/Users/me/t.jsonl")
    #expect(rows[1]["cwd"] == "/r")
    #expect(rows[2]["cwd"] == "/r/.worktrees/qa")
    #expect(rows[2]["transcript_path"] == "")
}

@Test func repoSetup() {
    #expect(RepoSetup.of(Golden.repo) == .ready)
    #expect(RepoSetup.of(URL(fileURLWithPath: "/nonexistent")) == .notSetUp)
    // an old install needs `af migrate` until it writes format = 2; an edited bin/agent it kept then stays
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("af-old-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try? FileManager.default.createDirectory(at: dir.appendingPathComponent("agentops/bin"), withIntermediateDirectories: true)
    try? "#!/bin/sh\n".write(to: dir.appendingPathComponent("agentops/bin/agent"), atomically: true, encoding: .utf8)
    #expect(RepoSetup.of(dir) == .oldInstall)
    try? "ticket_prefix = ABC\nformat = 2 # set by af migrate\n".write(to: dir.appendingPathComponent("agentops/config"), atomically: true, encoding: .utf8)
    #expect(RepoSetup.of(dir) == .ready)
}

@Test func answerCommand() {
    #expect(HarnessCommand.answerShow("eng-1").args == ["eng-1", "--show", "--json"])
    #expect(HarnessCommand.answer("eng-1", approve: false, digest: "abc123").args == ["eng-1", "deny", "--expect-digest", "abc123", "--json"])
    let shown = ProcessResult(code: 0, out: #"{"agent": "eng-1", "pane": "%2", "question": "Do you want to proceed?", "title": "Bash command", "detail": ["touch x"], "summary": "touch x", "options": ["1. Yes", "2. No"], "ok": true}"# + "\n", err: "")
    let r = AnswerResult.from(shown)
    #expect(r?.ok == true && r?.summary == "touch x" && r?.oneLine == "Bash command · touch x")
    let refused = ProcessResult(code: 1, out: #"{"ok": false, "agent": "eng-1", "refused": "eng-1 is not showing an approval prompt right now; nothing was sent"}"#, err: "")
    #expect(AnswerResult.from(refused)?.refused?.contains("not showing") == true)
    #expect(AnswerResult.from(ProcessResult(code: 2, out: "", err: "usage")) == nil)
    #expect(r?.approvable == true)
    // Approve is not offered for a prompt that can't be read whole, or that shows no command
    let cut = ProcessResult(code: 0, out: #"{"ok": true, "detail": ["af verify"], "complete": false, "problem": "dashed", "digest": "d1"}"#, err: "")
    #expect(AnswerResult.from(cut)?.approvable == false)
    let bare = ProcessResult(code: 0, out: #"{"ok": true, "title": "Bash command", "detail": [], "complete": true, "digest": "d2"}"#, err: "")
    #expect(AnswerResult.from(bare)?.approvable == false)
}

@Test func tmuxSessionMatchesTheCLI() {
    let cfg = HarnessConfig.parse("tmux_session = my.app:1\n")
    #expect(cfg.tmuxSession(env: [:]) == "my-app-1")
    #expect(cfg.tmuxSession(env: ["AGENTOPS_TMUX_SESSION": "other"]) == "other")
    #expect(HarnessConfig.parse("").tmuxSession(env: [:]) == "agents")
    let env = LoginEnvironment.clean(["PATH": "/usr/bin", "AGENTOPS_MAIN": "/x", "AGENTOPS_TMUX_SESSION": "t", "AF_HUMAN_TOKEN": "s"])
    #expect(env["AGENTOPS_MAIN"] == nil && env["AGENTOPS_TMUX_SESSION"] == "t" && env["AF_HUMAN_TOKEN"] == nil)
}

/// The screens the Python tests read (tests/fixtures), so both sides see the same question.
@Test func trustQuestion() throws {
    let prompts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../tests/fixtures/claude-prompts")
    func screen(_ n: String) throws -> String { try String(contentsOf: prompts.appendingPathComponent(n), encoding: .utf8) }
    #expect(screenAsksTrust(try screen("trust-folder.txt")))
    #expect(screenAsksTrust(try screen("trust-worktree.txt")))
    #expect(!screenAsksTrust(try screen("prompt-bash.txt")))

    var pane = TmuxPane(paneId: "%1", windowId: "@1", windowName: "lead-new", name: "lead-new", ticket: "", status: "", dead: false)
    let starting = Team(Golden.snap, clock: Golden.clock, panes: ["lead-new": pane])
    #expect(starting.byName["lead-new"]?.status == .starting)
    #expect(!starting.isRunning("lead-new"))
    pane.asksTrust = true
    let asking = Team(Golden.snap, clock: Golden.clock, panes: ["lead-new": pane])
    #expect(asking.byName["lead-new"]?.status == .waitingOnYou)
    #expect(asking.byName["lead-new"]?.lastAction == Team.trustAsk)
    #expect(asking.needsYou.contains { $0.name == "lead-new" && $0.asksTrust })
    #expect(!asking.isRunning("lead-new") && asking.isRunning("lead-web"))
}

@Test func viewSessionIsNeverReadOnly() {
    let t = TmuxBridge(tmux: "/usr/bin/tmux", session: "agents-x", env: [:])
    let cmd = t.viewCommand(viewName: "afapp-1", windowId: "@3")
    #expect(!cmd.contains("read-only") && cmd.contains("new-session"))
}
