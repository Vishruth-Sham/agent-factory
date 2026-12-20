import AgentFactoryCore
import SwiftUI
import UniformTypeIdentifiers

struct BoardView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    @Local private var leadFilter = "all"
    @Local private var typeFilter = "all"
    @Local private var epicFilter = "all"
    @Local private var dragging: Ticket?
    @Local private var blockAsk: Ticket?
    @Local private var wontfixAsk: Ticket?
    @Local private var showWontfix = false

    static let columns = ["backlog", "todo", "in-progress", "blocked", "in-review", "done"]

    var tickets: [Ticket] {
        repo.snap.tickets.filter { t in
            t.type != "epic"
                && (leadFilter == "all" || (leadFilter == "none" ? t.lead.isEmpty : t.lead == leadFilter))
                && (typeFilter == "all" || t.type == typeFilter)
                && (epicFilter == "all" || t.epic == epicFilter)
        }
    }

    var body: some View {
        let epics = repo.snap.tickets.filter { $0.type == "epic" }
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: "Board", subtitle: "\(tickets.filter { !["done", "wontfix"].contains($0.status) }.count) open") {
                HStack {
                    if !repo.team.waitingTickets.isEmpty {
                        Button { app.open(.assign) } label: {
                            Text("\(repo.team.waitingTickets.count) to assign").monospacedDigit().fixedSize()
                        }.buttonStyle(.ghost).help("Waiting tickets and free engineers")
                    }
                    Spacer(minLength: 0)
                    Picker("Lead", selection: $leadFilter) {
                        Text("All leads").tag("all")
                        ForEach(repo.team.allLeadNames, id: \.self) { Text($0).tag($0) }
                        Text("No lead").tag("none")
                    }.frame(width: 130)
                    Picker("Type", selection: $typeFilter) {
                        Text("All types").tag("all")
                        ForEach(["task", "bug", "chore", "spike"], id: \.self) { Text($0).tag($0) }
                    }.frame(width: 110)
                    Picker("Epic", selection: $epicFilter) {
                        Text("All epics").tag("all")
                        ForEach(epics) { Text("\($0.key) \($0.title)").tag($0.key) }
                    }.frame(width: 150)
                }.labelsHidden()
            }
            if repo.snap.tickets.isEmpty {
                EmptyCard(title: "The board is empty.", message: "Tickets will be \(repo.snap.config.ticketPrefix)-001, -002 …",
                          action: ("New ticket", { app.newTicketSheet = true }))
            } else {
                // Columns share the width so In review and Done fit a 1440-point window; below 190
                // points each they scroll.
                GeometryReader { geo in
                    let w = max(190, (geo.size.width - Space.m * CGFloat(Self.columns.count - 1)) / CGFloat(Self.columns.count))
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: Space.m) {
                            ForEach(Self.columns, id: \.self) { col in column(col, width: w) }
                        }
                        .frame(minHeight: geo.size.height, alignment: .top)
                    }
                }
            }
        }
        .padding(Space.l)
        .sheet(item: $blockAsk) { t in BlockSheet(repo: repo, ticket: t) }
        .alert("Won’t fix", isPresented: $showWontfix, presenting: wontfixAsk) { t in
            WontfixField(repo: repo, ticket: t)
        } message: { t in Text("Why won’t \(t.key) be fixed?") }
    }

    func column(_ col: String, width: CGFloat = 256) -> some View {
        let all = tickets.filter { $0.status == col }.sorted { $0.updated > $1.updated }
        let shown = col == "done" ? Array(all.prefix(5)) : all
        let allowed = dragging.map { Ticket.canMove(from: $0.status, to: col) || $0.status == col } ?? true
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(Ticket.statusColor(col)).frame(width: 7, height: 7)
                Text(Ticket.statusTitle(col)).font(Theme.label)
                Text("\(all.count)").font(Theme.caption).foregroundStyle(Theme.textTertiary).monospacedDigit()
            }.padding(.horizontal, 4).padding(.bottom, 2)
            ForEach(shown) { t in
                BoardCard(repo: repo, ticket: t, onWontfix: { wontfixAsk = t; showWontfix = true })
                    .onDrag { dragging = t; return NSItemProvider(object: t.key as NSString) }
            }
            if col == "done" {
                if all.count > shown.count { Text("+ \(all.count - shown.count) more done").font(Theme.small).foregroundStyle(.secondary) }
                let wont = tickets.filter { $0.status == "wontfix" }.count
                if wont > 0 { Text("\(wont) won’t fix").font(Theme.small).foregroundStyle(.tertiary) }
            }
            Spacer(minLength: 40)
        }
        .padding(Space.s)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.surface1.opacity(0.5), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .opacity(allowed ? 1 : 0.4)
        .onDrop(of: [.text], isTargeted: nil) { providers in
            defer { dragging = nil }
            guard let t = dragging, t.status != col, Ticket.canMove(from: t.status, to: col) else { return false }
            drop(t, to: col)
            return true
        }
    }

    func drop(_ t: Ticket, to col: String) {
        switch col {
        case "done": app.openLand(t.key)        // done is never a plain move: it is the human's approval
        case "blocked": blockAsk = t
        default: Task { await repo.run(.ticketMove(t.key, col)) }
        }
    }
}

