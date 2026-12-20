import AgentFactoryCore
import AppKit
import SwiftUI

struct StartSessionView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    @Local private var o = HarnessCommand.StartOptions()
    @Local private var explicitRole = ""
    @Local private var stage: String?

    var inferred: String { repo.snap.roles.inferRole(o.name) }
    /// Why the name can't be used, or nil. The same rule as `af agent start` (check_name): the name
    /// becomes a folder, a branch, file names and tmux fields.
    var nameProblem: String? {
        guard !o.name.isEmpty else { return nil }
        if ["dashboard", "needs-me", "human"].contains(o.name) { return "“\(o.name)” is reserved." }
        if o.name.count > 40 { return "At most 40 characters." }
        if !o.name.matches("^[a-z0-9][a-z0-9-]*$") {
            return "Use lowercase letters, digits and dashes, starting with a letter or digit (e.g. eng-cart)."
        }
        return nil
    }
    var role: String { inferred.isEmpty ? explicitRole : inferred }
    var running: Bool { repo.pane(for: o.name).map { !$0.dead } ?? false }
    var codexPath: String? { LoginEnvironment.which("codex", env: repo.env) }

    func suggestions() -> [String] {
        let base = o.name.replacingOccurrences(of: "-?\\d+$", with: "", options: .regularExpression)
        return (2...20).map { "\(base)\($0)" }.filter { repo.team.byName[$0] == nil && repo.pane(for: $0) == nil }.prefix(2).map { $0 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: "Start session", subtitle: "Runs agent start in the team’s tmux") { EmptyView() }
                Form {
                    TextField("Name", text: $o.name, prompt: Text("lead-web, eng-cart, qa …"))
                    if let nameProblem { Text(nameProblem).font(Theme.small).foregroundStyle(.orange) }
                    if !o.name.isEmpty, nameProblem == nil {
                        if inferred.isEmpty {
                            Picker("Role", selection: $explicitRole) {
                                Text("pick a role").tag("")
                                ForEach(repo.snap.roles.byRole.keys.sorted(), id: \.self) { Text($0).tag($0) }
                            }
                            Text("Can’t infer a role from “\(o.name)”: name it <role> or <role>-<area>, or pick one.").font(Theme.small).foregroundStyle(.orange)
                        } else {
                            LabeledContent("Role", value: inferred)
                        }
                        if running {
                            HStack {
                                Text("\(o.name) is already running.").foregroundStyle(.orange)
                                RunButton(title: "Resume") { await repo.run(.agentResume(o.name)) }
                                ForEach(suggestions(), id: \.self) { n in Button(n) { o.name = n } }
                            }
                        }
                    }
                    if role != "lead" {
                        Picker("Lead", selection: $o.lead) {
                            Text("none").tag("")
                            ForEach(repo.team.allLeadNames, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Picker("Ticket", selection: $o.ticket) {
                        Text("none").tag("")
                        ForEach(repo.snap.tickets.filter { !["done", "wontfix"].contains($0.status) && $0.type != "epic" }) { t in
                            Text("\(t.key) \(t.title)").tag(t.key)
                        }
                    }
                    HStack {
                        TextField("Model", text: $o.model, prompt: Text(defaults?.model ?? "default"))
                        Picker("Effort", selection: $o.effort) {
                            Text("default (\(defaults?.effort ?? "-"))").tag("")
                            ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { Text($0).tag($0) }
                        }
                    }
                    HStack(spacing: 6) {
                        ForEach([("opus", "high"), ("sonnet", "medium"), ("haiku", "low")], id: \.0) { m, e in
                            Button("\(m)·\(e)") { o.model = m; o.effort = e }.buttonStyle(.ghost).controlSize(.small)
                        }
                    }
                    if repo.snap.roles.hasRuntimeColumn {
                        Picker("Runtime", selection: $o.runtime) {
                            Text("default (\(defaults?.runtime ?? "claude"))").tag("")
                            Text("Claude").tag("claude")
                            Text("Codex").tag("codex").disabled(codexPath == nil)
                        }
                        if codexPath == nil { Text("Codex isn’t on your PATH.").font(Theme.small).foregroundStyle(.secondary) }
                        if (o.runtime == "codex" || (o.runtime.isEmpty && defaults?.runtime == "codex")), codexTrusted == false {
                            Text("Codex doesn’t trust this repo yet: its hooks (guards, notes, messages) won’t load. Open codex in the repo once and say yes.")
                                .font(Theme.small).foregroundStyle(.orange)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("First message (optional, up to 2,000 characters; longer instructions belong in the ticket)").font(Theme.small)
                        TextEditor(text: $o.prompt).frame(height: 80).font(Theme.body)
                        Text("\(o.prompt.count)/2000").font(Theme.small).foregroundStyle(o.prompt.count > 2000 ? .orange : .secondary)
                    }
                }
                if role == "lead" { Text("A new lead sees the other leads in its banner.").font(Theme.small).foregroundStyle(.secondary) }
                if let stage { Text(stage).font(Theme.small).foregroundStyle(.secondary) }
                HStack {
                    Spacer()
                    RunButton(title: "Start in tmux", prominent: true) { await start() }
                        .disabled(o.name.isEmpty || nameProblem != nil || role.isEmpty || running || o.prompt.count > 2000)
                }
            }
            .padding(18).frame(maxWidth: 720, alignment: .leading)
        }
        .onAppear(perform: applyPreset)
        .onChange(of: app.startPreset?.id) { applyPreset() }
        .onChange(of: o.ticket) { if o.lead.isEmpty, let t = repo.snap.ticket(o.ticket) { o.lead = t.lead } }
    }

    var defaults: RoleDefaults? { repo.snap.roles.byRole[role] }

    var codexTrusted: Bool? {
        let home = repo.env["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex")
        guard let text = try? String(contentsOf: home.appendingPathComponent("config.toml"), encoding: .utf8) else { return nil }
        let p = NSRegularExpression.escapedPattern(for: repo.root.path)
        guard let r = text.range(of: "\\[projects\\.\"\(p)\"\\][^\\[]*trust_level\\s*=\\s*\"(\\w+)\"", options: .regularExpression) else { return false }
        return text[r].contains("\"trusted\"")
    }

    func applyPreset() {
        guard let p = app.startPreset else { return }
        app.startPreset = nil
        o = HarnessCommand.StartOptions()
        o.name = p.name; o.lead = p.lead; o.ticket = p.ticket
        if p.name.isEmpty {
            let base = p.role == "engineer" ? "eng-" : p.role
            o.name = p.role == "engineer" ? base : (repo.team.byName[base] == nil ? base : "\(base)-2")
        }
        explicitRole = p.role
    }

    func start() async {
        var c = o
        if inferred.isEmpty { c.role = explicitRole }
        stage = "Starting \(c.name)…"
        let r = await repo.run(.agentStart(c))
        guard r.ok else { stage = "Start failed: \(r.err.isEmpty ? r.out : r.err)"; return }
        stage = "Started. Watching \(c.name)…"
        app.openTerminal(c.name)
    }
}

/// ⌘K: tickets, sessions, notes; @ jumps to an agent, a key prefix to a ticket.
struct SearchSheet: View {
    @Environment(AppModel.self) var app
    @Environment(\.dismiss) var dismiss
    let repo: RepoModel
    @Local private var q = ""

    struct Hit: Identifiable { let id: String; let label: String; let detail: String; let go: () -> Void }

    var hits: [Hit] {
        let s = q.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return [] }
        var out: [Hit] = []
        let agentQ = s.hasPrefix("@") ? String(s.dropFirst()) : s
        for x in repo.team.sessions where !x.isHuman && (agentQ.isEmpty || x.name.localizedCaseInsensitiveContains(agentQ)) {
            out.append(Hit(id: "s" + x.id, label: "@\(x.name)", detail: "\(x.role) · \(x.status.label)", go: { app.openTerminal(x.id) }))
        }
        if !s.hasPrefix("@") {
            for t in repo.snap.tickets where t.key.localizedCaseInsensitiveContains(s) || t.title.localizedCaseInsensitiveContains(s) {
                out.append(Hit(id: "t" + t.key, label: t.key, detail: "\(t.status) · \(t.title)", go: { app.open(.board); app.openTicket(t.key) }))
            }
            for n in repo.snap.notes where n.text.localizedCaseInsensitiveContains(s) {
                out.append(Hit(id: "n" + n.id, label: "note · \(n.who)", detail: n.text, go: { app.open(.notes) }))
            }
        }
        return Array(out.prefix(30))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search tickets, sessions, notes — @ for an agent, \(repo.snap.config.ticketPrefix)- for a ticket", text: $q)
                .textFieldStyle(.roundedBorder).font(Theme.body)
                .onSubmit { if let h = hits.first { h.go(); dismiss() } }
            List(hits) { h in
                Button { h.go(); dismiss() } label: {
                    HStack { Text(h.label).font(Theme.body.weight(.medium)); Text(h.detail).font(Theme.small).foregroundStyle(.secondary).lineLimit(1) }
                }.buttonStyle(.plain)
            }.frame(height: 320)
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(14).frame(width: 600)
    }
}

