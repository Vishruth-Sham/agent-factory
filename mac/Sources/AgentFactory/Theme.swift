import AgentFactoryCore
import AppKit
import SwiftUI

/// The look: layered dark-first surfaces, hairline borders, one accent (#5E6AD2) used only for
/// "waiting for you" and primary actions, drawn status dots, Inter + JetBrains Mono. Tokens follow the
/// redesign proposal (type scale, 4pt spacing grid, nested radii).
enum Theme {
    static let accent = Color.dyn(0x5E6AD2, 0x5E6AD2)
    static let accentText = Color.dyn(0x8D95EC, 0x4F5AC4)
    static let accentSoft = Color(nsColor: NSColor(name: nil) { a in
        NSColor(srgbRed: 0x5E / 255, green: 0x6A / 255, blue: 0xD2 / 255, alpha: a.isDark ? 0.16 : 0.10) })

    static let bg = Color.dyn(0x0F1011, 0xFBFBFC)
    static let canvas = Color.dyn(0x0C0D0E, 0xF5F6F8)
    static let surface1 = Color.dyn(0x17181A, 0xFFFFFF)
    static let surface2 = Color.dyn(0x1E1F22, 0xF4F5F7)
    static let surface3 = Color.dyn(0x26272B, 0xECEDF0)
    static let border = Color(nsColor: NSColor(name: nil) { a in a.isDark ? .white.withAlphaComponent(0.07) : .black.withAlphaComponent(0.08) })
    static let borderStrong = Color(nsColor: NSColor(name: nil) { a in a.isDark ? .white.withAlphaComponent(0.13) : .black.withAlphaComponent(0.14) })
    static let textPrimary = Color.dyn(0xEDEDEF, 0x1B1C1F)
    static let textSecondary = Color.dyn(0xA0A1A7, 0x5F6168)
    static let textTertiary = Color.dyn(0x6B6C72, 0x8A8C93)
    static let terminalBg = Color.dyn(0x0B0C0D, 0x111214)
    static let danger = Color.dyn(0xEB5757, 0xEB5757)
    // kept for older call sites
    static let surface = surface1
    static let subtle = surface2

    /// Registers the bundled Inter and JetBrains Mono (Contents/Resources/Fonts, or mac/Resources/Fonts
    /// when run from the source tree) for this process only. Falls back to the system fonts.
    static func registerFonts() {
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.appendingPathComponent("Fonts")) }
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/Fonts").standardized
        dirs.append(src)
        for dir in dirs {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            let fonts = files.filter { $0.pathExtension == "ttf" || $0.pathExtension == "otf" }
            if fonts.isEmpty { continue }
            for f in fonts { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
            break
        }
    }
    private static let inter = NSFont(name: "Inter-Regular", size: 13) != nil || NSFont(name: "Inter", size: 13) != nil
    private static let hasDisplay = NSFont(name: "InterDisplay-SemiBold", size: 13) != nil
    private static let jetbrains = NSFont(name: "JetBrainsMono-Regular", size: 12) != nil

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        // never heavier than semibold
        let w: Font.Weight = (weight == .bold || weight == .heavy || weight == .black) ? .semibold : weight
        guard inter else { return .system(size: size, weight: w) }
        return Font.custom("Inter", size: size).weight(w)
    }
    static func displayFont(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        guard hasDisplay else { return font(size, weight) }
        return Font.custom("InterDisplay-SemiBold", size: size)
    }
    static func monoFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        guard jetbrains else { return .system(size: size, weight: weight, design: .monospaced) }
        return Font.custom("JetBrains Mono", size: size).weight(weight)
    }
    /// The terminal's font (SwiftTerm takes an NSFont).
    static func terminalFont(_ size: CGFloat = 12.5) -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    // type scale
    static let display = displayFont(24)
    static let titleFont = displayFont(18)
    static let headline = font(14, .semibold)
    static let bodyFont = font(13)
    static let label = font(12, .medium)
    static let caption = font(11.5)
    static let micro = font(10.5, .medium)
    static let monoMicro = monoFont(10.5, .medium)
    // older names, mapped onto the scale
    static let body = bodyFont
    static let small = caption
    static let title = titleFont
    static let h2 = headline
    static let mono = monoFont(12)
    static let monoSmall = monoFont(10.5)
}

