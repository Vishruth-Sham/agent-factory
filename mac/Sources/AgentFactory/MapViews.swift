import AgentFactoryCore
import AppKit
import SwiftUI

/// The agent map: one repo's whole team on a dotted canvas. Each lead heads a dashed team lane with
/// its engineers below, wired with soft curves that light up and flow while an engineer works.
/// Messages between leads in the last day are dashed links with a count bubble. Sessions with no
/// lead sit in their own lane. Click a card for its live terminal, double-click for its session
/// page, drag to rearrange.
struct MapView: View {
    @Environment(AppModel.self) var app
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let repo: RepoModel
    @Local private var zoom: CGFloat = 1
    @Local private var pinch: CGFloat = 1
    @Local private var moved: [String: CGSize] = [:]
    @Local private var dragging: (String, CGSize)?
    @Local private var tails: [String: [String]] = [:]
    @Local private var loadedFor = ""
    @Local private var viewport: CGSize = .zero
    @Local private var fitted = false

    static let engW: CGFloat = 264, leadW: CGFloat = 312, gapX: CGFloat = 32, gapY: CGFloat = 88, margin: CGFloat = 56
    static let lanePad: CGFloat = 20, laneGap: CGFloat = 48

    struct Node: Identifiable {
        let s: TeamSession
        let base: CGPoint     // centre
        let size: CGSize
        var id: String { s.id }
    }
    struct Lane { let title: String; let rect: CGRect }
    struct Group { let title: String; let lead: TeamSession?; let members: [TeamSession] }

    var compact: Bool { zoom * pinch < 0.7 }

    func height(_ s: TeamSession) -> CGFloat {
        if s.isLead { return s.status.isWaiting ? 240 : 112 }
        return (compact ? 92 : 164) + (s.status.isWaiting ? (compact ? 58 : 62) : 0)
    }

    var groups: [Group] {
        let team = repo.team
        var g = team.leads.map { Group(title: $0.name, lead: $0, members: team.members(of: $0.name).filter { $0.status != .ended }) }
        let loose = team.noTeam
        if !loose.isEmpty { g.append(Group(title: "No team", lead: nil, members: loose)) }
        return g
    }

