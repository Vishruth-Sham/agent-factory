import AgentFactoryCore
import AppKit
import SwiftUI

struct SessionsView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    @Local private var showEnded = false
    @Local private var tab = "terminal"
    @Local private var slot = TerminalSlot()

    var list: [TeamSession] { repo.team.sessions.filter { showEnded || $0.status != .ended } }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                List(selection: Binding(get: { app.selectedSession }, set: { app.selectedSession = $0 })) {
                    ForEach(list) { s in
                        HStack { Text(s.displayName).lineLimit(1); Spacer(); StatusChip(status: s.status) }.tag(s.id)
                    }
                }
                Toggle("Show ended", isOn: $showEnded).padding(8).font(Theme.small)
            }
            .frame(minWidth: 220, idealWidth: 250, maxWidth: 320)
            if let id = app.selectedSession, let s = repo.team.byName[id] {
                VStack(alignment: .leading, spacing: 0) {
                    SessionHeader(repo: repo, s: s).padding(14)
                    if s.status == .crashed { CrashedCard(repo: repo, s: s).padding(.horizontal, 14) }
                    if case .stale(let m) = s.status {
                        Card { Text("◷ No activity for \(plural(m, "minute")). Last action: \(s.lastAction)").font(Theme.body) }.padding(.horizontal, 14)
                    }
                    Picker("", selection: $tab) {
                        Text("Terminal").tag("terminal"); Text("Log").tag("log"); Text("Activity").tag("activity")
                    }.pickerStyle(.segmented).labelsHidden().padding(14).frame(maxWidth: 360)
                    switch tab {
                    case "terminal":
                        if app.rightPane == .terminal {
                            EmptyCard(title: "The terminal is open on the right.")
                        } else {
                            TerminalPaneView(repo: repo, sessionID: s.id, slot: slot)
                        }
                    case "log": ConversationLog(repo: repo, s: s)
                    default: SessionActivity(repo: repo, s: s)
                    }
                }
                .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
                .onDisappear { slot.stop() }
                .onChange(of: tab) { if tab != "terminal" { slot.stop() } }
                .onAppear { if s.isHuman { tab = "log" } }
            } else {
                EmptyCard(title: "Pick a session")
            }
        }
    }
}

struct SessionHeader: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let s: TeamSession
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(s.displayName).font(Theme.title)
                StatusChip(status: s.status)
                RuntimeBadge(runtime: s.runtime, show: repo.snap.roles.hasRuntimeColumn)
                Spacer()
                Button("Message") { app.composeTo = ComposeTarget(to: s.name, ticket: s.ticket) }.disabled(s.isHuman || !repo.snap.hasMsg)
                if !s.lead.isEmpty { Button("Message its lead") { app.composeTo = ComposeTarget(to: s.lead, ticket: s.ticket, text: "About \(s.name): ") }.disabled(!repo.snap.hasMsg) }
                Button("Open in iTerm") { Task { await openInITerm() } }
            }
            SessionFacts(repo: repo, s: s)
            if s.runtime == "codex", repo.snap.config["codex_hook_trust"] == "review" {
                Text("Codex hooks need review in Codex (/hooks) before they run.").font(Theme.small).foregroundStyle(.orange)
            }
        }
    }

    func openInITerm() async {
        let r = await repo.run(.agentOpen())
        if r.out.contains("already open") { NSWorkspace.shared.launchApplication("iTerm") }
    }
}

struct SessionFacts: View {
    let repo: RepoModel
    let s: TeamSession
    var body: some View {
        let live = liveModel(s.row["transcript_path"], runtime: s.runtime)
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow { label("role"); Text(s.role) ; label("lead"); Text(s.lead.isEmpty ? "—" : s.lead) }
            GridRow { label("model"); Text([live ?? s.model, s.effort].filter { !$0.isEmpty }.joined(separator: "·")); label("ticket"); Text(s.ticket.isEmpty ? "—" : s.ticket) }
            GridRow { label("tmux"); Text(s.isHuman ? "—" : "\(repo.snap.config.tmuxSession):\(s.name)").font(Theme.mono); label("since"); Text(fmtAge(s.sinceMinutes)) }
            GridRow { label("last"); Text(s.lastAction).lineLimit(2).gridCellColumns(3) }
        }.font(Theme.small)
    }
    func label(_ s: String) -> some View { Text(s).foregroundStyle(.secondary) }
}

/// The session's live model from its transcript, read from the end (as bin/status does).
func liveModel(_ path: String, runtime: String) -> String? {
    guard !path.isEmpty, let h = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? h.close() }
    let end = (try? h.seekToEnd()) ?? 0
    let chunk: UInt64 = 512 * 1024
    var pos = end
    var carry = Data()
    while pos > 0 && end - pos < 16 * 1024 * 1024 {
        let start = pos > chunk ? pos - chunk : 0
        try? h.seek(toOffset: start)
        var data = h.readData(ofLength: Int(pos - start)) + carry
        var lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        carry = start > 0 ? Data(lines.removeFirst()) : Data()
        for line in lines.reversed() {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if o["type"] as? String == "turn_context", let m = (o["payload"] as? [String: Any])?["model"] as? String { return m }
            if o["type"] as? String == "assistant", o["isSidechain"] as? Bool != true,
               let m = (o["message"] as? [String: Any])?["model"] as? String,
               let fam = m.firstMatch("claude-([a-z]+)")?[1] { return fam }
        }
        pos = start
        data = Data()
    }
    return nil
}

