import AgentFactoryCore
import AppKit
import SwiftUI

/// The agent map: one repo's whole team on a canvas. Each lead is a card wired to its engineers'
/// cards; messages between leads in the last day are dashed links; sessions with no lead sit in
/// their own group. Cards show live state, ticket, last action and the tail of the terminal.
/// Click a card for its live terminal, double-click for its session page, drag to rearrange.
struct MapView: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    @Local private var zoom: CGFloat = 1
    @Local private var pinch: CGFloat = 1
    @Local private var moved: [String: CGSize] = [:]
    @Local private var dragging: (String, CGSize)?
    @Local private var tails: [String: [String]] = [:]
    @Local private var loadedFor = ""
    @Local private var viewport: CGSize = .zero
    @Local private var fitted = false

    static let cardW: CGFloat = 270, cardH: CGFloat = 176, gapX: CGFloat = 36, gapY: CGFloat = 110, margin: CGFloat = 60

    struct Node: Identifiable { let s: TeamSession; let base: CGPoint; var id: String { s.id } }
    struct Group { let title: String; let lead: TeamSession?; let members: [TeamSession] }

    var groups: [Group] {
        let team = repo.team
        var g = team.leads.map { Group(title: $0.name, lead: $0, members: team.members(of: $0.name).filter { $0.status != .ended }) }
        let loose = team.noTeam
        if !loose.isEmpty { g.append(Group(title: "No team", lead: nil, members: loose)) }
        return g
    }

    /// Default layout: groups side by side, lead on top, its engineers below in rows of up to three.
    var layout: (nodes: [Node], labels: [(String, CGPoint)], size: CGSize) {
        var nodes: [Node] = [], labels: [(String, CGPoint)] = []
        var x = Self.margin
        var maxY: CGFloat = 0
        for g in groups {
            let cols = max(1, min(3, g.members.count))
            let width = CGFloat(cols) * Self.cardW + CGFloat(cols - 1) * Self.gapX
            let top = Self.margin + 26
            if let l = g.lead {
                nodes.append(Node(s: l, base: CGPoint(x: x + width / 2, y: top + Self.cardH / 2)))
            } else {
                labels.append((g.title, CGPoint(x: x, y: top - 22)))
            }
            let rowTop = g.lead == nil ? top : top + Self.cardH + Self.gapY
            for (i, m) in g.members.enumerated() {
                let c = i % cols, r = i / cols
                let p = CGPoint(x: x + CGFloat(c) * (Self.cardW + Self.gapX) + Self.cardW / 2,
                                y: rowTop + CGFloat(r) * (Self.cardH + 40) + Self.cardH / 2)
                nodes.append(Node(s: m, base: p))
                maxY = max(maxY, p.y + Self.cardH / 2)
            }
            maxY = max(maxY, top + Self.cardH)
            x += width + Self.gapX * 2.5
        }
        return (nodes, labels, CGSize(width: max(x, 600), height: maxY + Self.margin))
    }

    func position(_ n: Node) -> CGPoint {
        var off = moved[n.id] ?? .zero
        if let d = dragging, d.0 == n.id { off.width += d.1.width; off.height += d.1.height }
        return CGPoint(x: n.base.x + off.width, y: n.base.y + off.height)
    }

    var leadLinks: [(String, String, Int)] {
        let leads = Set(repo.team.allLeadNames)
        var count: [String: Int] = [:]
        for m in repo.snap.messages where leads.contains(m.from) && leads.contains(m.to) && m.from != m.to
            && (ISOTime.minutesSince(m.at, now: Date()) ?? 0) < 24 * 60 {
            count[[m.from, m.to].sorted().joined(separator: "|"), default: 0] += 1
        }
        return count.map { k, v in let p = k.components(separatedBy: "|"); return (p[0], p[1], v) }
    }

    var body: some View {
        let lay = layout
        let pos = Dictionary(uniqueKeysWithValues: lay.nodes.map { ($0.id, position($0)) })
        let byName = Dictionary(lay.nodes.map { ($0.s.name, $0.id) }, uniquingKeysWith: { a, _ in a })
        let scale = zoom * pinch
        VStack(spacing: 0) {
            header
            if lay.nodes.isEmpty {
                EmptyCard(title: "No agents running", message: "Start a lead to see the team here.",
                          action: ("Start session", { app.open(.start) }))
            } else {
                GeometryReader { g in Color.clear.onAppear { viewport = g.size; fitOnce(lay.size) }
                    .onChange(of: g.size) { viewport = g.size } }
                .frame(height: 0)
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        DotGrid().frame(width: lay.size.width, height: lay.size.height)
                        wires(lay.nodes, pos: pos, byName: byName)
                        ForEach(lay.labels, id: \.0) { t, p in
                            Text(t.uppercased()).font(Theme.small.weight(.semibold)).foregroundStyle(.secondary)
                                .position(x: p.x + 40, y: p.y)
                        }
                        ForEach(lay.nodes) { n in
                            AgentCard(repo: repo, s: n.s, tail: tails[n.s.name] ?? [],
                                      selected: app.selectedSession == n.id && app.rightPane == .terminal)
                                .frame(width: Self.cardW, height: Self.cardH)
                                .position(pos[n.id] ?? n.base)
                                .onTapGesture(count: 2) { app.openSession(n.id) }
                                .onTapGesture { app.openTerminal(n.id) }
                                .gesture(DragGesture(minimumDistance: 4)
                                    .onChanged { v in dragging = (n.id, CGSize(width: v.translation.width / scale, height: v.translation.height / scale)) }
                                    .onEnded { v in
                                        var o = moved[n.id] ?? .zero
                                        o.width += v.translation.width / scale; o.height += v.translation.height / scale
                                        moved[n.id] = o; dragging = nil; save()
                                    })
                        }
                    }
                    .frame(width: lay.size.width, height: lay.size.height)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: lay.size.width * scale, height: lay.size.height * scale, alignment: .topLeading)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
                .gesture(MagnifyGesture()
                    .onChanged { pinch = $0.magnification }
                    .onEnded { zoom = clamp(zoom * $0.magnification); pinch = 1 })
            }
        }
        .task(id: repo.root.path) { load(); await pollTails() }
    }

    var header: some View {
        let team = repo.team
        let working = team.live.filter { $0.status == .working }.count
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Agents").font(Theme.title)
                Text([plural(team.live.count, "agent"), "\(working) working",
                      team.needsYou.isEmpty ? nil : needYou(team.needsYou.count),
                      team.crashed.isEmpty ? nil : "\(team.crashed.count) crashed"].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.small).foregroundStyle(.secondary)
            }
            Spacer()
            Legend()
            HStack(spacing: 2) {
                Button { zoom = clamp(zoom - 0.1) } label: { Image(systemName: "minus") }.help("Zoom out")
                Button { zoom = 1 } label: { Text("\(Int((zoom * 100).rounded()))%").font(Theme.small).monospacedDigit().frame(width: 40) }.help("Actual size")
                Button { fit(layout.size) } label: { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }.help("Fit the whole team")
                Button { zoom = clamp(zoom + 0.1) } label: { Image(systemName: "plus") }.help("Zoom in")
            }.buttonStyle(.borderless)
            Button("Tidy up") { moved = [:]; save() }.help("Put every card back in its place")
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    func clamp(_ z: CGFloat) -> CGFloat { min(1.6, max(0.4, z)) }
    func fit(_ size: CGSize) {
        guard viewport.width > 0 else { return }
        zoom = min(1, max(0.7, (viewport.width - 20) / size.width))
    }
    func fitOnce(_ size: CGSize) { if !fitted { fitted = true; fit(size) } }

    @ViewBuilder
    func wires(_ nodes: [Node], pos: [String: CGPoint], byName: [String: String]) -> some View {
        let links = leadLinks
        let leadNames = Set(repo.team.allLeadNames)
        Canvas { ctx, _ in
            for n in nodes where !n.s.isLead && leadNames.contains(n.s.lead) {
                guard let lid = byName[n.s.lead], let a = pos[lid], let b = pos[n.id] else { continue }
                let from = CGPoint(x: a.x, y: a.y + Self.cardH / 2), to = CGPoint(x: b.x, y: b.y - Self.cardH / 2)
                var p = Path()
                p.move(to: from)
                let dy = max(40, (to.y - from.y) / 2)
                p.addCurve(to: to, control1: CGPoint(x: from.x, y: from.y + dy), control2: CGPoint(x: to.x, y: to.y - dy))
                let active = n.s.status == .working
                ctx.stroke(p, with: .color(active ? Theme.accent.opacity(0.85) : Color.secondary.opacity(0.35)),
                           style: StrokeStyle(lineWidth: active ? 2.2 : 1.5, lineCap: .round))
                for pt in [from, to] {
                    ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)),
                             with: .color(active ? Theme.accent : Color.secondary.opacity(0.6)))
                }
            }
            for (l1, l2, count) in links {
                guard let i1 = byName[l1], let i2 = byName[l2], let a = pos[i1], let b = pos[i2] else { continue }
                let from = CGPoint(x: a.x, y: a.y - Self.cardH / 2), to = CGPoint(x: b.x, y: b.y - Self.cardH / 2)
                let lift = min(70, abs(to.x - from.x) / 4 + 20)
                var p = Path()
                p.move(to: from)
                p.addCurve(to: to, control1: CGPoint(x: from.x, y: from.y - lift), control2: CGPoint(x: to.x, y: to.y - lift))
                ctx.stroke(p, with: .color(Color.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1.4, dash: [5, 4]))
                let mid = CGPoint(x: (from.x + to.x) / 2, y: min(from.y, to.y) - lift * 0.75)
                ctx.draw(Text("\(count) message\(count == 1 ? "" : "s")").font(Theme.small).foregroundColor(.secondary), at: mid)
            }
        }
        .allowsHitTesting(false)
    }

    // live tails: the last lines of each agent's pane, read off the main thread every 3 s
    func pollTails() async {
        while !Task.isCancelled {
            if let tmux = repo.tmux {
                let panes = repo.team.live.compactMap { s in repo.pane(for: s.name).map { (s.name, $0.paneId) } }
                let result = await Task.detached { () -> [String: [String]] in
                    var out: [String: [String]] = [:]
                    for (name, id) in panes {
                        let lines = tmux.capture(id, lines: 30, escapes: false).components(separatedBy: "\n")
                            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        out[name] = Array(lines.suffix(4))
                    }
                    return out
                }.value
                if result != tails { tails = result }
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    var defaultsKey: String { "map.positions." + repo.root.path }
    func load() {
        guard loadedFor != repo.root.path else { return }
        loadedFor = repo.root.path
        let raw = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [Double]] ?? [:]
        moved = raw.compactMapValues { $0.count == 2 ? CGSize(width: $0[0], height: $0[1]) : nil }
    }
    func save() {
        UserDefaults.standard.set(moved.mapValues { [Double($0.width), Double($0.height)] }, forKey: defaultsKey)
    }
}

extension SessionStatus {
    /// The map's status colour. "Needs you" keeps the accent, as everywhere else.
    var mapColor: Color {
        switch self {
        case .working: Color(red: 0.24, green: 0.72, blue: 0.45)
        case .needsYou, .waitingOnYou: Theme.accent
        case .crashed: Color(red: 0.92, green: 0.36, blue: 0.30)
        case .stale: .orange
        case .starting: .teal
        default: Color.secondary
        }
    }
}

struct AgentCard: View {
    let repo: RepoModel
    let s: TeamSession
    let tail: [String]
    let selected: Bool
    @Local private var hover = false
    @Local private var pulse = false

    var ticket: Ticket? { s.ticket.isEmpty ? nil : repo.snap.ticket(s.ticket) }
    var waiting: Bool { s.status.isWaiting }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle().fill(s.status.mapColor).frame(width: 9, height: 9)
                    .overlay(Circle().stroke(s.status.mapColor.opacity(0.35), lineWidth: s.status == .working ? 4 : 0).scaleEffect(pulse ? 1.6 : 1).opacity(pulse ? 0 : 1))
                Text(s.displayName).font(Theme.font(14, .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Text(s.isHuman ? "you" : s.role).font(Theme.font(10.5, .medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1.5).background(Theme.subtle, in: Capsule())
                if s.runtime == "codex" { RuntimeBadge(runtime: s.runtime) }
            }
            HStack(spacing: 5) {
                Text("\(s.status.glyph) \(s.status.word)").font(Theme.small.weight(waiting ? .semibold : .regular))
                    .foregroundStyle(waiting ? Theme.accent : .secondary)
                if let m = s.sinceMinutes { Text("· \(fmtAge(m))").font(Theme.small).foregroundStyle(.tertiary) }
            }
            Group {
                if let t = ticket {
                    (Text(t.key).font(Theme.small.weight(.semibold)) + Text("  \(t.title)").font(Theme.small))
                } else if !s.ticket.isEmpty {
                    Text(s.ticket).font(Theme.small.weight(.semibold))
                } else {
                    Text(s.isLead ? plural(repo.team.members(of: s.name).count, "engineer") : "No ticket").font(Theme.small).foregroundStyle(.secondary)
                }
            }.lineLimit(1)
            VStack(alignment: .leading, spacing: 1) {
                if tail.isEmpty {
                    Text(s.lastAction.isEmpty ? "–" : s.lastAction).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(tail.enumerated()), id: \.offset) { _, l in Text(l) }
                }
            }
            .font(Theme.monoFont(9.5)).foregroundStyle(Color(white: 0.82)).lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(11)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(selected ? Theme.accent : (waiting ? Theme.accent.opacity(0.8) : (s.status == .crashed ? s.status.mapColor.opacity(0.8) : Color.primary.opacity(hover ? 0.22 : 0.10))),
                        lineWidth: selected || waiting ? 2 : 1)
        )
        .shadow(color: .black.opacity(hover ? 0.28 : 0.16), radius: hover ? 10 : 5, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onHover { hover = $0; if $0 { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
        .help("Click for the live terminal · double-click for the session · drag to move")
        .onAppear {
            guard s.status == .working else { return }
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(s.displayName), \(s.status.word)\(s.ticket.isEmpty ? "" : ", \(s.ticket)")")
    }
}

struct Legend: View {
    var body: some View {
        HStack(spacing: 10) {
            ForEach([SessionStatus.working, .needsYou, .idle, .crashed], id: \.self) { s in
                HStack(spacing: 4) {
                    Circle().fill(s.mapColor).frame(width: 7, height: 7)
                    Text(s == .needsYou ? "needs you" : s.word).font(Theme.small).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// n8n-style dotted canvas.
struct DotGrid: View {
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 22
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = 0
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(Color.primary.opacity(0.13)))
                    x += step
                }
                y += step
            }
        }
        .allowsHitTesting(false)
    }
}