struct WontfixField: View {
    let repo: RepoModel
    let ticket: Ticket
    @Local private var reason = ""
    var body: some View {
        TextField("Reason", text: $reason)
        Button("Won’t fix") { Task { await repo.run(.ticketMove(ticket.key, "wontfix", reason: reason)) } }
        Button("Cancel", role: .cancel) {}
    }
}

struct BlockSheet: View {
    let repo: RepoModel
    let ticket: Ticket
    @Environment(\.dismiss) var dismiss
    @Local private var other = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move \(ticket.key) to blocked").font(Theme.h2)
            TextField("Blocked by (optional), e.g. \(repo.snap.config.ticketPrefix)-012", text: $other).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                RunButton(title: "Move", prominent: true) {
                    let o = other.trimmingCharacters(in: .whitespaces).uppercased()
                    if !o.isEmpty { let r = await repo.run(.ticketLink(ticket.key, "blocked-by", o)); if !r.ok { return } }
                    await repo.run(.ticketMove(ticket.key, "blocked"))
                    dismiss()
                }
            }
        }.padding(20).frame(width: 400)
    }
}

struct BoardCard: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let ticket: Ticket
    var onWontfix: () -> Void
    @Local private var hover = false

    var body: some View {
        let t = ticket
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                TicketKey(key: t.key).fixedSize()
                Text(t.type.capitalized).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                if t.priority == "blocker" || t.priority == "high" {
                    Text(t.priority.capitalized).font(Theme.caption.weight(.medium)).foregroundStyle(t.priority == "blocker" ? Theme.danger : Theme.textPrimary)
                }
                if t.type == "bug" && t.status == "backlog" { Text("Untriaged").font(Theme.caption).foregroundStyle(Color.dyn(0xE2B54C, 0xB7861C)) }
                Spacer(minLength: 0)
            }.lineLimit(1)
            Text(t.title).font(Theme.bodyFont.weight(.medium)).lineLimit(3)
            let who = [t.assignee.isEmpty ? nil : t.assignee, t.lead.isEmpty ? nil : t.lead, t.epic.isEmpty ? nil : t.epic].compactMap { $0 }
            if !who.isEmpty { Text(who.joined(separator: " · ")).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1) }
            if let foot = footnote {
                Text(foot.prefix(1).uppercased() + foot.dropFirst()).font(Theme.caption)
                    .foregroundStyle(foot.contains("waits on you") ? Theme.accentText : Theme.textTertiary)
            }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(radius: Radius.card, raised: true)
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(hover ? Theme.borderStrong : .clear))
        .onHover { hover = $0 }
        .contentShape(Rectangle())
        .onTapGesture { app.openTicket(t.key) }
        .contextMenu {
            Button("Open") { app.openTicket(t.key) }
            if t.status == "in-review" { Button("Review & land…") { app.openLand(t.key) } }
            if Ticket.canMove(from: t.status, to: "wontfix") { Button("Won’t fix…", action: onWontfix) }
        }
    }

    var footnote: String? {
        let t = ticket, team = repo.team
        switch t.status {
        case "blocked":
            let by = team.blockedBy(t)
            return by.isEmpty ? "blocked" : by.map { k in "blocked by \(k)" + (repo.snap.ticket(k).map { $0.lead.isEmpty ? "" : " (\($0.lead))" } ?? "") }.joined(separator: ", ")
        case "in-review":
            if let lead = team.byName[t.lead], team.isLandAsk(lead), team.askedTicket(lead) == t.key { return "land waits on you" }
            return t.lead.isEmpty ? "in review" : "\(t.lead) reviewing"
        case "todo", "backlog":
            if t.assignee.isEmpty {
                if let p = team.proposals.first(where: { $0.key == t.key }) { return "proposed for \(p.engineer)" }
                if !team.engineers.contains(where: { $0.free && $0.lead == t.lead }) { return "no free engineer" }
            }
            return nil
        case "done": return t.fixedIn.isEmpty ? nil : String(t.fixedIn.prefix(7))
        default: return nil
        }
    }
}

