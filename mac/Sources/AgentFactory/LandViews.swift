import AgentFactoryCore
import SwiftUI

/// What each runtime's approval prompt looks like, and the keys that answer it. One table, so a new
/// TUI version is one edit (v1.1 one-click approvals check the visible prompt against it first).
enum ApprovalPrompts {
    struct Entry { let runtime: String; let looksLike: String; let accept: [String]; let decline: [String]; let acceptHint: String; let declineHint: String }
    static let table: [Entry] = [
        Entry(runtime: "claude", looksLike: "(?s)Do you want to proceed\\?.*1\\. Yes", accept: ["Enter"], decline: ["Escape"],
              acceptHint: "press Enter on “1. Yes”", declineHint: "press Esc"),
        Entry(runtime: "codex", looksLike: "(?s)(Allow|Approve|Run).*command\\?", accept: ["y"], decline: ["Escape"],
              acceptHint: "press y (Yes)", declineHint: "press Esc (No)"),
    ]
    static func entry(_ runtime: String) -> Entry { table.first { $0.runtime == runtime } ?? table[0] }
}

struct LandView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let key: String
    @Local private var checks: [Check] = []
    @Local private var diffFiles: [String] = []
    @Local private var dirtyFiles: [String] = []
    @Local private var showFiles = false
    @Local private var hint: String?

    struct Check: Identifiable { let id = UUID(); let ok: Bool?; let text: String }

    /// The lead asking to land this key, if any.
    var asker: TeamSession? {
        repo.team.leads.first { l in repo.team.isLandAsk(l) && repo.team.askedTicket(l, paneText: app.preview(l.name, in: repo)) == effectiveKey }
    }

    var effectiveKey: String {
        if !key.isEmpty { return key.uppercased() }
        for l in repo.team.leads where repo.team.isLandAsk(l) {
            if let k = repo.team.askedTicket(l, paneText: app.preview(l.name, in: repo)) { return k }
        }
        return ""
    }

    var body: some View {
        let k = effectiveKey
        let ticket = repo.snap.ticket(k)
        let lead = ticket == nil ? nil : asker
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                if let t = ticket {
                    header(t, lead: lead)
                    outcome(t)
                    checksCard
                    afterYesCard
                    if let hint { Text(hint).font(Theme.label).foregroundStyle(Theme.accentText) }
                    actions(t, lead: lead)
                } else if let l = repo.team.leads.first(where: { repo.team.isLandAsk($0) }) {
                    Text("\(l.name) asks to land a ticket").font(Theme.titleFont)
                    Button("Open terminal") { app.openTerminal(l.id) }.buttonStyle(.primary)
                } else {
                    EmptyCard(title: "No ticket to land", message: "Open Land from a waiting lead or an in-review ticket.")
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: k) { await runChecks(k) }
        .onChange(of: repo.lastLoaded) { Task { await runChecks(k) } }
    }

    func header(_ t: Ticket, lead: TeamSession?) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                if let lead { StatusDot(status: lead.status, size: 7) }
                Text(lead.map { "\($0.name) asks to land \(t.key)" } ?? "\(t.lead.isEmpty ? "The lead" : t.lead) hasn’t asked to land this yet")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
            Text("Land \(t.key) into \(repo.mainBranch)?").font(Theme.display)
            HStack(spacing: Space.s) {
                TicketKey(key: t.key)
                Text(t.title).font(Theme.bodyFont).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    var checksCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Space.s) {
                Text("Pre-checks").font(Theme.headline)
                if checks.isEmpty { Text("Checking…").font(Theme.caption).foregroundStyle(Theme.textTertiary) }
                ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Image(systemName: c.ok == nil ? "circle" : (c.ok! ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"))
                            .font(.system(size: 11))
                            .foregroundStyle(c.ok == false ? Color.dyn(0xE2B54C, 0xB7861C) : (c.ok == true ? Color.dyn(0x4CB782, 0x3A9E6C) : Theme.textTertiary))
                        Text(c.text).font(Theme.bodyFont)
                    }
                }
                if !dirtyFiles.isEmpty {
                    Button(showFiles ? "Hide files" : "Show files") { showFiles.toggle() }.buttonStyle(.ghost)
                    if showFiles { Text(dirtyFiles.joined(separator: "\n")).font(Theme.mono).textSelection(.enabled) }
                }
            }
        }
    }

    var afterYesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("What happens after yes").font(Theme.headline)
                Text("land reruns the handoff’s tests at that commit, compares the counts with the handoff, repeats the ownership and protected-path checks, and refuses on any failure. Your yes is safe even if a pre-check above has gone stale.")
                    .font(Theme.bodyFont).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func actions(_ t: Ticket, lead: TeamSession?) -> some View {
        HStack(spacing: Space.s) {
            if let lead {
                Button("Yes, land it") { answer(lead, accept: true) }.buttonStyle(.primary)
                Button("Not yet") { answer(lead, accept: false) }.buttonStyle(.ghost)
            } else if t.status == "in-review", !t.lead.isEmpty {
                Button("Message \(t.lead)") { app.composeTo = ComposeTarget(to: t.lead, ticket: t.key, text: "Please review and land \(t.key).") }.buttonStyle(.ghost)
            }
            Button("Open ticket") { app.openTicket(t.key) }.buttonStyle(.ghost)
        }
    }

    @ViewBuilder func outcome(_ t: Ticket) -> some View {
        if t.status == "done", !t.fixedIn.isEmpty {
            Card { Text("✓ Closed: merged into \(repo.mainBranch) at \(t.fixedIn.prefix(7)).").font(Theme.h2) }
        } else if repo.snap.landLockHeld {
            Card { Text("Queued: another lead is landing right now (land.lock is held).").font(Theme.body) }
        } else if app.notifier.mergedNotClosed(repo, t.key) {
            Card { Text("! \(t.key) is merged into \(repo.snap.config.remote)/\(repo.mainBranch) but not closed. Open the lead’s terminal: land stopped with its own message.").font(Theme.body) }
        } else if t.status == "in-review", !t.lead.isEmpty, let l = repo.team.byName[t.lead], !l.status.isWaiting, let reason = refusal(l) {
            Card { VStack(alignment: .leading) { Text("Refused").font(Theme.h2); Text(reason).font(Theme.body) } }
        }
    }

    /// land's refusal: the lead's latest conversation entry carrying "✗ failed: land".
    func refusal(_ lead: TeamSession) -> String? {
        guard let day = repo.snap.conversationDays[lead.name]?.first,
              let turn = repo.conversation(lead.name, day: day).last,
              turn.actions.contains(where: { $0.contains("✗ failed: land") || $0.hasPrefix("✗ failed") && $0.contains("land") }) else { return nil }
        return turn.answer
    }

    func answer(_ lead: TeamSession, accept: Bool) {
        let e = ApprovalPrompts.entry(lead.runtime)
        if app.prefs.oneClickApprovals, let pane = repo.pane(for: lead.name), let tm = repo.tmux {
            let before = tm.capture(pane.paneId, lines: 40, escapes: false)
            if before.range(of: e.looksLike, options: .regularExpression) != nil,
               before.contains(effectiveKey) {
                let asked = lead.state.askedTool
                let again = tm.capture(pane.paneId, lines: 40, escapes: false)
                if again == before, repo.team.byName[lead.name]?.state.askedTool == asked,
                   repo.team.byName[lead.name]?.status.isWaiting == true {
                    tm.sendKeys(pane.paneId, accept ? e.accept : e.decline)
                    hint = accept ? "Sent yes to \(lead.name)." : "Sent no to \(lead.name)."
                    if !accept { app.composeTo = ComposeTarget(to: lead.name, ticket: effectiveKey, text: "Not yet: ") }
                    return
                }
            }
        }
        app.typeRequest = lead.id
        app.openTerminal(lead.id)
        hint = accept ? "In \(lead.name)’s terminal (Type mode): \(e.acceptHint)." : "In \(lead.name)’s terminal (Type mode): \(e.declineHint)."
        if !accept { app.composeTo = ComposeTarget(to: lead.name, ticket: effectiveKey, text: "Not yet: ") }
    }

    func runChecks(_ key: String) async {
        guard let t = repo.snap.ticket(key) else { checks = []; return }
        var out: [Check] = []
        let h = repo.snap.handoff(engineer: t.assignee, key: t.key)
        if let h {
            let p = repo.handoffProblems(h)
            out.append(Check(ok: p.isEmpty, text: p.isEmpty ? "Handoff is valid" : "Handoff: \(p.joined(separator: "; "))"))
            let c = h.counts
            out.append(Check(ok: !h.commit.isEmpty, text: "Commit \(h.commit.prefix(10)) · claimed \(c["executed"] ?? 0) run, \(c["passed"] ?? 0) passed, \(c["failed"] ?? 0) failed, \(c["skipped"] ?? 0) skipped"))
        } else {
            out.append(Check(ok: false, text: "No handoff at handoffs/\(t.assignee.isEmpty ? "?" : t.assignee)/\(t.key).md"))
        }
        out.append(Check(ok: t.status == "in-review", text: "Ticket is \(t.status)"))
        if let l = asker { out.append(Check(ok: l.name == t.lead, text: l.name == t.lead ? "\(l.name) is the ticket’s lead" : "not your ticket: \(l.name) asks, the lead is \(t.lead)")) }
        if let h, !h.commit.isEmpty {
            let r = await repo.git(["diff", "--name-only", "--no-renames", "\(repo.mainBranch)...\(h.commit)"])
            diffFiles = r.out.split(separator: "\n").map(String.init)
            let notOwned = diffFiles.filter { !repo.snap.ownership.owns(t.assignee, $0) }
            let prot = diffFiles.filter { repo.snap.config.isProtected($0) }
            out.append(Check(ok: r.ok && notOwned.isEmpty, text: r.ok ? (notOwned.isEmpty ? (diffFiles.count == 1 ? "The changed file is owned by \(t.assignee)" : "All \(diffFiles.count) changed files are owned by \(t.assignee)") : "Not owned by \(t.assignee): \(notOwned.joined(separator: ", "))") : "Couldn’t diff: \(r.err.trimmingCharacters(in: .whitespacesAndNewlines))"))
            out.append(Check(ok: prot.isEmpty, text: prot.isEmpty ? "No protected paths changed" : "Protected: \(prot.joined(separator: ", "))"))
        }
        let branch = await repo.git(["rev-parse", "--abbrev-ref", "HEAD"])
        let status = await repo.git(["status", "--porcelain"])
        dirtyFiles = status.out.split(separator: "\n").map(String.init)
        let onMain = branch.out.trimmingCharacters(in: .whitespacesAndNewlines) == repo.mainBranch
        out.append(Check(ok: onMain && dirtyFiles.isEmpty, text: !onMain ? "Main checkout is on \(branch.out.trimmingCharacters(in: .whitespacesAndNewlines)), not \(repo.mainBranch) (land refuses)" : (dirtyFiles.isEmpty ? "Main checkout is on \(repo.mainBranch) and clean" : "Main checkout has \(plural(dirtyFiles.count, "uncommitted change"))")))
        out.append(Check(ok: !repo.snap.landLockHeld, text: repo.snap.landLockHeld ? "Another land is running (land.lock held)" : "land.lock is free"))
        checks = out
    }
}