struct ActivityView: View {
    @Environment(AppModel.self) var app
    var body: some View {
        List(app.activity) { e in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(e.started.formatted(date: .omitted, time: .standard)).font(Theme.small).foregroundStyle(.tertiary)
                    Text(e.repo).font(Theme.small).foregroundStyle(.secondary)
                    Text(e.command).font(Theme.mono).textSelection(.enabled)
                    Spacer()
                    if let r = e.result { Text("exit \(r.code)").font(Theme.small).foregroundStyle(r.ok ? Color.secondary : Color.orange) }
                    else { ProgressView().controlSize(.small) }
                }
                if let r = e.result, !(r.out + r.err).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text((r.out + r.err).trimmingCharacters(in: .whitespacesAndNewlines)).font(Theme.monoSmall)
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .overlay { if app.activity.isEmpty { Text("The app hasn’t run any commands yet.").foregroundStyle(.secondary) } }
        .frame(minWidth: 640, minHeight: 360)
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) var app
    @Local private var away = 10
    @Local private var health = ""

    var body: some View {
        @Bindable var prefs = app.prefs
        TabView {
            Form {
                Section("Repos") {
                    ForEach(app.repos) { r in
                        HStack { Text(r.root.path).font(Theme.small); Spacer(); Button("Remove") { app.removeRepo(r) } }
                    }
                    Button("Add Repo…") { OpenRepo.run(app) }
                }
                Section("Notifications") {
                    ForEach(Prefs.notifyKinds, id: \.self) { k in
                        Toggle(k, isOn: Binding(get: { prefs.notify[k] ?? false }, set: { prefs.notify[k] = $0 }))
                    }
                }
                Section("General") {
                    Toggle("Show menu bar icon", isOn: $prefs.showMenuBar)
                    Toggle("Show Overview, Teams and Assign in the sidebar", isOn: $prefs.classicScreens)
                    LabeledContent("Terminal font size") {
                        Stepper("\(Int(prefs.terminalFontSize)) pt", value: $prefs.terminalFontSize, in: 9...20)
                    }
                    LabeledContent("Type returns to Watch after") {
                        Stepper("\(prefs.typeAutoReturnMinutes) min", value: $prefs.typeAutoReturnMinutes, in: 1...60)
                    }
                }
            }.formStyle(.grouped).tabItem { Text("App") }.padding()

            Form {
                if app.repo == nil {
                    Section {
                        Text("No repo is open. Open one to see its settings.").foregroundStyle(.secondary)
                        Button("Open Repo…") { OpenRepo.run(app) }
                    }
                }
                if let r = app.repo {
                    Section("Away threshold (agentops/away-minutes, this Mac only, shared with the CLI)") {
                        Stepper("\(plural(away, "minute")) before a wait turns into “needs you”", value: $away, in: 1...240)
                        Button("Save") { r.setAwayMinutes(away) }
                    }
                    Section("Project files (read-only here)") {
                        ForEach(["agentops/config", "agentops/roles.tsv", "agentops/ownership.tsv"], id: \.self) { f in
                            HStack { Text(f).font(Theme.mono); Spacer(); Button("Edit in editor") { NSWorkspace.shared.open(r.root.appendingPathComponent(f)) } }
                        }
                        Text((try? String(contentsOf: r.root.appendingPathComponent("agentops/config"), encoding: .utf8)) ?? "")
                            .font(Theme.monoSmall).textSelection(.enabled)
                    }
                    Section("Health") {
                        HStack {
                            Button("Transcripts check") { Task { let x = await r.run(.transcriptsCheck()); health = x.out + x.err } }
                            Button("Who did what") { Task { let x = await r.run(.who()); health = x.out + x.err } }
                        }
                        if !health.isEmpty { ScrollView { Text(health).font(Theme.monoSmall).textSelection(.enabled) }.frame(height: 160) }
                    }
                }
            }
            .tabItem { Text("This repo") }.padding()
            .onAppear { away = app.repo?.snap.awayMinutes ?? 10 }
        }
        .frame(width: 620, height: 520)
    }
}