struct TicketDetail: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let key: String
    @Local private var comment = ""
    @FocusState private var commentFocused: Bool
    @Local private var tagStatus: [String: String] = [:]
    @Local private var newAgent: NewAgentRequest?

    var body: some View {
        if let t = repo.snap.ticket(key) {
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(t.key).font(Theme.h2).foregroundStyle(.secondary)
                            TicketStatusChip(status: t.status)
                            Spacer()
                            if t.status == "in-review" { Button("Land") { app.openLand(t.key) }.buttonStyle(.primary) }
                        }
                        Text(t.title).font(Theme.title)
                        if !t.description.isEmpty {
                            Text(.init(t.description)).font(Theme.body).textSelection(.enabled)
                        }
                        if !t["verify"].isEmpty {
                            HStack { Text("Verify").font(Theme.small.weight(.semibold)); Text(t["verify"]).font(Theme.mono) }
                        }
                        HandoffPanel(repo: repo, ticket: t)
                        SectionHeader(title: "Comments", count: t.comments.count)
                        ForEach(t.comments, id: \.self) { c in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack { Text(c.who).font(Theme.small.weight(.semibold)); Text(localTime(c.at)).font(Theme.small).foregroundStyle(.tertiary) }
                                Text(c.text).font(Theme.body).textSelection(.enabled)
                            }
                        }
                        MentionField(repo: repo, text: $comment, placeholder: "Comment… type @ to tag an agent")
                            .focused($commentFocused)
                        ForEach(newNames, id: \.self) { n in
                            HStack(spacing: 6) {
                                Image(systemName: "person.badge.plus").foregroundStyle(Theme.accent)
                                Text("No agent is called @\(n) yet.").font(Theme.small).foregroundStyle(.secondary)
                                Button("Tag a new agent and assign \(t.key) to it") { newAgent = NewAgentRequest(name: n, ticket: t.key, comment: comment) }
                                    .buttonStyle(.link).font(Theme.small.weight(.medium))
                            }
                        }
                        HStack {
                            ForEach(tagStatus.sorted(by: { $0.key < $1.key }), id: \.key) { n, s in Text("@\(n): \(s)").font(Theme.small).foregroundStyle(.secondary) }
                            Spacer()
                            RunButton(title: "Comment", prominent: true) { await send(t) }.disabled(comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        SectionHeader(title: "History")
                        ForEach(t.history.reversed(), id: \.self) { h in
                            HStack(alignment: .firstTextBaseline) {
                                Text(localTime(h.at, date: true)).font(Theme.small).foregroundStyle(.tertiary).frame(width: 90, alignment: .leading)
                                Text(h.who).font(Theme.small.weight(.medium)).frame(width: 90, alignment: .leading)
                                Text(h.text).font(Theme.small)
                            }
                        }
                    }.padding(18)
                }
                Divider()
                ScrollView { TicketFields(repo: repo, ticket: t, editable: true).padding(14) }.frame(width: 270)
            }
            .onReceive(NotificationCenter.default.publisher(for: .focusComment)) { _ in commentFocused = true }
            .sheet(item: $newAgent) { req in
                NewAgentSheet(repo: repo, req: req) { posted in if posted { comment = "" } }
            }
        } else {
            EmptyCard(title: "No ticket \(key)")
        }
    }

    /// Tagged names with no registry row and no pane: each can become a new agent on this ticket.
    var newNames: [String] {
        mentions(in: comment).filter { repo.team.byName[$0] == nil && repo.pane(for: $0) == nil && $0 != "you" }
    }

    func send(_ t: Ticket) async {
        let text = comment
        let r = await repo.run(.ticketComment(t.key, text))
        guard r.ok else { return }
        comment = ""
        tagStatus = await Tagger(repo: repo).tag(text: text, ticket: t.key)
    }
}

