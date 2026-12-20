import AgentFactoryCore
import SwiftUI

struct Sidebar: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel

    /// Counts only where they mean "unread".
    func count(_ s: Screen) -> Int? {
        switch s {
        case .notes: return repo.snap.notes.filter { $0.at > app.prefs.notesSeen && $0.who != "human" }.count
        case .messages: return repo.snap.messages.filter { $0.to == "human" && $0.at > app.prefs.messagesSeen }.count
        default: return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            RepoSwitcher(repo: repo).padding(.horizontal, Space.s).padding(.top, Space.xs).padding(.bottom, Space.s)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    let waiting = repo.team.needsYou.count
                    if waiting > 0 {
                        SidebarRow(title: "Waiting for you", selected: false, count: waiting, accent: true, hint: "⌘J") {
                            Circle().fill(Theme.accent).frame(width: 7, height: 7)
                        } action: { app.jumpToOldestNeed() }
                        .padding(.bottom, Space.xs)
                    }
                    ForEach(Screen.nav(classic: app.prefs.classicScreens)) { s in
                        SidebarRow(title: s.rawValue, selected: app.screen == s && app.selectedTicket == nil, count: count(s)) {
                            Image(systemName: s.icon).font(.system(size: 13))
                        } action: { app.open(s) }
                    }
                    if !repo.team.leads.isEmpty {
                        Text("Teams").font(Theme.label).foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, Space.m).padding(.top, Space.l).padding(.bottom, Space.xs)
                        ForEach(repo.team.leads) { l in
                            SidebarRow(title: l.name, selected: app.selectedSession == l.id && app.rightPane == .terminal,
                                       count: repo.team.members(of: l.name).filter { $0.status != .ended }.count, muted: true) {
                                StatusDot(status: l.status, size: 6).frame(width: 14)
                            } action: { app.open(.map); app.openTerminal(l.id) }
                        }
                    }
                }
                .padding(.horizontal, Space.s)
            }
            Spacer(minLength: 0)
            SidebarFooter(repo: repo)
        }
    }
}

