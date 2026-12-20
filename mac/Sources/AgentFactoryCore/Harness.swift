import Foundation

/// Where agent-factory's code lives on this Mac and how the app keeps it there. The code is never in
/// a repo: the app ships it (Resources/agent-factory: install.py + harness/) and installs it into
/// ~/.agent-factory at every launch; every command runs as ~/.agent-factory/current/bin/af.
public enum Harness {
    /// ~/.agent-factory, or AF_INSTALL_HOME (the same override install.py reads).
    public static func home(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let h = env["AF_INSTALL_HOME"], !h.isEmpty {
            return URL(fileURLWithPath: (h as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agent-factory")
    }

    /// The version every session is launched with (a link the installer swaps).
    public static func current(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        home(env: env).appendingPathComponent("current")
    }

    /// The one command: `af <program> <args…>`.
    public static func af(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        current(env: env).appendingPathComponent("bin/af")
    }

    /// The secret `af answer` checks (AF_HUMAN_TOKEN) to know the human pressed Approve or Deny.
    /// install.py writes it (mode 600); agent sessions are refused reads of it by the guards.
    public static func humanToken(env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let url = home(env: env).appendingPathComponent("human-token")
        guard let t = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let token = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    public static func isInstalled(env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        FileManager.default.isExecutableFile(atPath: af(env: env).path)
    }

    /// The installer to run: the one inside the app bundle, else AFAPP_HARNESS (an agent-factory
    /// checkout, for `swift run` during development). Nil when neither exists.
    public static func installer(bundle: Bundle = .main, env: [String: String]) -> URL? {
        // Decision: agents never run code from inside the app bundle (the app can be moved or
        // replaced while they run); the bundle only carries the installer and its copy of the code.
        let fm = FileManager.default
        if let res = bundle.resourceURL?.appendingPathComponent("agent-factory/install.py"), fm.fileExists(atPath: res.path) {
            return res
        }
        if let dev = env["AFAPP_HARNESS"], !dev.isEmpty {
            let url = URL(fileURLWithPath: (dev as NSString).expandingTildeInPath).appendingPathComponent("install.py")
            if fm.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// Installs or updates ~/.agent-factory from `installer` (fast and does nothing when that version
    /// is already current). Prints the version folder on success.
    public static func install(installer: URL, python: String, env: [String: String]) -> ProcessResult {
        runProcess(python, [installer.path, "--quiet"], env: env, timeout: 60)
    }
}

/// Whether a repo is ready for agent-factory. A repo counts as set up when agentops/config exists;
/// one that still has agentops/bin/agent was set up before the code moved out and needs `af migrate`.
public enum RepoSetup: Equatable, Sendable {
    case ready, oldInstall, notSetUp

    public static func of(_ root: URL) -> RepoSetup {
        let fm = FileManager.default
        if isOldInstall(root) { return .oldInstall }
        if fm.fileExists(atPath: root.appendingPathComponent("agentops/config").path) { return .ready }
        return .notSetUp
    }

    /// agentops/bin/agent is there and `af migrate` has not run (it writes `format = 2`). Migrate keeps
    /// an edited bin/agent for the team to delete; that leftover is not an old install.
    public static func isOldInstall(_ root: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("agentops/bin/agent").path)
        else { return false }
        let text = (try? String(contentsOf: root.appendingPathComponent("agentops/config"), encoding: .utf8)) ?? ""
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == "format", let n = Int(parts[1]) { return n < 2 }
        }
        return true
    }
}
