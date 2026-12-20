import AgentFactoryCore
import SwiftUI

/// A text editor with an @ picker: typing @ lists agents (name, role, lead, state), filtered as you type.
struct MentionField: View {
    let repo: RepoModel
    @Binding var text: String
    var placeholder = ""
    var minHeight: CGFloat = 70
    @FocusState private var editorFocused: Bool

    var query: String? {
        guard let m = text.range(of: "@([\\w.-]*)$", options: .regularExpression) else { return nil }
        return String(text[m].dropFirst())
    }

    var candidates: [TeamSession] {
        guard let q = query else { return [] }
        return repo.team.sessions.filter { !$0.isHuman && $0.status != .ended && (q.isEmpty || $0.name.localizedCaseInsensitiveContains(q)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text).font(Theme.body).frame(minHeight: minHeight, maxHeight: max(minHeight, 160))
                    .focused($editorFocused)
                    // Tab or Return picks the first match while the @ list is open
                    .onKeyPress(.tab) { pickFirst() }
                    .onKeyPress(.return, phases: .down) { press in press.modifiers.isEmpty ? pickFirst() : .ignored }
                    .scrollContentBackground(.hidden).padding(4)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.border))
                if text.isEmpty { Text(placeholder).font(Theme.body).foregroundStyle(.tertiary).padding(9).allowsHitTesting(false) }
            }
            if !candidates.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(candidates.prefix(6)) { s in
                        Button { pick(s.name) } label: {
                            HStack {
                                Text("@\(s.name)").font(Theme.body.weight(.medium))
                                Text([s.role, s.lead].filter { !$0.isEmpty }.joined(separator: " · ")).font(Theme.small).foregroundStyle(.secondary)
                                Spacer()
                                StatusChip(status: s.status)
                            }.padding(.horizontal, 8).padding(.vertical, 4).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.border))
            }
            if query != nil, !repo.snap.hasMsg {
                Text("This repo’s agent-factory can’t send messages yet, so tags won’t reach anyone.").font(Theme.small).foregroundStyle(.orange)
            }
        }
    }
}

extension MentionField {
    /// Completes the @name being typed and puts the caret back in the editor, after the name.
    func pick(_ name: String) {
        if let r = text.range(of: "@[\\w.-]*$", options: .regularExpression) { text.replaceSubrange(r, with: "@\(name) ") }
        editorFocused = true
    }
    func pickFirst() -> KeyPress.Result {
        guard let first = candidates.first, query != nil else { return .ignored }
        pick(first.name)
        return .handled
    }
}

struct HarnessTooOld: View {
    let repo: RepoModel
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("This repo’s agent-factory can’t send messages yet.").font(Theme.h2)
                Text("Messaging and @tags need agent-factory in ~/.agent-factory, which the app installs when it opens. Quit and reopen the app, or run:").font(Theme.body).foregroundStyle(.secondary)
                CommandText(text: "python3 <agent-factory>/install.py")
            }
        }
    }
}

