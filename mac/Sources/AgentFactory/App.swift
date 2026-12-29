import AgentFactoryCore
import AppKit
import SwiftUI

@main
struct AgentFactoryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Local private var app = AppModel()

    init() { Theme.registerFonts() }

    var body: some Scene {
        WindowGroup("Agent Factory", id: "main") {
            ContentView().environment(app).font(Theme.body).foregroundStyle(Theme.textPrimary).frame(minWidth: 1100, minHeight: 700)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { AppCommands(app: app) }

        WindowGroup("Terminal", id: "terminal", for: String.self) { $sessionID in
            if let id = sessionID { PoppedTerminal(sessionID: id).environment(app) }
        }

        Window("Activity", id: "activity") { ActivityView().environment(app) }
            .keyboardShortcut("0", modifiers: [.command, .shift])

        Settings { SettingsView().environment(app) }

        MenuBarExtra(isInserted: Binding(get: { app.prefs.showMenuBar }, set: { app.prefs.showMenuBar = $0 })) {
            MenuBarContent().environment(app)
        } label: {
            MenuBarLabel(count: app.needsYouCount, crashed: app.anyCrashed)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Recorder.startIfAsked() }
    }
    // Quitting the app never stops agents: the team keeps running in tmux.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opens the main window; set from the Commands, which can reach SwiftUI's openWindow.
    @MainActor static var openMain: (() -> Void)?
    @MainActor static func registerOpenMain(_ f: @escaping () -> Void) { if openMain == nil { openMain = f } }

    /// Opening the app again (Dock, Finder, `open -a`) with every window closed brings the main
    /// window back. Without this the app kept running in the menu bar and showed nothing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { showMain() } }
        return true
    }

    @MainActor private func showMain() {
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            Self.openMain?()
        }
    }
}

struct AppCommands: Commands {
    let app: AppModel
    @Environment(\.openWindow) var openWindow

    var body: some Commands {
        let _ = AppDelegate.registerOpenMain { openWindow(id: "main") }
        CommandGroup(after: .newItem) {
            Button("Open Repo…") { OpenRepo.run(app) }.keyboardShortcut("o")
            Button("New Ticket") { app.newTicketSheet = true }.keyboardShortcut("n")
            Button("Start Session") { app.open(.start) }.keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandMenu("Go") {
            // Only the screens the sidebar shows (Overview, Teams and Assign need the classic setting).
            ForEach(Array((Screen.nav(classic: app.prefs.classicScreens) + [.start]).enumerated()), id: \.element) { i, s in
                // ⌘1…⌘9 for the first nine; a tenth screen gets none ("10" is not one key and traps in Character)
                if i < 9 {
                    Button(s.rawValue) { app.open(s) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                } else {
                    Button(s.rawValue) { app.open(s) }
                }
            }
            Divider()
            Button("Search") { app.showSearch = true }.keyboardShortcut("k")
            Button("Jump to oldest “needs you”") { app.jumpToOldestNeed() }.keyboardShortcut("j")
            Button("Reload") { app.repo?.reload() }.keyboardShortcut("r")
        }
        CommandMenu("Agent") {
            Button("Show or Hide Terminal") { app.rightPane = app.rightPane == .terminal ? .none : .terminal }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Button("Show or Hide Inspector") { app.rightPane = app.rightPane == .inspector ? .none : .inspector }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button("Open Team in iTerm") { if let r = app.repo { Task { await r.run(.agentOpen()) } } }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
            Button("Open Terminal in New Window") { if let s = app.selectedSession, let r = app.repo { openWindow(id: "terminal", value: PopKey(repo: r.root.path, session: s).raw) } }
                .disabled(app.selectedSession == nil)
        }
        // The Activity window's own scene already lists it in the Window menu (⇧⌘0).
    }
}

enum OpenRepo {
    @MainActor static func run(_ app: AppModel) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Open Repo"
        guard p.runModal() == .OK, let url = p.url else { return }
        switch app.addRepo(url) {
        case .added: break
        case .notGit:
            guard confirm("\(url.lastPathComponent) isn’t a git repository. Make it one?",
                          "Agents work on git branches. This runs git init in the folder, then adds the team’s settings under agentops/ and a few .gitignore lines. Your files aren’t changed or committed.",
                          button: "Make Repo and Set Up") else { return }
            Task {
                let r = await app.setUpRepo(url, makeGit: true)
                if !r.ok { alert("Set up failed", (r.out + r.err).trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        case .oldInstall:
            break  // added anyway (allowOld): the repo shows Migrate
        case .notSetUp(let main):
            // Set up writes agentops/config, roles.tsv, ownership.tsv, empty record folders and
            // .gitignore lines. No code: that stays in ~/.agent-factory.
            guard confirm("Set up \(main.lastPathComponent) for agent-factory?",
                          "This adds the team’s settings and empty record folders under agentops/, and a few .gitignore lines. agent-factory’s code stays outside the repo. Nothing is committed.",
                          button: "Set Up") else { return }
            Task {
                let r = await app.setUpRepo(main)
                if !r.ok { alert("Set up failed.", (r.err.isEmpty ? r.out : r.err).trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        }
    }

    @MainActor static func confirm(_ title: String, _ info: String, button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    @MainActor static func alert(_ title: String, _ info: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.runModal()
    }
}