struct SidebarRow<Icon: View>: View {
    let title: String
    let selected: Bool
    var count: Int?
    var accent = false
    var muted = false
    var hint: String?
    @ViewBuilder var icon: Icon
    let action: () -> Void
    @Local private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                icon.frame(width: 18).foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                Text(title).font(Theme.label.weight(selected || accent ? .medium : .regular))
                    .foregroundStyle(accent ? Theme.accentText : (selected ? Theme.textPrimary : (muted ? Theme.textSecondary : Theme.textPrimary)))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let hint, hover { Text(hint).font(Theme.micro).foregroundStyle(Theme.textTertiary) }
                if let count, count > 0 {
                    Text("\(count)").font(Theme.micro).monospacedDigit().foregroundStyle(accent ? Theme.accentText : Theme.textTertiary)
                }
            }
            .padding(.horizontal, Space.s).frame(height: 28)
            .background(selected ? Theme.surface3 : (hover ? Theme.surface2.opacity(0.7) : .clear),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// The repo switcher: a row at the top of the sidebar with a monogram, the repo and its branch.
struct RepoSwitcher: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    var body: some View {
        Menu {
            ForEach(app.repos) { r in
                Button { app.selectedRepoID = r.id } label: {
                    if r.id == repo.id { Label(r.name, systemImage: "checkmark") } else { Text(r.name) }
                }
            }
            Divider()
            Button("Open Repo…") { OpenRepo.run(app) }
            if app.repos.count > 1 { Button("Close \(repo.name)") { app.removeRepo(repo) } }
        } label: {
            HStack(spacing: Space.s) {
                Text(String(repo.name.prefix(1)).uppercased()).font(Theme.label)
                    .frame(width: 24, height: 24)
                    .background(Theme.surface3, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 0) {
                    Text(repo.name).font(Theme.headline).lineLimit(1)
                    Text(repo.mainBranch).font(Theme.monoMicro).foregroundStyle(Theme.textTertiary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
            }
            .padding(Space.xs + 2)
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help(repo.root.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
    }
}

struct SidebarFooter: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    var body: some View {
        HStack(spacing: Space.s) {
            Circle().fill(repo.tmuxRunning ? Color.dyn(0x4CB782, 0x3A9E6C) : Theme.textTertiary).frame(width: 7, height: 7)
            Text(repo.tmuxRunning ? "Team running" : "Team stopped").font(Theme.caption).foregroundStyle(Theme.textSecondary)
            if !repo.tmuxRunning {
                Button("Start") { Task { await repo.run(.agentUp()) } }.buttonStyle(.plain).font(Theme.caption.weight(.medium)).foregroundStyle(Theme.accentText)
            }
            Spacer()
            SettingsLink { Image(systemName: "gearshape") }.buttonStyle(.icon).help("Settings (⌘,)").accessibilityLabel("Settings (⌘,)")
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

/// One session in a list: name, role, lead, ticket, state, age, last action. Click → live terminal.
struct SessionRow: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let s: TeamSession
    var compact = false
    @Local private var hover = false
    @Local private var showPreview = false

    var body: some View {
        HStack(spacing: 10) {
            Text(s.displayName).font(Theme.body.weight(.medium)).frame(width: 130, alignment: .leading).lineLimit(1)
            if !compact {
                Text(s.role).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                Text(s.lead).foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
                Text([s.model, s.effort].filter { !$0.isEmpty }.joined(separator: "·")).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
            }
            Text(ticketText).frame(width: 120, alignment: .leading).lineLimit(1)
            StatusChip(status: s.status).frame(width: 120, alignment: .leading)
            Text(fmtAge(s.sinceMinutes)).foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
            if s.unreadable { Text("can’t read").font(Theme.small).foregroundStyle(.orange) }
            Text(s.lastAction).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            if s.status == .crashed {
                RunButton(title: "resume it →") { await repo.run(.agentResume(s.name)) }
            }
        }
        .font(Theme.body)
        .padding(.vertical, 5).padding(.horizontal, 8)
        .background(app.selectedSession == s.id ? Theme.accent.opacity(0.08) : (hover ? Theme.subtle : .clear), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { app.openTerminal(s.id) }
        .onHover { h in
            hover = h
            if h { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { if hover, repo.pane(for: s.name) != nil { showPreview = true } } }
            else { showPreview = false }
        }
        .popover(isPresented: $showPreview, arrowEdge: .bottom) {
            if let p = repo.pane(for: s.name), let t = repo.tmux {
                PanePreview(text: t.capture(p.paneId, lines: 40)).frame(width: 640, height: 300)
            }
        }
    }

    var ticketText: String {
        if let t = repo.team.openTicket(of: s.name) {
            if t.status == "blocked" { return "\(t.key) →\(repo.team.blockedBy(t).first ?? "?")" }
            return "\(t.key) \(t.status)"
        }
        return s.ticket
    }

}

struct OverviewView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    @Local private var filter = "all"

    var body: some View {
        let team = repo.team
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScreenHeader(title: "Overview", subtitle: "\(plural(team.live.count, "session")) · \(waitingLabel(team.needsYou.count))") { EmptyView() }

                if team.sessions.isEmpty {
                    Card {
                        EmptyCard(title: "Nobody is working yet. Start a lead first.", action: ("Start a lead", {
                            app.startPreset = StartPreset(role: "lead", name: "lead"); app.open(.start)
                        }))
                        RunButton(title: "Bring team up") { await repo.run(.agentUp()) }
                    }
                }

                // Leads
                if !team.leads.isEmpty || team.byName["scrum-master"] != nil {
                    SectionHeader(title: "Leads", count: team.leads.count)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 10)], spacing: 10) {
                        ForEach(team.leads) { l in LeadCard(repo: repo, lead: l) }
                        if let sm = team.byName["scrum-master"], sm.status != .ended {
                            Card {
                                HStack { Text("scrum-master").font(Theme.h2); Spacer(); StatusChip(status: sm.status) }
                                Text("\(plural(team.waitingTickets.count, "waiting ticket")) · \(plural(team.engineers.filter(\.free).count, "free engineer"))")
                                    .font(Theme.small).foregroundStyle(.secondary)
                            }.onTapGesture { app.openTerminal(sm.id) }
                        }
                    }
                }

                // Needs you
                SectionHeader(title: "Needs you", count: team.needsYou.count)
                if team.needsYou.isEmpty {
                    Card { HStack { Text("✓ Nothing needs you.").font(Theme.body); Spacer(); Button("Open stand-up") { app.open(.standup) } } }
                } else {
                    ForEach(team.needsYou) { s in NeedsYouCard(repo: repo, s: s) }
                }
                ForEach(team.proposals, id: \.key) { p in
                    Card {
                        HStack {
                            Text("Not yours").font(Theme.small).foregroundStyle(.tertiary)
                            Text("scrum-master proposes \(p.key) → \(p.engineer); \(p.lead) answers").foregroundStyle(.secondary)
                            Spacer()
                            Button("Open ticket") { app.openTicket(p.key) }.buttonStyle(.borderless)
                        }
                    }.opacity(0.7)
                }

                // Stream
                SectionHeader(title: "Stream")
                Card { StreamList(repo: repo, limit: 12) }

                // Sessions table
                HStack {
                    SectionHeader(title: "Sessions", count: team.live.count)
                    Spacer()
                    Picker("", selection: $filter) {
                        Text("all").tag("all")
                        ForEach(team.leads) { Text($0.name).tag($0.name) }
                        Text("needs me").tag("needs")
                    }.pickerStyle(.segmented).frame(maxWidth: 360)
                }
                Card(padding: 6) {
                    VStack(spacing: 0) {
                        ForEach(filtered(team)) { s in SessionRow(repo: repo, s: s) }
                        if filtered(team).isEmpty { Text("No sessions").foregroundStyle(.secondary).padding() }
                    }
                }
            }
            .padding(18)
        }
    }

    func filtered(_ t: Team) -> [TeamSession] {
        switch filter {
        case "all": t.live
        case "needs": t.needsYou
        default: t.live.filter { $0.name == filter || $0.lead == filter }
        }
    }
}

