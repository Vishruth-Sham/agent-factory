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
                    Picker("Lead", selection: $leadFilter) {
                        Text("all leads").tag("all")
                        ForEach(repo.team.allLeadNames, id: \.self) { Text($0).tag($0) }
                        Text("no lead").tag("none")
                    }.frame(width: 150)
                    Picker("Type", selection: $typeFilter) {
                        Text("all types").tag("all")
                        ForEach(["task", "bug", "chore", "spike"], id: \.self) { Text($0).tag($0) }
                    }.frame(width: 130)
                    Picker("Epic", selection: $epicFilter) {
                        Text("all epics").tag("all")
                        ForEach(epics) { Text("\($0.key) \($0.title)").tag($0.key) }
                    }.frame(width: 180)
                }.labelsHidden()
            }
            if repo.snap.tickets.isEmpty {
                EmptyCard(title: "The board is empty.", message: "Tickets will be \(repo.snap.config.ticketPrefix)-001, -002 …",
                          action: ("New ticket", { app.newTicketSheet = true }))
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Self.columns, id: \.self) { col in column(col) }
                    }
                }
            }
        }
        .padding(18)
        .sheet(item: $blockAsk) { t in BlockSheet(repo: repo, ticket: t) }
        .alert("Won’t fix", isPresented: $showWontfix, presenting: wontfixAsk) { t in
            WontfixField(repo: repo, ticket: t)
        } message: { t in Text("Why won’t \(t.key) be fixed?") }
    }

    func column(_ col: String) -> some View {
        let all = tickets.filter { $0.status == col }.sorted { $0.updated > $1.updated }
        let shown = col == "done" ? Array(all.prefix(5)) : all
        let allowed = dragging.map { Ticket.canMove(from: $0.status, to: col) || $0.status == col } ?? true
        return VStack(alignment: .leading, spacing: 8) {
            HStack { Text(col).font(Theme.small.weight(.semibold)); Text("\(all.count)").font(Theme.small).foregroundStyle(.secondary) }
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
        .padding(8)
        .frame(width: 240)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 8))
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

    var body: some View {
        let t = ticket
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(t.key).font(Theme.small.weight(.semibold)).foregroundStyle(.secondary).fixedSize()
                Text(t.priority).font(Theme.small).foregroundStyle(t.priority == "blocker" || t.priority == "high" ? .primary : .secondary)
                Text(t.type).font(Theme.small).foregroundStyle(.secondary)
                if t.type == "bug" && t.status == "backlog" { Text("untriaged").font(Theme.small).foregroundStyle(.orange) }
                Spacer(minLength: 0)
            }.lineLimit(1)
            Text(t.title).font(Theme.body).lineLimit(3)
            HStack(spacing: 6) {
                if !t.assignee.isEmpty { Text(t.assignee).font(Theme.small) }
                if !t.lead.isEmpty { Text("· \(t.lead)").font(Theme.small).foregroundStyle(.secondary) }
                if !t.epic.isEmpty { Text(t.epic).font(Theme.small).foregroundStyle(.tertiary) }
            }
            if let foot = footnote { Text(foot).font(Theme.small).foregroundStyle(foot.contains("waits on you") ? Theme.accent : .secondary) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.border))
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
                if let p = team.proposals.first(where: { $0.key == t.key }) { return "proposed → \(p.engineer)" }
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

    var body: some View {
        if let t = repo.snap.ticket(key) {
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(t.key).font(Theme.h2).foregroundStyle(.secondary)
                            TicketStatusChip(status: t.status)
                            Spacer()
                            if t.status == "in-review" { Button("Land") { app.openLand(t.key) }.buttonStyle(.borderedProminent).tint(Theme.accent) }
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
        } else {
            EmptyCard(title: "No ticket \(key)")
        }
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
                Text("Title, type, priority, epic, component and description are read-only: bin/ticket has no command to change them.")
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