/// @tag: each tagged agent gets the text as a message from you; an engineer's lead gets a cc unless tagged too.
struct Tagger {
    let repo: RepoModel

    @MainActor
    func tag(text: String, ticket: String) async -> [String: String] {
        let names = mentions(in: text).filter { repo.team.byName[$0] != nil || repo.pane(for: $0) != nil }
        guard !names.isEmpty, repo.snap.hasMsg else { return [:] }
        var out: [String: String] = [:]
        for n in names {
            let r = await repo.run(.msg(n, text, ticket: ticket))
            out[n] = switch Delivery.from(r) {
            case .delivered: repo.team.byName[n]?.status == .working ? "✓ delivered, waits for the current step" : "✓ delivered"
            case .queued: "◔ queued"
            case .failed(let e): "✕ \(e)"
            }
            if let s = repo.team.byName[n], s.role == "engineer", !s.lead.isEmpty, !names.contains(s.lead) {
                await repo.run(.msg(s.lead, "cc: you asked \(n) on \(ticket.isEmpty ? "a note" : ticket):\n\(text)", ticket: ticket))
            }
        }
        return out
    }
}

struct HandoffPanel: View {
    let repo: RepoModel
    let ticket: Ticket
    var body: some View {
        if !ticket.assignee.isEmpty, let h = repo.snap.handoff(engineer: ticket.assignee, key: ticket.key) {
            let problems = repo.handoffProblems(h)
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Handoff").font(Theme.h2)
                        Spacer()
                        Text(problems.isEmpty ? "✓ handoff valid" : "✕ \(problems.count) problem\(problems.count == 1 ? "" : "s")")
                            .font(Theme.small.weight(.medium)).foregroundStyle(problems.isEmpty ? Color.secondary : Color.orange)
                    }
                    ForEach(problems, id: \.self) { Text("· \($0)").font(Theme.small).foregroundStyle(.orange) }
                    Text(h.text).font(Theme.mono).textSelection(.enabled)
                }
            }
        }
    }
}