struct MenuBarLabel: View {
    let count: Int
    let crashed: Bool
    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: count > 0 ? "building.2.fill" : "building.2")
            if count > 0 { Text("\(count)") }
            if crashed { Text("✕") }
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) var app
    @Environment(\.openWindow) var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(app.repos) { r in
                if app.repos.count > 1 { Text(r.name).font(Theme.small.weight(.semibold)).foregroundStyle(.secondary) }
                let needs = r.team.needsYou
                Text(needs.isEmpty ? "✓ Nothing needs you" : "Needs you").font(Theme.h2)
                ForEach(needs) { s in
                    Button {
                        app.selectedRepoID = r.id
                        app.openTerminal(s.id)
                        bringUp()
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack { Text(s.displayName).font(Theme.body.weight(.medium)); Text(fmtAge(s.sinceMinutes)).font(Theme.small).foregroundStyle(.secondary) }
                            Text(s.lastAction).font(Theme.small).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.buttonStyle(.plain)
                }
                Divider()
                ForEach(r.team.leads) { l in
                    let m = r.team.members(of: l.name)
                    let blocked = m.compactMap { r.team.openTicket(of: $0.name) }.filter { $0.status == "blocked" }.count
                    Text("\(l.name) · \(plural(m.count, "engineer"))\(blocked > 0 ? " · \(blocked) blocked" : "")").font(Theme.small)
                }
                ForEach(r.team.sessions.filter { $0.status == .crashed || { if case .stale = $0.status { return true }; return false }($0) }) { s in
                    HStack {
                        Text("\(s.displayName) · \(s.status.label)").font(Theme.small)
                        Spacer()
                        Button("Resume") { Task { await r.run(.agentResume(s.name)) } }.controlSize(.small)
                    }
                }
            }
            Divider()
            Button("Open Agent Factory") { bringUp() }
            Button("Start session…") { app.open(.start); bringUp() }
            if let r = app.repo {
                Button("Bring team up") { Task { await r.run(.agentUp()) } }
                Button("Checkpoint and park") { Task { await r.run(.agentDown(checkpoint: true)) } }
            }
            SettingsLink { Text("Settings…") }
            Button("Quit (agents keep running)") { NSApp.terminate(nil) }
        }
        .buttonStyle(.plain)
        .padding(12).frame(width: 320)
    }

    func bringUp() {
        NSApp.activate(ignoringOtherApps: true)
        if !NSApp.windows.contains(where: { $0.isVisible && $0.title.contains("Agent Factory") }) { openWindow(id: "main") }
    }
}