private extension String {
    func firstMatch(_ p: String) -> [String?]? {
        guard let r = try? NSRegularExpression(pattern: p),
              let m = r.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: self).map { String(self[$0]) } }
    }
}

struct CrashedCard: View {
    let repo: RepoModel
    let s: TeamSession
    var body: some View {
        Card {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("✕ \(s.displayName) crashed").font(Theme.h2)
                    let code = repo.pane(for: s.name)?.deadStatus
                    Text(["exit \(code.map(String.init) ?? "unknown")", "last update \(localTime(s.state.updatedAt))",
                          s.row["transcript_path"].isEmpty ? nil : "transcript saved"].compactMap { $0 }.joined(separator: " · "))
                        .font(Theme.small).foregroundStyle(.secondary)
                }
                Spacer()
                if !s.row["transcript_path"].isEmpty {
                    Button("Open transcript") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s.row["transcript_path"])]) }
                }
                RunButton(title: "Resume it", prominent: true) { await repo.run(.agentResume(s.name)) }
            }
        }
    }
}

struct ConversationLog: View {
    let repo: RepoModel
    let s: TeamSession
    @Local private var day = ""

    var logName: String { s.isHuman ? "human-\(s.sessionId.prefix(8))" : s.name }
    var days: [String] { repo.snap.conversationDays[logName] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Day", selection: $day) { ForEach(days, id: \.self) { Text($0).tag($0) } }.frame(width: 200)
                Spacer()
            }.padding(.horizontal, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if s.status == .working {
                        Card { HStack { Text("● now").font(Theme.small.weight(.semibold)); Text(s.lastAction).font(Theme.small) } }
                    }
                    let turns = day.isEmpty ? [] : repo.conversation(logName, day: day).reversed()
                    if turns.isEmpty { Text("No conversation log for this day.").foregroundStyle(.secondary) }
                    ForEach(Array(turns)) { t in
                        Card {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(localTime(t.at)).font(Theme.small).foregroundStyle(.tertiary)
                                    Text(t.who == "human" ? "you" : t.who).font(Theme.small.weight(.semibold))
                                }
                                Text(t.prompt).font(Theme.body).foregroundStyle(.secondary).textSelection(.enabled)
                                ForEach(t.actions, id: \.self) { a in
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        let k = ConversationTurn.kind(of: a)
                                        Text(k).font(Theme.small.weight(.medium)).foregroundStyle(k.hasPrefix("✗") ? .orange : .secondary).frame(width: 80, alignment: .leading)
                                        Text(a.hasPrefix(k) ? String(a.dropFirst(k.count)).trimmingCharacters(in: CharacterSet(charactersIn: ": ")) : a).font(Theme.small)
                                    }
                                }
                                if !t.answer.isEmpty { Text(.init(t.answer)).font(Theme.body).textSelection(.enabled) }
                            }
                        }
                    }
                }.padding(14)
            }
        }
        .onAppear { if day.isEmpty { day = days.first ?? "" } }
        .onChange(of: s.id) { day = days.first ?? "" }
    }
}

/// Ticket history lines and commits whose Agent: trailer is this session.
struct SessionActivity: View {
    let repo: RepoModel
    let s: TeamSession
    @Local private var commits: [(String, String, String)] = []
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(title: "Commits")
                ForEach(commits, id: \.0) { c in
                    HStack { Text(String(c.0.prefix(7))).font(Theme.mono); Text(localTime(c.1, date: true)).font(Theme.small).foregroundStyle(.tertiary); Text(c.2).font(Theme.small) }
                }
                if commits.isEmpty { Text("No commits with Agent: \(s.name)").foregroundStyle(.secondary) }
                SectionHeader(title: "Ticket history")
                let lines = repo.snap.tickets.flatMap { t in t.history.filter { $0.who == s.name }.map { (t.key, $0) } }.sorted { $0.1.at > $1.1.at }
                ForEach(lines, id: \.1) { k, h in
                    HStack { Text(localTime(h.at, date: true)).font(Theme.small).foregroundStyle(.tertiary); Text(k).font(Theme.small.weight(.medium)); Text(h.text).font(Theme.small) }
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: s.id) {
            guard !s.name.isEmpty else { return }
            let r = await repo.git(["log", "--all", "--format=%H%x1f%aI%x1f%s%x1f%B%x1e", "--grep", "Agent: \(s.name)"])
            commits = r.out.components(separatedBy: "\u{1e}").compactMap { rec in
                let p = rec.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1f}")
                guard p.count >= 4, p[3].range(of: "(?m)^Agent:[ \\t]*\(NSRegularExpression.escapedPattern(for: s.name))\\s*$", options: .regularExpression) != nil else { return nil }
                return (p[0], p[1], p[2])
            }
        }
    }
}