/// The side panel: fields with the edits bin/ticket supports (assign, move, link).
struct TicketFields: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let ticket: Ticket
    var editable = false
    @Local private var linkKind = "blocked-by"
    @Local private var linkOther = ""
    @Local private var assignTo = ""

    var body: some View {
        let t = ticket
        VStack(alignment: .leading, spacing: 10) {
            field("status") {
                if editable {
                    Menu(t.status) {
                        ForEach(Ticket.statuses, id: \.self) { s in
                            Button(s) { move(t, s) }.disabled(!Ticket.canMove(from: t.status, to: s))
                        }
                    }.fixedSize()
                } else { Text(t.status) }
            }
            field("type") { Text(t.type) }
            field("priority") { Text(t.priority) }
            field("assignee") {
                if editable {
                    Menu(t.assignee.isEmpty ? "nobody" : t.assignee) {
                        ForEach(repo.team.sessions.filter { !$0.isLead && !$0.isHuman && $0.status != .ended }) { s in
                            Button(s.name) { assign(t, s.name) }
                        }
                    }.fixedSize()
                } else { Text(t.assignee.isEmpty ? "nobody" : t.assignee) }
            }
            field("lead") { Text(t.lead.isEmpty ? "no lead" : t.lead).foregroundStyle(t.lead.isEmpty ? .orange : .primary) }
            field("epic") { Text(t.epic.isEmpty ? "—" : t.epic) }
            field("component") { Text(t["component"].isEmpty ? "—" : t["component"]) }
            if !t.assignee.isEmpty { field("branch") { Text("wt/\(t.assignee)").font(Theme.mono) } }
            field("links") {
                VStack(alignment: .leading) {
                    ForEach(repo.snap.links(t), id: \.self) { l in
                        Button("\(l.kind) \(l.other)") { app.openTicket(l.other) }.buttonStyle(.borderless)
                    }
                    if repo.snap.links(t).isEmpty { Text("—") }
                }
            }
            field("created") { Text("\(localTime(t.created, date: true)) by \(t.reporter)") }
            if !t.fixedIn.isEmpty { field("fixed in") { Text(String(t.fixedIn.prefix(10))).font(Theme.mono) } }
            if editable {
                Divider()
                Text("Add link").font(Theme.small.weight(.semibold))
                HStack {
                    Picker("", selection: $linkKind) {
                        ForEach(["blocks", "blocked-by", "relates", "caused-by", "parent"], id: \.self) { Text($0) }
                    }.labelsHidden().frame(width: 110)
                    TextField("KEY", text: $linkOther).textFieldStyle(.roundedBorder)
                    RunButton(title: "Link") {
                        let r = await repo.run(.ticketLink(t.key, linkKind, linkOther.uppercased()))
                        if r.ok { linkOther = "" }
                    }.disabled(linkOther.isEmpty)
                }
                Text("Title, type, priority, epic, component and description are read-only: af ticket has no command to change them.")
                    .font(Theme.small).foregroundStyle(.tertiary)
            }
        }
        .font(Theme.body)
    }

    func field<V: View>(_ name: String, @ViewBuilder _ v: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).font(Theme.small).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            v()
        }
    }

    func move(_ t: Ticket, _ s: String) {
        if s == "done" { app.openLand(t.key); return }
        Task { await repo.run(.ticketMove(t.key, s)) }
    }

    /// `ticket assign` tells nobody, so the app follows it with a message to the assignee.
    func assign(_ t: Ticket, _ name: String) {
        Task {
            let lead = repo.team.byName[name]?.lead ?? ""
            let r = await repo.run(.ticketAssign(t.key, name, lead: t.lead.isEmpty ? lead : nil))
            if r.ok, repo.snap.hasMsg { await repo.run(.msg(name, "ASSIGNED \(t.key): \(t.title)", ticket: t.key)) }
        }
    }
}

struct NewTicketSheet: View {
    let repo: RepoModel
    @Environment(\.dismiss) var dismiss
    @Local private var t = HarnessCommand.NewTicket()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New ticket").font(Theme.title)
            Form {
                Picker("Type", selection: $t.type) { ForEach(["task", "bug", "chore", "spike", "epic"], id: \.self) { Text($0) } }
                TextField("Title", text: $t.title)
                Picker("Priority", selection: $t.priority) { ForEach(["blocker", "high", "medium", "low"], id: \.self) { Text($0) } }
                Picker("Lead", selection: $t.lead) {
                    Text("none").tag("")
                    ForEach(repo.team.allLeadNames, id: \.self) { Text($0).tag($0) }
                }
                Picker("Epic", selection: $t.epic) {
                    Text("none").tag("")
                    ForEach(repo.snap.tickets.filter { $0.type == "epic" }) { Text("\($0.key) \($0.title)").tag($0.key) }
                }
                TextField("Component", text: $t.component)
                TextField("Assignee", text: $t.assignee)
                TextField("Links (e.g. blocked-by \(repo.snap.config.ticketPrefix)-003)", text: $t.links)
            }
            Text("Description").font(Theme.small.weight(.semibold))
            TextEditor(text: $t.body).font(Theme.body).frame(minHeight: 140).overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.border))
            if t.type == "bug" && t.assignee.isEmpty { Text("A bug with no assignee starts in backlog (untriaged).").font(Theme.small).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                RunButton(title: "Create", prominent: true) {
                    let r = await repo.run(.ticketNew(t))
                    if r.ok { dismiss() }
                }.disabled(t.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 540)
    }
}

struct NewAgentRequest: Identifiable {
    let name: String, ticket: String, comment: String
    var id: String { name + "|" + ticket }
}