    /// Default layout: lanes side by side, lead on top, its engineers below in rows of up to three.
    var layout: (nodes: [Node], lanes: [Lane], size: CGSize) {
        var nodes: [Node] = [], lanes: [Lane] = []
        var x = Self.margin
        var maxY: CGFloat = 0
        let top = Self.margin + 40   // room for lead-to-lead links above the lanes
        for g in groups {
            let cols = max(1, min(3, g.members.count))
            let rowW = CGFloat(cols) * Self.engW + CGFloat(cols - 1) * Self.gapX
            let width = max(rowW, g.lead == nil ? 0 : Self.leadW)
            var y = top + Self.lanePad + 18
            if let l = g.lead {
                let h = height(l)
                nodes.append(Node(s: l, base: CGPoint(x: x + width / 2, y: y + h / 2), size: CGSize(width: Self.leadW, height: h)))
                y += h + Self.gapY
            }
            let rowX = x + (width - rowW) / 2
            var rowTop = y
            for row in stride(from: 0, to: g.members.count, by: cols) {
                let slice = g.members[row..<min(row + cols, g.members.count)]
                let rowH = slice.map(height).max() ?? 0
                for (c, m) in slice.enumerated() {
                    let h = height(m)
                    nodes.append(Node(s: m, base: CGPoint(x: rowX + CGFloat(c) * (Self.engW + Self.gapX) + Self.engW / 2, y: rowTop + h / 2),
                                      size: CGSize(width: Self.engW, height: h)))
                }
                rowTop += rowH + 32
            }
            let bottom = g.members.isEmpty ? y - Self.gapY : rowTop - 32
            lanes.append(Lane(title: g.lead == nil ? "No team" : "\(g.title)’s team",
                              rect: CGRect(x: x - Self.lanePad, y: top, width: width + Self.lanePad * 2, height: bottom - top + Self.lanePad)))
            maxY = max(maxY, bottom + Self.lanePad)
            x += width + Self.lanePad * 2 + Self.laneGap
        }
        return (nodes, lanes, CGSize(width: max(x - Self.laneGap + Self.margin - Self.lanePad, 600), height: maxY + Self.margin))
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

    var facts: String {
        let team = repo.team
        let working = team.live.filter { $0.status == .working }.count
        return [plural(team.live.count, "agent"), "\(working) working",
                team.needsYou.isEmpty ? nil : "\(team.needsYou.count) waiting for you",
                team.crashed.isEmpty ? nil : "\(team.crashed.count) crashed"].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        let lay = layout
        let pos = Dictionary(uniqueKeysWithValues: lay.nodes.map { ($0.id, position($0)) })
        let scale = zoom * pinch
        VStack(spacing: 0) {
            ScreenHeader(title: "Agents", subtitle: facts) { EmptyView() }.frame(height: 0).hidden()
            if lay.nodes.isEmpty {
                EmptyCard(title: "No agents running", message: "Start a lead to see its team here.",
                          action: ("Start session", { app.open(.start) }))
            } else {
                GeometryReader { g in
                    ScrollView([.horizontal, .vertical]) {
                        ZStack(alignment: .topLeading) {
                            DotGrid().frame(width: lay.size.width, height: lay.size.height)
                            ForEach(Array(lay.lanes.enumerated()), id: \.offset) { _, lane in LaneView(lane: lane) }
                            Edges(nodes: lay.nodes, pos: pos, links: leadLinks, leadNames: Set(repo.team.allLeadNames),
                                  animate: !reduceMotion && lay.nodes.contains { $0.s.status == .working })
                            ForEach(lay.nodes) { n in
                                AgentCard(repo: repo, s: n.s, tail: tails[n.s.name] ?? [], compact: compact,
                                          selected: app.selectedSession == n.id && app.rightPane == .terminal,
                                          dragging: dragging?.0 == n.id)
                                    .frame(width: n.size.width, height: n.size.height)
                                    .position(pos[n.id] ?? n.base)
                                    .onTapGesture(count: 2) { app.openSession(n.id) }
                                    .onTapGesture { withAnimation(.snappy(duration: 0.28)) { app.openTerminal(n.id) } }
                                    .gesture(DragGesture(minimumDistance: 4)
                                        .onChanged { v in dragging = (n.id, CGSize(width: v.translation.width / scale, height: v.translation.height / scale)) }
                                        .onEnded { v in
                                            var o = moved[n.id] ?? .zero
                                            o.width += v.translation.width / scale; o.height += v.translation.height / scale
                                            moved[n.id] = o; dragging = nil; save()
                                        })
                                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                            }
                        }
                        .frame(width: lay.size.width, height: lay.size.height)
                        .scaleEffect(scale, anchor: .topLeading)
                        .frame(width: lay.size.width * scale, height: lay.size.height * scale, alignment: .topLeading)
                        .animation(.smooth(duration: 0.3), value: lay.nodes.map { "\($0.id)\($0.s.status.label)" })
                    }
                    .background(Theme.canvas)
                    .onAppear { viewport = g.size; fitOnce(lay.size) }
                    .onChange(of: g.size) { viewport = g.size }
                }
                .overlay(alignment: .bottomLeading) { zoomPill(lay.size).padding(Space.l) }
                .overlay(alignment: .bottomTrailing) { Legend().padding(Space.l) }
                .gesture(MagnifyGesture()
                    .onChanged { pinch = $0.magnification }
                    .onEnded { zoom = clamp(zoom * $0.magnification); pinch = 1 })
            }
        }
        .task(id: repo.root.path) { load(); await pollTails() }
    }

    func zoomPill(_ size: CGSize) -> some View {
        HStack(spacing: 0) {
            Button { withAnimation(.smooth(duration: 0.25)) { zoom = clamp(zoom - 0.1) } } label: { Image(systemName: "minus") }
                .buttonStyle(.icon).help("Zoom out").accessibilityLabel("Zoom out")
            Button { withAnimation(.smooth(duration: 0.25)) { zoom = 1 } } label: {
                Text("\(Int((zoom * 100).rounded()))%").font(Theme.label).monospacedDigit().frame(width: 40)
            }.buttonStyle(.plain).help("Actual size")
            Button { withAnimation(.smooth(duration: 0.25)) { zoom = clamp(zoom + 0.1) } } label: { Image(systemName: "plus") }
                .buttonStyle(.icon).help("Zoom in").accessibilityLabel("Zoom in")
            Rectangle().fill(Theme.border).frame(width: 1, height: 16).padding(.horizontal, 2)
            Button { withAnimation(.smooth(duration: 0.45)) { fit(size) } } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(.icon).help("Fit the whole team").accessibilityLabel("Fit the whole team")
            Button { withAnimation(.smooth(duration: 0.45)) { moved = [:]; save() } } label: { Image(systemName: "rectangle.3.group") }
                .buttonStyle(.icon).help("Tidy up: put every card back in its place").accessibilityLabel("Tidy up: put every card back in its place")
        }
        .padding(2)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.borderStrong))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
    }

    func clamp(_ z: CGFloat) -> CGFloat { min(1.6, max(0.4, z)) }
    func fit(_ size: CGSize) {
        guard viewport.width > 0 else { return }
        zoom = clamp(min(1, (viewport.width - 24) / size.width, (viewport.height - 24) / size.height))
    }
    func fitOnce(_ size: CGSize) { if !fitted { fitted = true; zoom = max(0.7, min(1, (viewport.width - 24) / size.width, (viewport.height - 24) / size.height)) } }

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
                        out[name] = Array(lines.suffix(3))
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