struct AssignView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    var body: some View {
        let team = repo.team
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenHeader(title: "Assign", subtitle: "Read-only: the scrum master proposes, a lead approves, then it assigns.") {
                    if team.byName["scrum-master"] == nil {
                        RunButton(title: "Start scrum master", prominent: true) {
                            var o = HarnessCommand.StartOptions(); o.name = "scrum-master"
                            await repo.run(.agentStart(o))
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("How it works").font(Theme.h2)
                        ForEach(Array(["The scrum master finds open tickets with no assignee.",
                                       "It matches each to a free engineer on the ticket’s lead’s team.",
                                       "It proposes the match to that lead and waits for an OK.",
                                       "On OK it runs ticket assign and tells the engineer."].enumerated()), id: \.offset) { i, s in
                            Text("\(i + 1). \(s)").font(Theme.body)
                        }
                    }
                }
                SectionHeader(title: "Waiting tickets", count: team.waitingTickets.count)
                Card(padding: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        if team.waitingTickets.isEmpty { Text("Nothing waiting.").foregroundStyle(.secondary) }
                        ForEach(team.waitingTickets) { t in
                            HStack {
                                Button(t.key) { app.openTicket(t.key) }.buttonStyle(.borderless).frame(width: 80, alignment: .leading)
                                Text(t.priority).frame(width: 70, alignment: .leading).foregroundStyle(.secondary)
                                Text(t.title).lineLimit(1)
                                Spacer()
                                Text(t.lead.isEmpty ? "no lead" : t.lead).foregroundStyle(t.lead.isEmpty ? .orange : .secondary)
                                if let p = team.proposals.first(where: { $0.key == t.key }) {
                                    Text("proposed → \(p.engineer)\(p.reply.map { " · \($0.prefix(30))" } ?? " · waiting on \(p.lead)")")
                                        .font(Theme.small).foregroundStyle(.secondary)
                                }
                            }.font(Theme.body)
                        }
                    }
                }
                SectionHeader(title: "Engineers", count: team.engineers.count)
                Card(padding: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !team.engineers.contains(where: \.free) {
                            HStack { Text("Every engineer is busy.").foregroundStyle(.secondary)
                                Button("Start engineer") { app.startPreset = StartPreset(role: "engineer", lead: team.allLeadNames.first ?? ""); app.open(.start) } }
                        }
                        ForEach(team.engineers.filter { $0.state != "ended" }, id: \.name) { e in
                            HStack {
                                Text(e.name).frame(width: 140, alignment: .leading)
                                Text(e.lead.isEmpty ? "—" : e.lead).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                                Text(e.free ? "✓ free" : (e.busy.isEmpty ? e.state : e.busy.joined(separator: ", ")))
                                Spacer()
                            }.font(Theme.body).contentShape(Rectangle()).onTapGesture { app.openTerminal(e.name) }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("What the lead can answer").font(Theme.h2)
                        Text("OK: the scrum master assigns and tells the engineer. No: it proposes someone else or waits. No answer: it asks again later; nothing is assigned without the lead.")
                            .font(Theme.body).foregroundStyle(.secondary)
                    }
                }
            }.padding(18)
        }
    }
}