/// "Tag a new agent and assign KEY to it": comment, agent start, ticket assign, tell the lead, then
/// watch the new pane for a minute. The comment goes on the ticket and the agent is told to read it,
/// so it never travels on a command line.
struct NewAgentSheet: View {
    @Environment(\.dismiss) var dismiss
    let repo: RepoModel
    let req: NewAgentRequest
    var onDone: (Bool) -> Void
    @Local private var explicitRole = ""
    @Local private var lead = ""
    @Local private var model = ""
    @Local private var effort = ""
    @Local private var runtime = ""
    @Local private var comment = ""
    @Local private var steps: [(String, Bool?)] = []   // label, ok (nil = running)
    @Local private var failure: String?
    @Local private var busy = false
    @Local private var done = false

    var ticket: Ticket? { repo.snap.ticket(req.ticket) }
    var inferred: String { repo.snap.roles.inferRole(req.name) }
    var role: String { inferred.isEmpty ? explicitRole : inferred }
    var defaults: RoleDefaults? { repo.snap.roles.byRole[role] }
    var needsLead: Bool { role != "lead" }
    var reassigning: String? { ticket.flatMap { $0.assignee.isEmpty || $0.assignee == req.name ? nil : $0.assignee } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New agent \(req.name) on \(req.ticket)").font(Theme.title)
            if let t = ticket { Text(t.title).font(Theme.body).foregroundStyle(.secondary) }
            Form {
                if inferred.isEmpty {
                    Picker("Role", selection: $explicitRole) {
                        Text("Pick a role").tag("")
                        ForEach(repo.snap.roles.byRole.keys.sorted(), id: \.self) { Text($0).tag($0) }
                    }
                } else {
                    LabeledContent("Role", value: inferred)
                }
                if needsLead {
                    Picker("Lead", selection: $lead) {
                        Text("Pick a lead").tag("")
                        ForEach(repo.team.allLeadNames, id: \.self) { Text($0).tag($0) }
                    }
                }
                HStack {
                    TextField("Model", text: $model, prompt: Text(defaults?.model ?? "default"))
                    Picker("Effort", selection: $effort) {
                        Text("Default (\(defaults?.effort ?? "-"))").tag("")
                        ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { Text($0).tag($0) }
                    }
                }
                HStack(spacing: 6) {
                    ForEach([("opus", "high"), ("sonnet", "medium"), ("haiku", "low")], id: \.0) { m, e in
                        Button("\(m)·\(e)") { model = m; effort = e }.buttonStyle(.ghost).controlSize(.small)
                    }
                }
                if repo.snap.roles.hasRuntimeColumn {
                    Picker("Runtime", selection: $runtime) {
                        Text("Default (\(defaults?.runtime ?? "claude"))").tag("")
                        Text("Claude").tag("claude")
                        Text("Codex").tag("codex").disabled(LoginEnvironment.which("codex", env: repo.env) == nil)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your comment (posted on \(req.ticket); the new agent reads it first)").font(Theme.small).foregroundStyle(.secondary)
                    TextEditor(text: $comment).font(Theme.body).frame(height: 80)
                }
            }
            if let a = reassigning {
                Text("\(req.ticket) is assigned to \(a). Starting \(req.name) reassigns it, and \(a) and its lead get a message saying so.")
                    .font(Theme.small).foregroundStyle(.orange)
            }
            if needsLead && lead.isEmpty { Text("Pick the lead this agent reports to.").font(Theme.small).foregroundStyle(.secondary) }
            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, st in
                        HStack(spacing: 6) {
                            Text(st.1 == nil ? "◔" : (st.1! ? "✓" : "✕")).foregroundStyle(st.1 == false ? .orange : .secondary)
                            Text(st.0).font(Theme.small)
                        }
                    }
                }
            }
            if let failure { Text(failure).font(Theme.small).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Spacer()
                Button(done ? "Close" : "Cancel") { onDone(done); dismiss() }.keyboardShortcut(.cancelAction)
                if !done {
                    RunButton(title: failure == nil ? "Start and assign" : "Retry", prominent: true) { await run() }
                        .disabled(busy || role.isEmpty || (needsLead && lead.isEmpty))
                }
            }
        }
        .padding(20).frame(width: 560)
        .onAppear {
            comment = req.comment
            lead = ticket?.lead ?? ""
            if lead.isEmpty, let only = repo.team.allLeadNames.first, repo.team.allLeadNames.count == 1 { lead = only }
        }
    }

    func step(_ label: String, _ ok: Bool?) {
        if let i = steps.lastIndex(where: { $0.0 == label }) { steps[i].1 = ok } else { steps.append((label, ok)) }
    }

    func run() async {
        busy = true; failure = nil; steps = []
        defer { busy = false }
        let key = req.ticket, name = req.name
        // 1. the comment, on the ticket (only once, even on Retry)
        if !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !(ticket?.comments.contains { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == comment.trimmingCharacters(in: .whitespacesAndNewlines) } ?? false) {
            step("Comment on \(key)", nil)
            let r = await repo.run(.ticketComment(key, comment))
            step("Comment on \(key)", r.ok)
            guard r.ok else { failure = "Couldn’t comment: \(r.err.isEmpty ? r.out : r.err)"; return }
        }
        // 2. start the agent
        var o = HarnessCommand.StartOptions()
        o.name = name; o.ticket = key; o.model = model; o.effort = effort; o.runtime = runtime
        if inferred.isEmpty { o.role = explicitRole }
        if needsLead { o.lead = lead }
        o.prompt = "Start on \(key). The human's instruction is the latest comment on the ticket: read it first."
        step("Start \(name)", nil)
        let started = await repo.run(.agentStart(o))
        step("Start \(name)", started.ok)
        guard started.ok else { failure = "Start failed: \((started.err.isEmpty ? started.out : started.err).trimmingCharacters(in: .whitespacesAndNewlines)). Nothing was assigned."; return }
        // 3. assign at once: the agent's first move (to in-progress) needs an assignee
        let previous = reassigning
        step("Assign \(key) to \(name)", nil)
        let assigned = await repo.run(.ticketAssign(key, name, lead: needsLead ? lead : nil))
        step("Assign \(key) to \(name)", assigned.ok)
        if !assigned.ok { failure = "Assign failed: \(assigned.err.isEmpty ? assigned.out : assigned.err)" }
        // 4. tell the lead (and a replaced assignee)
        if repo.snap.hasMsg {
            if needsLead && !lead.isEmpty {
                await repo.run(.msg(lead, "You have a new engineer, \(name), on \(key), started by the human.", ticket: key))
            }
            if let prev = previous {
                await repo.run(.msg(prev, "\(key) is reassigned to \(name), started by the human. Stop work on it and hand over anything useful in a ticket comment.", ticket: key))
            }
            step("Tell \(lead.isEmpty ? "the team" : lead)", true)
        }
        // 5. watch the new pane for a minute
        step("Watching \(name) start (up to 60 s)", nil)
        for _ in 0..<30 {
            try? await Task.sleep(for: .seconds(2))
            repo.reload()
            if let p = repo.pane(for: name), p.dead {
                step("Watching \(name) start (up to 60 s)", false)
                failure = "\(name) stopped right after starting\(p.deadStatus.map { " (exit \($0))" } ?? ""). Retry reuses its window. \(key) stays assigned to \(name)."
                return
            }
            if repo.team.byName[name].map({ !$0.row.sessionId.isEmpty }) ?? false { break }
        }
        let rt = runtime.isEmpty ? (defaults?.runtime ?? "claude") : runtime
        if rt != "codex", !(repo.team.byName[name].map { !$0.row.sessionId.isEmpty } ?? false), repo.pane(for: name)?.dead ?? true {
            step("Watching \(name) start (up to 60 s)", false)
            failure = "\(name) stopped right after starting: no session registered. Retry reuses its window. \(key) stays assigned to \(name)."
            return
        }
        step("\(name) is running", true)
        done = failure == nil
    }
}

extension Ticket {
    static func statusTitle(_ s: String) -> String {
        switch s {
        case "in-progress": return "In progress"
        case "in-review": return "In review"
        case "wontfix": return "Won’t fix"
        default: return s.prefix(1).uppercased() + s.dropFirst()
        }
    }
    static func statusColor(_ s: String) -> Color {
        switch s {
        case "in-progress": return Color.dyn(0x4CB782, 0x3A9E6C)
        case "in-review": return Theme.accent
        case "blocked": return Theme.danger
        case "done": return Theme.textTertiary
        case "todo": return Theme.textSecondary
        default: return Theme.textTertiary.opacity(0.6)
        }
    }
}
