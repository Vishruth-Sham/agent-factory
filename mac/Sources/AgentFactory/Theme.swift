import AgentFactoryCore
import AppKit
import SwiftUI

/// The canvas's look: white surfaces, greys, one accent (#5E6AD2), Inter and JetBrains Mono bundled. Status is
/// always glyph plus word; only "needs you" is drawn in the accent.
enum Theme {
    static let accent = Color(red: 0x5E / 255, green: 0x6A / 255, blue: 0xD2 / 255)
    static let border = Color.black.opacity(0.08)
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let subtle = Color.black.opacity(0.035)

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
    private static let display = NSFont(name: "InterDisplay-SemiBold", size: 13) != nil
    private static let jetbrains = NSFont(name: "JetBrainsMono-Regular", size: 12) != nil

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        guard inter else { return .system(size: size, weight: weight) }
        // Inter's static faces; the "Inter" family name lets SwiftUI pick the face for the weight.
        return Font.custom("Inter", size: size).weight(weight)
    }
    /// Screen titles: Inter Display, tighter, for 17pt and up.
    static func displayFont(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        guard display else { return font(size, weight) }
        return Font.custom(weight == .bold ? "InterDisplay-Bold" : "InterDisplay-SemiBold", size: size)
    }
    static func monoFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        guard jetbrains else { return .system(size: size, weight: weight, design: .monospaced) }
        return Font.custom("JetBrains Mono", size: size).weight(weight)
    }
    /// The terminal's font (SwiftTerm takes an NSFont).
    static func terminalFont(_ size: CGFloat = 12) -> NSFont {
        NSFont(name: "JetBrainsMono-Regular", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }
    static let body = font(13)
    static let small = font(11.5)
    static let title = displayFont(20, .semibold)
    static let h2 = font(14, .semibold)
    static let mono = monoFont(12)
    static let monoSmall = monoFont(11)
}

struct StatusChip: View {
    let status: SessionStatus
    var body: some View {
        HStack(spacing: 4) {
            Text(status.glyph)
            Text(status.word)
        }
        .font(Theme.small.weight(status == .needsYou ? .semibold : .regular))
        .foregroundStyle(status == .needsYou ? Theme.accent : .secondary)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(status == .needsYou ? Theme.accent.opacity(0.1) : Theme.subtle, in: Capsule())
        .fixedSize()
        .accessibilityLabel(status.word)
    }
}

struct TicketStatusChip: View {
    let status: String
    var glyph: String {
        switch status {
        case "blocked": "‖"
        case "in-review": "◎"
        case "in-progress": "●"
        case "done": "✓"
        case "wontfix": "⊘"
        case "todo": "○"
        default: "·"
        }
    }
    var body: some View {
        Text("\(glyph) \(status)").font(Theme.small).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.subtle, in: Capsule()).fixedSize()
    }
}

struct RuntimeBadge: View {
    let runtime: String
    var show = true
    var body: some View {
        if show {
            Text(runtime == "codex" ? "Codex" : "Claude").font(Theme.font(10, .medium))
                .foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 1)
                .overlay(Capsule().stroke(Theme.border))
        }
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
    }
}

struct SectionHeader: View {
    let title: String
    var count: Int?
    var body: some View {
        HStack(spacing: 6) {
            Text(title.uppercased()).font(Theme.small.weight(.semibold)).foregroundStyle(.secondary)
            if let count { Text("\(count)").font(Theme.small).foregroundStyle(.tertiary) }
        }
    }
}

struct EmptyCard: View {
    let title: String
    var message: String = ""
    var action: (String, () -> Void)?
    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(Theme.h2)
            if !message.isEmpty { Text(message).font(Theme.body).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            if let action { Button(action.0, action: action.1).buttonStyle(.borderedProminent).tint(Theme.accent) }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ScreenHeader<Trailing: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.title)
                if !subtitle.isEmpty { Text(subtitle).font(Theme.small).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing
        }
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
            }.buttonStyle(.borderless).help("Copy")
        }
        .padding(8).background(Theme.subtle, in: RoundedRectangle(cornerRadius: 6))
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
                if busy { ProgressView().controlSize(.small) }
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
        if on { content.buttonStyle(.borderedProminent).tint(Theme.accent) } else { content.buttonStyle(.bordered) }
    }
}

/// SwiftUI's State property wrapper under another name. In the macOS 27 SDK `@State` is a macro whose
/// plugin ships only with Xcode; this alias names the same property-wrapper struct, so the app also
/// builds with the Command Line Tools alone.
typealias Local<Value> = SwiftUI.State<Value>

/// "1 needs you", "2 need you".
func needYou(_ n: Int) -> String { "\(n) \(n == 1 ? "needs" : "need") you" }

/// "1 engineer", "3 engineers".
func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