/// 4pt grid, six steps.
enum Space {
    static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32
}
enum Radius {
    static let pill: CGFloat = 4, control: CGFloat = 7, tail: CGFloat = 8, card: CGFloat = 10, node: CGFloat = 12, lane: CGFloat = 16
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension Color {
    /// A colour with a dark and a light value.
    static func dyn(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let hex = a.isDark ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// surface1 with a hairline, a faint top highlight in dark mode, and an optional lift.
struct Surface: ViewModifier {
    var radius: CGFloat = Radius.card
    var raised = false
    var fill: Color = Theme.surface1
    @Environment(\.colorScheme) var scheme
    func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.border))
            .overlay {
                if scheme == .dark {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.05), .clear], startPoint: .top, endPoint: .center))
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: .black.opacity(raised ? (scheme == .dark ? 0.40 : 0.08) : 0), radius: raised ? 12 : 0, y: raised ? 4 : 0)
    }
}
extension View {
    func surface(radius: CGFloat = Radius.card, raised: Bool = false, fill: Color = Theme.surface1) -> some View {
        modifier(Surface(radius: radius, raised: raised, fill: fill))
    }
}

// MARK: buttons

struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PrimaryBody(configuration: configuration) }
    struct PrimaryBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) var enabled
        @Local private var hover = false
        var body: some View {
            configuration.label
                .font(Theme.label).foregroundStyle(.white)
                .padding(.horizontal, Space.m).frame(height: 28)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(.white.opacity(hover && enabled ? 0.06 : 0)))
                .opacity(enabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: hover)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
        }
    }
}

struct GhostButton: ButtonStyle {
    var danger = false
    func makeBody(configuration: Configuration) -> some View { GhostBody(configuration: configuration, danger: danger) }
    struct GhostBody: View {
        let configuration: Configuration
        let danger: Bool
        @Environment(\.isEnabled) var enabled
        @Local private var hover = false
        var body: some View {
            configuration.label
                .font(Theme.label).foregroundStyle(danger ? Theme.danger : Theme.textPrimary)
                .padding(.horizontal, danger ? Space.m : 10).frame(height: 28)
                .background((configuration.isPressed ? (danger ? Theme.danger.opacity(0.16) : Theme.surface3) : (hover && enabled ? (danger ? Theme.danger.opacity(0.10) : Theme.surface2) : Color.clear)),
                            in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(danger ? Theme.danger.opacity(0.4) : Theme.borderStrong))
                .opacity(enabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(.easeOut(duration: 0.12), value: hover)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
        }
    }
}

struct IconButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { IconBody(configuration: configuration) }
    struct IconBody: View {
        let configuration: Configuration
        @Local private var hover = false
        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(hover ? Theme.textPrimary : Theme.textSecondary)
                .frame(minWidth: 28, minHeight: 28)
                .background(configuration.isPressed ? Theme.surface3 : (hover ? Theme.surface2 : .clear),
                            in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.12), value: hover)
                .onHover { hover = $0 }
        }
    }
}

extension ButtonStyle where Self == PrimaryButton { static var primary: PrimaryButton { PrimaryButton() } }
extension ButtonStyle where Self == GhostButton {
    static var ghost: GhostButton { GhostButton() }
    static var dangerGhost: GhostButton { GhostButton(danger: true) }
}
extension ButtonStyle where Self == IconButton { static var icon: IconButton { IconButton() } }

// MARK: status