struct LeadCard: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let lead: TeamSession
    var body: some View {
        let members = repo.team.members(of: lead.name)
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text(lead.name).font(Theme.h2); Spacer(); StatusChip(status: lead.status) }
                Text("\(plural(members.count, "engineer")) · \(fmtAge(lead.sinceMinutes))").font(Theme.small).foregroundStyle(.secondary)
                Text(urgent).font(Theme.small).lineLimit(2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { app.openTerminal(lead.id) }
    }

    /// The lead's most urgent item, from the Teams rules.
    var urgent: String {
        let t = repo.team
        if lead.status.isWaiting {
            if t.isLandAsk(lead), let k = t.askedTicket(lead) { return "asks to land \(k)" }
            return "waiting on you: \(lead.lastAction)"
        }
        let mine = repo.snap.tickets.filter { $0.lead == lead.name }
        if let r = mine.first(where: { $0.status == "in-review" }) { return "\(r.key) in review" }
        if let b = mine.first(where: { $0.status == "blocked" }) { return "\(b.key) blocked" }
        if let c = t.members(of: lead.name).first(where: { $0.status == .crashed }) { return "\(c.name) crashed" }
        return lead.lastAction.isEmpty ? "—" : lead.lastAction
    }
}

struct NeedsYouCard: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let s: TeamSession

    var body: some View {
        let team = repo.team
        let pane = app.preview(s.name, in: repo)
        let land = team.isLandAsk(s) ? team.askedTicket(s, paneText: pane) : nil
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(s.displayName).font(Theme.h2)
                    StatusChip(status: s.status)
                    Text(fmtAge(s.sinceMinutes)).font(Theme.small).foregroundStyle(.secondary)
                    Spacer()
                    if team.isLandAsk(s) {
                        Button("Review & land") { app.openLand(land); app.openTerminal(s.id) }.buttonStyle(.primary)
                    }
                    Button("Open terminal") { app.openTerminal(s.id) }
                }
                if let land, let t = repo.snap.ticket(land) {
                    let counts = repo.snap.handoff(engineer: t.assignee, key: t.key)?.counts ?? [:]
                    Text("Land \(t.key) · \(t.title)").font(Theme.body.weight(.medium))
                    if !counts.isEmpty {
                        Text("Handoff: \(counts["passed"] ?? 0) passed · \(counts["failed"] ?? 0) failed · \(counts["skipped"] ?? 0) skipped")
                            .font(Theme.small).foregroundStyle(.secondary)
                    }
                } else if team.isLandAsk(s) {
                    Text("\(s.displayName) asks to land a ticket").font(Theme.body.weight(.medium))
                }
                Text(String(s.lastAction.prefix(90))).font(Theme.small).foregroundStyle(.secondary)
                AnswerBar(repo: repo, s: s)
                if let p = repo.pane(for: s.name), let t = repo.tmux {
                    PanePreview(text: t.capture(p.paneId, lines: 14)).frame(height: 150).clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }
}