/// A dashed team lane behind a lead's group, n8n style.
struct LaneView: View {
    let lane: MapView.Lane
    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Radius.lane, style: .continuous)
                .strokeBorder(Theme.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                .background(Theme.textPrimary.opacity(0.012), in: RoundedRectangle(cornerRadius: Radius.lane, style: .continuous))
            Text(lane.title).font(Theme.label).foregroundStyle(Theme.textTertiary).padding(Space.m)
        }
        .frame(width: lane.rect.width, height: lane.rect.height)
        .position(x: lane.rect.midX, y: lane.rect.midY)
        .allowsHitTesting(false)
    }
}

/// Lead → engineer curves with socket ports; flowing dashes while the engineer works; lead ↔ lead
/// message links routed above the lanes with a count bubble.
struct Edges: View {
    let nodes: [MapView.Node]
    let pos: [String: CGPoint]
    let links: [(String, String, Int)]
    let leadNames: Set<String>
    let animate: Bool
    var body: some View {
        if animate {
            TimelineView(.animation) { t in canvas(phase: CGFloat(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.8) / 0.8) * -10) }
        } else {
            canvas(phase: 0)
        }
    }

    func canvas(phase: CGFloat) -> some View {
        let byName = Dictionary(nodes.map { ($0.s.name, $0) }, uniquingKeysWith: { a, _ in a })
        return Canvas { ctx, _ in
            for n in nodes where !n.s.isLead && leadNames.contains(n.s.lead) {
                guard let l = byName[n.s.lead], let a = pos[l.id], let b = pos[n.id] else { continue }
                let from = CGPoint(x: a.x, y: a.y + l.size.height / 2), to = CGPoint(x: b.x, y: b.y - n.size.height / 2)
                var p = Path()
                p.move(to: from)
                let dy = max(30, (to.y - from.y) * 0.5)
                p.addCurve(to: to, control1: CGPoint(x: from.x, y: from.y + dy), control2: CGPoint(x: to.x, y: to.y - dy))
                let working = n.s.status == .working
                let colour = working ? Theme.accent.opacity(0.7) : Theme.textTertiary.opacity(0.5)
                ctx.stroke(p, with: .color(colour), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: working ? [4, 6] : [], dashPhase: phase))
                for pt in [from, to] {
                    let r = CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7)
                    ctx.fill(Path(ellipseIn: r), with: .color(Theme.surface1))
                    ctx.stroke(Path(ellipseIn: r), with: .color(working ? Theme.accent : Theme.textTertiary), lineWidth: 1.5)
                }
            }
            for (l1, l2, count) in links {
                guard let n1 = byName[l1], let n2 = byName[l2], let a = pos[n1.id], let b = pos[n2.id] else { continue }
                let from = CGPoint(x: a.x, y: a.y - n1.size.height / 2), to = CGPoint(x: b.x, y: b.y - n2.size.height / 2)
                let lift: CGFloat = 64
                let top = min(from.y, to.y) - lift
                var p = Path()
                p.move(to: from)
                p.addCurve(to: to, control1: CGPoint(x: from.x, y: top), control2: CGPoint(x: to.x, y: top))
                ctx.stroke(p, with: .color(Theme.textTertiary), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                let mid = CGPoint(x: (from.x + to.x) / 2, y: top + lift * 0.25)
                let label = ctx.resolve(Text("\(count) message\(count == 1 ? "" : "s")").font(Theme.micro).foregroundColor(Theme.textSecondary))
                let sz = label.measure(in: CGSize(width: 200, height: 40))
                let bubble = CGRect(x: mid.x - sz.width / 2 - 7, y: mid.y - sz.height / 2 - 3, width: sz.width + 14, height: sz.height + 6)
                ctx.fill(Path(roundedRect: bubble, cornerRadius: 8), with: .color(Theme.surface2))
                ctx.stroke(Path(roundedRect: bubble, cornerRadius: 8), with: .color(Theme.border), lineWidth: 1)
                ctx.draw(label, at: mid)
            }
        }
        .allowsHitTesting(false)
    }
}