extension SessionStatus {
    /// Short, human status words.
    var label: String {
        switch self {
        case .starting: "Starting"
        case .working: "Working"
        case .waitingOnYou, .needsYou: "Waiting for you"
        case .idle: "Idle"
        case .ended: "Done"
        case .crashed: "Crashed"
        case .stale(let m): "Quiet \(fmtAge(m))"
        case .unknown: "Unknown"
        }
    }
    var color: Color {
        switch self {
        case .working: Color.dyn(0x4CB782, 0x3A9E6C)
        case .waitingOnYou, .needsYou: Theme.accent
        case .starting: Color.dyn(0x26B5CE, 0x1C9AB0)
        case .stale: Color.dyn(0xF2994A, 0xD9822F)
        case .crashed: Theme.danger
        case .ended: Theme.textTertiary
        default: Theme.textTertiary
        }
    }
    /// Words drawn in the status colour; the rest stay secondary.
    var tintsWord: Bool { self == .working || isWaiting || self == .crashed }
}

/// A drawn status dot: solid, hollow ring for idle, ring with a check for done, pulse for working.
struct StatusDot: View {
    let status: SessionStatus
    var size: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Local private var pulse = false
    var body: some View {
        ZStack {
            switch status {
            case .idle, .unknown:
                Circle().strokeBorder(status.color, lineWidth: 1.5)
            case .ended:
                Circle().strokeBorder(status.color, lineWidth: 1.2)
                Image(systemName: "checkmark").font(.system(size: size * 0.55, weight: .bold)).foregroundStyle(status.color)
            case .starting:
                Circle().trim(from: 0, to: 0.6).stroke(status.color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .rotationEffect(.degrees(pulse ? 360 : 0))
            default:
                Circle().fill(status.color)
                if status == .working && !reduceMotion {
                    Circle().stroke(status.color.opacity(0.45), lineWidth: 1.5)
                        .scaleEffect(pulse ? 2.2 : 1).opacity(pulse ? 0 : 1)
                }
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            guard !reduceMotion, status == .working || status == .starting else { return }
            withAnimation(status == .starting ? .linear(duration: 1).repeatForever(autoreverses: false)
                                              : .easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true }
        }
        .animation(.smooth(duration: 0.3), value: status)
        .accessibilityHidden(true)
    }
}

/// Status dot plus word: the colour is never the only signal.
struct StatusChip: View {
    let status: SessionStatus
    var body: some View {
        HStack(spacing: 6) {
            StatusDot(status: status, size: 7)
            Text(status.label).font(Theme.caption.weight(status.isWaiting ? .medium : .regular))
                .foregroundStyle(status.isWaiting ? Theme.accentText : (status.tintsWord ? status.color : Theme.textSecondary))
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(status.label)
    }
}

/// A ticket key as an identifier: mono, small, secondary.
struct TicketKey: View {
    let key: String
    var pill = true
    var body: some View {
        Text(key).font(Theme.monoMicro).foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, pill ? 4 : 0).padding(.vertical, pill ? 2 : 0)
            .background(pill ? Theme.surface2 : .clear, in: RoundedRectangle(cornerRadius: Radius.pill, style: .continuous))
            .fixedSize()
    }
}

struct TicketStatusChip: View {
    let status: String
    var color: Color {
        switch status {
        case "blocked": Color.dyn(0xF2994A, 0xD9822F)
        case "in-review": Theme.accent
        case "in-progress": Color.dyn(0x4CB782, 0x3A9E6C)
        case "done": Theme.textTertiary
        case "wontfix": Theme.textTertiary
        default: Theme.textTertiary
        }
    }
    var word: String {
        switch status {
        case "in-progress": "In progress"
        case "in-review": "In review"
        case "wontfix": "Won’t fix"
        default: status.prefix(1).uppercased() + status.dropFirst()
        }
    }
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(word).font(Theme.caption).foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, 7).padding(.vertical, 2.5)
        .background(Theme.surface2, in: Capsule())
        .fixedSize()
    }
}