struct StandupView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    @Local private var day = ""

    var today: String { String(ISOTime.now().prefix(10)) }

    var body: some View {
        let report = day.isEmpty ? nil : repo.report(day)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: "Stand-up", subtitle: standupFacts(report?.generatedLine ?? "")) {
                    HStack {
                        Picker("", selection: $day) { ForEach(repo.snap.reportDays, id: \.self) { Text($0).tag($0) } }.labelsHidden().frame(width: 140)
                        if day == today || repo.snap.reportDays.isEmpty {
                            RunButton(title: "Regenerate") { await repo.run(.report()); day = today }
                        }
                        Button("Export .md") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.disabled(report == nil)
                        Button("Edit notes") { NSWorkspace.shared.open(file) }.disabled(report == nil)
                    }
                }
                if let r = report {
                    let byStatus = Dictionary(r.ticketsByStatus.map { ($0.status, $0.lines) }, uniquingKeysWith: { a, _ in a })
                    let landed = r.changesToday.filter { $0.contains("→ done") }.count
                    let tests = r.testCounts
                    HStack(spacing: 10) {
                        tile("landed", "\(landed)")
                        tile("in review", "\(byStatus["in-review"]?.count ?? 0)")
                        tile("blocked", "\(byStatus["blocked"]?.count ?? 0)")
                        tile("tests run", "\(tests.values.reduce(0, +))")
                    }
                    ForEach(teamGroups(r), id: \.0) { lead, lines in
                        Card {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(lead).font(Theme.h2)
                                ForEach(lines, id: \.self) { Text($0).font(Theme.body) }
                            }
                        }
                    }
                    if !r.leadNotes.isEmpty { Card { VStack(alignment: .leading) { Text("Notes (lead)").font(Theme.h2); Text(.init(r.leadNotes)).font(Theme.body) } } }
                    Text("Written to \(file.path.replacingOccurrences(of: repo.root.path + "/", with: ""))").font(Theme.small).foregroundStyle(.tertiary)
                } else {
                    EmptyCard(title: "No stand-up yet", action: ("Generate today’s", { Task { await repo.run(.report()); day = today } }))
                }
                SectionHeader(title: "Needs attention · live")
                Card {
                    let b = repo.team.brief
                    if b.isEmpty { Text("✓ Nothing needs attention.") }
                    ForEach(b, id: \.self) { Text($0).font(Theme.body) }
                }
            }.padding(18)
        }
        .onAppear { if day.isEmpty { day = repo.snap.reportDays.first ?? "" } }
    }

    var file: URL { repo.root.appendingPathComponent("agentops/reports/\(day).md") }

    func tile(_ label: String, _ value: String) -> some View {
        Card { VStack(alignment: .leading) { Text(value).font(Theme.font(24, .semibold)); Text(label).font(Theme.small).foregroundStyle(.secondary) } }
    }

    /// The report's per-ticket lines grouped by the ticket's lead.
    func teamGroups(_ r: StandupReport) -> [(String, [String])] {
        var groups: [String: [String]] = [:]
        for (status, lines) in r.ticketsByStatus {
            for l in lines {
                let key = l.components(separatedBy: " · ").first ?? ""
                let lead = repo.snap.ticket(key)?.lead ?? ""
                groups[lead.isEmpty ? "no lead" : lead, default: []].append("\(status) · \(l)")
            }
        }
        return groups.sorted { $0.key < $1.key }
    }
}

/// "Generated 2026-12-19T20:47:27+05:30 by …" → "Generated 20:47".
func standupFacts(_ line: String) -> String {
    guard let r = line.range(of: #"T(\d\d:\d\d)"#, options: .regularExpression) else { return line }
    return "Generated " + line[r].dropFirst()
}