struct AgentCard: View {
    @Environment(AppModel.self) var app
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let repo: RepoModel
    let s: TeamSession
    let tail: [String]
    var compact = false
    let selected: Bool
    var dragging = false
    @Local private var hover = false
    @Local private var bump = false

    var ticket: Ticket? { s.ticket.isEmpty ? nil : repo.snap.ticket(s.ticket) }
    var waiting: Bool { s.status.isWaiting }
    var crashed: Bool { s.status == .crashed }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                StatusDot(status: s.status, size: 8)
                if s.isLead { Text("Lead").font(Theme.micro).foregroundStyle(Theme.textTertiary) }
                Text(s.displayName).font(Theme.headline).tracking(-0.1).lineLimit(1)
                Spacer(minLength: 4)
                if !s.isLead && !s.isHuman { Text(s.role).font(Theme.micro).foregroundStyle(Theme.textTertiary).lineLimit(1) }
                if s.runtime == "codex" { RuntimeBadge(runtime: s.runtime) }
            }
            HStack(spacing: 4) {
                Text(s.status.label).font(Theme.caption.weight(s.status.tintsWord ? .medium : .regular))
                    .foregroundStyle(waiting ? Theme.accentText : (s.status.tintsWord ? s.status.color : Theme.textSecondary))
                if let m = s.sinceMinutes { Text("· \(fmtAge(m))").font(Theme.caption).foregroundStyle(Theme.textTertiary).monospacedDigit() }
            }
            if s.isLead {
                let team = repo.team.members(of: s.name).filter { $0.status != .ended }
                Text("\(plural(team.count, "engineer")) · \(team.filter { $0.status == .working }.count) working")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary).monospacedDigit()
            } else {
                HStack(spacing: 6) {
                    if let t = ticket {
                        TicketKey(key: t.key)
                        if !compact { Text(t.title).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1) }
                    } else if !s.ticket.isEmpty {
                        TicketKey(key: s.ticket)
                    } else {
                        Text("No ticket").font(Theme.caption).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            // While waiting, the AnswerBar below shows the command asked about (the tail would show the
            // prompt's options and key hints instead).
            if !compact && !s.isLead && !waiting { tailView }
            if waiting {
                AnswerBar(repo: repo, s: s) {
                    if s.isLead {
                        if repo.team.isLandAsk(s) {
                            Button { review() } label: { Image(systemName: "checklist") }.buttonStyle(.icon).help("Review the landing").accessibilityLabel("Review the landing")
                        }
                        Button { app.openTerminal(s.id) } label: { Image(systemName: "terminal") }.buttonStyle(.icon).help("Open terminal").accessibilityLabel("Open terminal")
                    }
                }
            }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .surface(radius: Radius.node, raised: true)
        .overlay(
            RoundedRectangle(cornerRadius: Radius.node, style: .continuous)
                .strokeBorder(waiting ? Theme.accent : (crashed ? Theme.danger.opacity(0.5) : (hover ? Theme.borderStrong : .clear)),
                              lineWidth: waiting ? 1.5 : 1)
        )
        .overlay(alignment: .topLeading) {
            if waiting {
                Text("Waiting for you").font(Theme.micro).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: Radius.pill, style: .continuous))
                    .offset(x: Space.m, y: -9)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay {   // selection: an outset focus ring, not a border change
            if selected {
                RoundedRectangle(cornerRadius: Radius.node + 3, style: .continuous)
                    .strokeBorder(Theme.accent, lineWidth: 2).padding(-4)
            }
        }
        .shadow(color: .black.opacity(dragging ? 0.35 : (hover ? 0.18 : 0)), radius: dragging ? 24 : 16, y: dragging ? 10 : 4)
        .scaleEffect(dragging ? 1.02 : (bump ? 1.03 : 1))
        .offset(y: hover && !dragging ? -1 : 0)
        .animation(.easeOut(duration: 0.12), value: hover)
        .animation(.interactiveSpring(response: 0.25), value: dragging)
        .contentShape(RoundedRectangle(cornerRadius: Radius.node, style: .continuous))
        .onHover { hover = $0 }
        .onChange(of: waiting) { _, now in
            guard now, !reduceMotion else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { bump = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { bump = false } }
        }
        .help("Click for the live terminal · double-click for the session · drag to move")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(s.displayName), \(s.status.label)\(s.ticket.isEmpty ? "" : ", \(s.ticket)")")
    }

    var tailView: some View {
        VStack(alignment: .leading, spacing: 1) {
            let lines = tail.isEmpty ? [s.lastAction.isEmpty ? "–" : s.lastAction] : tail
            ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                Text(l).foregroundStyle(i == lines.count - 1 ? Color(white: 0.92) : Color(white: 0.62))
            }
        }
        .font(Theme.monoSmall).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(Space.s)
        .background(Theme.terminalBg, in: RoundedRectangle(cornerRadius: Radius.tail, style: .continuous))
        .overlay {
            if crashed { RoundedRectangle(cornerRadius: Radius.tail, style: .continuous).fill(Theme.danger.opacity(0.06)) }
        }
        .mask(LinearGradient(stops: [.init(color: .black.opacity(0.4), location: 0), .init(color: .black, location: 0.12)], startPoint: .top, endPoint: .bottom))
    }

    func review() {
        if repo.team.isLandAsk(s), let key = repo.team.askedTicket(s, paneText: app.preview(s.name, in: repo)) {
            app.openLand(key)
        }
        app.openTerminal(s.id)
    }
}

struct Legend: View {
    var body: some View {
        HStack(spacing: Space.m) {
            ForEach([SessionStatus.working, .needsYou, .idle, .crashed], id: \.self) { s in
                HStack(spacing: 5) {
                    StatusDot(status: s, size: 7)
                    Text(s.label).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .padding(.horizontal, Space.m).frame(height: 32)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.borderStrong))
    }
}

/// Dotted canvas: 1.2pt dots every 20pt.
struct DotGrid: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 20
            let dot = Color.primary.opacity(scheme == .dark ? 0.07 : 0.10)
            var path = Path()
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = 0
                while x < size.width {
                    path.addEllipse(in: CGRect(x: x, y: y, width: 1.2, height: 1.2))
                    x += step
                }
                y += step
            }
            ctx.fill(path, with: .color(dot))
        }
        .allowsHitTesting(false)
    }
}