struct RuntimeBadge: View {
    let runtime: String
    var show = true
    var body: some View {
        if show {
            Text(runtime == "codex" ? "Codex" : "Claude").font(Theme.micro)
                .foregroundStyle(Theme.textTertiary).padding(.horizontal, 5).padding(.vertical, 1)
                .overlay(Capsule().strokeBorder(Theme.border))
        }
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = Space.l
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface()
    }
}

/// Sentence-case section label with its count after a 6pt gap.
struct SectionHeader: View {
    let title: String
    var count: Int?
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(Theme.label).foregroundStyle(Theme.textSecondary)
            if let count { Text("\(count)").font(Theme.label).foregroundStyle(Theme.textTertiary).monospacedDigit() }
        }
        .padding(.top, Space.xs)
    }
}

struct EmptyCard: View {
    let title: String
    var message: String = ""
    var action: (String, () -> Void)?
    var body: some View {
        VStack(spacing: Space.s) {
            Text(title).font(Theme.headline).foregroundStyle(Theme.textPrimary)
            if !message.isEmpty { Text(message).font(Theme.bodyFont).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 420) }
            if let action { Button(action.0, action: action.1).buttonStyle(.primary).padding(.top, Space.xs) }
        }
        .padding(Space.xxl).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A screen's header. The title and facts go up into the unified toolbar; only the screen's own
/// controls stay here.
struct ScreenHeader<Trailing: View>: View {
    @Environment(AppModel.self) var app
    let title: String
    var subtitle: String = ""
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: Space.s) {
            Spacer(minLength: 0)
            trailing
        }
        .task(id: title + "|" + subtitle) { app.headerTitle = title; app.headerFacts = subtitle }
    }
}

/// "2:05" style age, as bin/status shows it.
func fmtAge(_ m: Int?) -> String {
    guard let m else { return "?" }
    return m < 60 ? "\(m)m" : "\(m / 60)h \(m % 60)m"
}

func localTime(_ iso: String, date: Bool = false) -> String {
    guard let d = ISOTime.parse(iso) else { return iso }
    let f = DateFormatter()
    f.dateFormat = date ? "d MMM HH:mm" : (Calendar.current.isDateInToday(d) ? "HH:mm" : "d MMM HH:mm")
    return f.string(from: d)
}

/// Copyable command text, for "install" fixes.
struct CommandText: View {
    let text: String
    var body: some View {
        HStack {
            Text(text).font(Theme.mono).textSelection(.enabled)
            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) } label: {
                Image(systemName: "doc.on.doc")
            }.buttonStyle(.icon).help("Copy").accessibilityLabel("Copy")
        }
        .padding(.leading, Space.s).padding(.vertical, 2)
        .background(Theme.surface2, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
    }
}

/// A button that shows a spinner while its command runs.
struct RunButton: View {
    let title: String
    var prominent = false
    let action: () async -> Void
    @Local private var busy = false
    var body: some View {
        Button {
            busy = true
            Task { await action(); busy = false }
        } label: {
            HStack(spacing: 6) {
                if busy { ProgressView().controlSize(.mini) }
                Text(title)
            }
        }
        .disabled(busy)
        .modifier(Prominent(on: prominent))
    }
}

private struct Prominent: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.buttonStyle(.primary) } else { content.buttonStyle(.ghost) }
    }
}

/// SwiftUI's State property wrapper under another name. In the macOS 27 SDK `@State` is a macro whose
/// plugin ships only with Xcode; this alias names the same property-wrapper struct, so the app also
/// builds with the Command Line Tools alone.
typealias Local<Value> = SwiftUI.State<Value>

/// "Waiting for you · 1": counts sit next to a label, not inside a sentence.
func waitingLabel(_ n: Int) -> String { "\(n) waiting for you" }

/// "1 engineer", "3 engineers".
func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