/// The message composer (msg <name> --file -). Opened from a thread, a terminal header or a session.
struct Composer: View {
    let repo: RepoModel
    @Local var target: ComposeTarget
    @Environment(\.dismiss) var dismiss
    @Local private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Message \(target.to)").font(Theme.title)
            if !repo.snap.hasMsg {
                HarnessTooOld(repo: repo)
            } else {
                if let s = repo.team.byName[target.to] {
                    HStack { StatusChip(status: s.status); Text(deliveryHint(s)).font(Theme.small).foregroundStyle(.secondary) }
                }
                TextField("Ticket (optional)", text: $target.ticket).textFieldStyle(.roundedBorder).frame(width: 200)
                MentionField(repo: repo, text: $target.text, placeholder: "What should \(target.to) do?", minHeight: 120)
                if let result { Text(result).font(Theme.small) }
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if repo.snap.hasMsg {
                    if let s = repo.team.byName[target.to], !s.status.isLive {
                        RunButton(title: "Resume, then send") {
                            await repo.run(.agentResume(target.to))
                            await send()
                        }
                    }
                    RunButton(title: "Send", prominent: true) { await send() }.disabled(target.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(20).frame(width: 520)
    }

    func deliveryHint(_ s: TeamSession) -> String {
        switch s.status {
        case .working: "Working: typed in now, read when the current step ends."
        case .waitingOnYou, .needsYou: "Waiting on you: the message queues until its next turn."
        case .crashed, .ended: "Not running: resume it, or the message waits in its inbox."
        default: "Idle: typed into its window now."
        }
    }

    func send() async {
        let r = await repo.run(.msg(target.to, target.text, ticket: target.ticket))
        switch Delivery.from(r) {
        case .delivered: result = "✓ Delivered"; target.text = ""; dismiss()
        case .queued: result = "◔ Queued"; target.text = ""; dismiss()
        case .failed(let e): result = "✕ \(e)"
        }
    }
}

struct NotesView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    @Local private var filter = "all"
    @Local private var text = ""
    @Local private var ticket = ""
    @Local private var seenAtOpen = ""

    var notes: [Note] {
        let all = repo.snap.notes.reversed()
        switch filter {
        case "unread": return all.filter { $0.at > seenAtOpen && $0.who != "human" }
        case "2h": return all.filter { (ISOTime.minutesSince($0.at, now: Date()) ?? 999) < 120 }
        case "all": return Array(all)
        default: return all.filter { $0.ticket == filter }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: "Shared notes", subtitle: "Notes share information. They never give orders.") {
                Picker("", selection: $filter) {
                    Text("all").tag("all"); Text("unread").tag("unread"); Text("last 2h").tag("2h")
                    ForEach(Array(Set(repo.snap.notes.map(\.ticket).filter { !$0.isEmpty })).sorted(), id: \.self) { Text($0).tag($0) }
                }.frame(width: 160).labelsHidden()
            }
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    MentionField(repo: repo, text: $text, placeholder: "Post a note for every session… (to instruct an agent, tag it)", minHeight: 50)
                    HStack {
                        TextField("Ticket (optional)", text: $ticket).textFieldStyle(.roundedBorder).frame(width: 160)
                        Spacer()
                        RunButton(title: "Post note", prominent: true) {
                            let body = text
                            let r = await repo.run(.noteAdd(body, ticket: ticket.uppercased()))
                            if r.ok { text = ""; _ = await Tagger(repo: repo).tag(text: body, ticket: ticket.uppercased()) }
                        }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if notes.isEmpty {
                        HStack { Text("Nothing new since you last looked.").foregroundStyle(.secondary); Button("Show older") { filter = "all" } }
                    }
                    ForEach(notes) { n in
                        Card {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(n.who).font(Theme.small.weight(.semibold))
                                    Text(localTime(n.at)).font(Theme.small).foregroundStyle(.tertiary)
                                    if !n.ticket.isEmpty { Button(n.ticket) { app.openTicket(n.ticket) }.buttonStyle(.borderless).font(Theme.small) }
                                    if isNoteAndBug(n) { Text("note + bug").font(Theme.small).foregroundStyle(.orange) }
                                    if n.at > seenAtOpen && n.who != "human" { Text("new").font(Theme.small.weight(.semibold)).foregroundStyle(Theme.accent) }
                                }
                                Text(n.text).font(Theme.body).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
        }
        .padding(18)
        .onAppear {
            seenAtOpen = app.prefs.notesSeen
            if let last = repo.snap.notes.last?.at { app.prefs.notesSeen = max(app.prefs.notesSeen, last) }
        }
    }

    /// The note names a bug ticket that the note's author reported.
    func isNoteAndBug(_ n: Note) -> Bool {
        n.text.allMatches(repo.snap.config.keyPattern).compactMap { $0[0] }.contains { k in
            guard let t = repo.snap.ticket(k) else { return false }
            return t.type == "bug" && t.reporter == n.who
        }
    }
}

struct MessagesView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    @Local private var selected: String?
    @Local private var draft = ""

    /// One thread per pair of participants.
    var threads: [(key: String, a: String, b: String, last: String)] {
        var map: [String: (String, String, String)] = [:]
        for m in repo.snap.messages {
            let pair = [m.from, m.to].sorted()
            let k = pair.joined(separator: "|")
            map[k] = (pair[0], pair[1], max(map[k]?.2 ?? "", m.at))
        }
        for s in repo.team.sessions where !s.isHuman {
            let k = ["human", s.name].sorted().joined(separator: "|")
            if map[k] == nil, !humanReplies(s.name).isEmpty { map[k] = ("human", s.name, humanReplies(s.name).last?.at ?? "") }
        }
        return map.map { ($0.key, $0.value.0, $0.value.1, $0.value.2) }.sorted { $0.last > $1.last }
    }

    func humanReplies(_ name: String) -> [ConversationTurn] {
        (repo.snap.conversationDays[name] ?? []).prefix(7).reversed().flatMap { repo.conversation(name, day: $0) }
            .filter { $0.who == "message from human" }
    }

    var body: some View {
        HSplitView {
            List(selection: $selected) {
                ForEach(threads, id: \.key) { t in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.a == "human" ? "you ↔ \(t.b)" : t.b == "human" ? "you ↔ \(t.a)" : "\(t.a) ↔ \(t.b)").font(Theme.body.weight(.medium))
                        Text(localTime(t.last)).font(Theme.small).foregroundStyle(.secondary)
                    }.tag(t.key)
                }
            }
            .frame(minWidth: 200, idealWidth: 240, maxWidth: 300)
            if let key = selected ?? threads.first?.key { thread(key) } else { EmptyCard(title: "No messages yet") }
        }
    }

    @ViewBuilder func thread(_ key: String) -> some View {
        let parts = key.components(separatedBy: "|")
        let other = parts.first { $0 != "human" } ?? parts[0]
        let withHuman = parts.contains("human")
        let msgs = repo.snap.messages.filter { [$0.from, $0.to].sorted().joined(separator: "|") == key }
        let replies = withHuman ? humanReplies(other) : []
        let inbox = repo.snap.inbox[other] ?? []
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(merged(msgs, replies), id: \.id) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(item.who).font(Theme.small.weight(.semibold))
                                Text(localTime(item.at)).font(Theme.small).foregroundStyle(.tertiary)
                                if item.queued, inbox.contains(where: { $0.text == item.text || item.text.hasSuffix($0.text) }) {
                                    Text("◔ queued").font(Theme.small).foregroundStyle(.secondary)
                                }
                                if item.flag { Text("engineer → engineer").font(Theme.small).foregroundStyle(.orange) }
                            }
                            Text(item.text).font(Theme.body).textSelection(.enabled)
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(item.who == "you" ? Theme.accent.opacity(0.06) : Theme.subtle, in: RoundedRectangle(cornerRadius: 6))
                    }
                    if withHuman, let s = repo.team.byName[other], let last = msgs.last(where: { $0.from == "human" }),
                       !replies.contains(where: { $0.at >= last.at }) {
                        HStack { Text("\(other) is"); StatusChip(status: s.status); Text("· its reply shows when the turn ends") }
                            .font(Theme.small).foregroundStyle(.secondary)
                    }
                }.padding(14)
            }
            Divider()
            if withHuman {
                if repo.snap.hasMsg {
                    HStack(alignment: .bottom) {
                        MentionField(repo: repo, text: $draft, placeholder: "Message \(other)…", minHeight: 44)
                        RunButton(title: "Send", prominent: true) {
                            let r = await repo.run(.msg(other, draft))
                            if r.ok { draft = "" }
                        }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.padding(10)
                } else {
                    HarnessTooOld(repo: repo).padding(10)
                }
            }
        }
    }

    struct Item { let id: String; let at: String; let who: String; let text: String; let queued: Bool; let flag: Bool }

    func merged(_ msgs: [Message], _ replies: [ConversationTurn]) -> [Item] {
        let engineers = Set(repo.team.engineers.map(\.name))
        var out = msgs.map { m in
            Item(id: m.id, at: m.at, who: m.from == "human" ? "you" : "\(m.from) → \(m.to)", text: m.text, queued: m.queued,
                 flag: engineers.contains(m.from) && engineers.contains(m.to))
        }
        out += replies.map { Item(id: $0.id, at: $0.at, who: "\($0.to) replied", text: $0.answer, queued: false, flag: false) }
        return out.sorted { $0.at < $1.at }
    }
}