/// Merged activity, newest first: messages between leads, notes, ticket history (handoffs, bugs, landings).
struct StreamList: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    var limit = 20

    struct Item: Identifiable { let id: String; let at: String; let who: String; let text: String; let ticket: String? }

    var items: [Item] {
        var out: [Item] = []
        let leads = Set(repo.team.allLeadNames)
        for m in repo.snap.messages where leads.contains(m.from) && leads.contains(m.to) {
            out.append(Item(id: "m" + m.id, at: m.at, who: "\(m.from) → \(m.to)", text: m.text, ticket: nil))
        }
        for n in repo.snap.notes { out.append(Item(id: "n" + n.id, at: n.at, who: "\(n.who) · note", text: n.text, ticket: n.ticket.isEmpty ? nil : n.ticket)) }
        for t in repo.snap.tickets {
            for h in t.history where h.text.contains("→ in-review") || h.text.contains("→ done") || h.text.hasPrefix("created (bug") {
                out.append(Item(id: "h\(t.key)\(h.at)\(h.text)", at: h.at, who: h.who, text: "\(t.key) \(h.text)", ticket: t.key))
            }
        }
        return Array(out.sorted { $0.at > $1.at }.prefix(limit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { i in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(localTime(i.at)).font(Theme.small).foregroundStyle(.tertiary).frame(width: 80, alignment: .leading)
                    Text(i.who).font(Theme.small.weight(.medium)).frame(width: 170, alignment: .leading).lineLimit(1)
                    Text(i.text).font(Theme.small).lineLimit(2)
                    Spacer()
                    if let t = i.ticket { Button(t) { app.openTicket(t) }.buttonStyle(.borderless).font(Theme.small) }
                }
            }
            if items.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
        }
    }
}

struct TeamsView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    var body: some View {
        let team = repo.team
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScreenHeader(title: "Teams", subtitle: plural(team.leads.count, "lead")) {
                    Button("+ Lead") { app.startPreset = StartPreset(role: "lead"); app.open(.start) }
                }
                ForEach(team.leads) { lead in
                    let members = team.members(of: lead.name)
                    let tickets = members.compactMap { team.openTicket(of: $0.name) }
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(lead.name).font(Theme.h2).onTapGesture { app.openTerminal(lead.id) }
                                StatusChip(status: lead.status)
                                Text("\(plural(members.count, "engineer")) · \(tickets.filter { $0.status == "in-review" }.count) in review · \(tickets.filter { $0.status == "blocked" }.count) blocked\(lead.status.isWaiting ? " · needs you" : "")")
                                    .font(Theme.small).foregroundStyle(.secondary)
                                Spacer()
                                Button("+ Engineer") { app.startPreset = StartPreset(role: "engineer", lead: lead.name); app.open(.start) }
                            }
                            if members.isEmpty {
                                HStack { Text("No engineers yet.").foregroundStyle(.secondary)
                                    Button("Start one under \(lead.name)") { app.startPreset = StartPreset(role: "engineer", lead: lead.name); app.open(.start) } }
                            }
                            ForEach(members) { m in
                                HStack(spacing: 10) {
                                    Text("└ \(m.name)").frame(width: 150, alignment: .leading)
                                    StatusChip(status: m.status).frame(width: 120, alignment: .leading)
                                    if let t = team.openTicket(of: m.name) {
                                        Button(t.key) { app.openTicket(t.key) }.buttonStyle(.borderless)
                                        Text(t.status == "blocked" ? "BLOCKED ON \(team.blockedBy(t).joined(separator: ", "))" : t.status)
                                            .font(Theme.small).foregroundStyle(.secondary)
                                    } else if !m.ticket.isEmpty { Text(m.ticket).foregroundStyle(.secondary) }
                                    Spacer()
                                }
                                .font(Theme.body).contentShape(Rectangle()).onTapGesture { app.openTerminal(m.id) }
                            }
                            let free = team.engineers.filter { $0.free && $0.lead == lead.name }.map(\.name)
                            Text(free.isEmpty ? "No free engineer" : "Free: \(free.joined(separator: ", "))").font(Theme.small).foregroundStyle(.secondary)
                        }
                    }
                }
                SectionHeader(title: "Between leads · last 24h")
                Card {
                    let leads = Set(team.allLeadNames)
                    let msgs = repo.snap.messages.filter { leads.contains($0.from) && leads.contains($0.to)
                        && (ISOTime.minutesSince($0.at, now: Date()) ?? 0) < 24 * 60 }
                    if msgs.isEmpty { Text("No messages between leads").foregroundStyle(.secondary) }
                    ForEach(msgs.reversed()) { m in
                        HStack(alignment: .firstTextBaseline) {
                            Text(localTime(m.at)).font(Theme.small).foregroundStyle(.tertiary).frame(width: 60, alignment: .leading)
                            Text("\(m.from) → \(m.to)").font(Theme.small.weight(.medium)).frame(width: 170, alignment: .leading)
                            Text(m.text).font(Theme.small)
                        }
                    }
                }
                SectionHeader(title: "No team", count: team.noTeam.count)
                Card(padding: 6) {
                    VStack(spacing: 0) { ForEach(team.noTeam) { SessionRow(repo: repo, s: $0, compact: true) } }
                }
            }.padding(18)
        }
    }
}
