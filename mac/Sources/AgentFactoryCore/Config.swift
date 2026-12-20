import Foundation

/// agentops/config: `key = value` lines, `#` comments; missing keys take the defaults (port of `config()`).
public struct HarnessConfig: Equatable, Sendable {
    public static let defaults: [String: String] = [
        "ticket_prefix": "AF", "main_branch": "main", "remote": "origin", "protected": "",
        "tmux_session": "agents",
        "codex_model": "", "codex_sandbox": "workspace-write", "codex_approval": "on-request",
        "codex_network": "yes", "codex_hook_trust": "bypass",
    ]
    public var values: [String: String]

    public init(values: [String: String] = HarnessConfig.defaults) { self.values = values }

    public static func parse(_ text: String?) -> HarnessConfig {
        var out = defaults
        for raw in (text ?? "").lines {
            let line = raw.partition("#").0.trimmed
            guard line.contains("=") else { continue }
            let (k, _, v) = line.partition("=")
            out[k.trimmed] = v.trimmed
        }
        return HarnessConfig(values: out)
    }

    public subscript(_ key: String) -> String { values[key] ?? "" }
    public var ticketPrefix: String { let p = self["ticket_prefix"].uppercased(); return p.isEmpty ? "AF" : p }
    public var keyPattern: String { "\(regexEscape(ticketPrefix))-\\d+" }
    public var mainBranch: String { self["main_branch"] }
    public var remote: String { self["remote"] }
    public var protectedGlobs: [String] { self["protected"].split(separator: " ").map(String.init) }

    /// The tmux session of this repo's team (`tmux_session()`; the env override is the app's own concern).
    public var tmuxSession: String { tmuxSession(env: [:]) }

    /// The team's tmux session, exactly as the CLI computes it (agentops_common.tmux_session):
    /// AGENTOPS_TMUX_SESSION, else tmux_session, else `agents`; any character but letters, digits,
    /// `_` and `-` becomes `-` (tmux reads `.` and `:` as separators).
    public func tmuxSession(env: [String: String]) -> String {
        let raw = (env["AGENTOPS_TMUX_SESSION"].flatMap { $0.isEmpty ? nil : $0 } ?? self["tmux_session"])
            .trimmingCharacters(in: .whitespaces)
        let name = raw.isEmpty ? "agents" : raw
        let cleaned = String(name.unicodeScalars.map { c -> Character in
            (CharacterSet.alphanumerics.contains(c) && c.isASCII) || c == "_" || c == "-" ? Character(c) : "-"
        })
        return cleaned.isEmpty ? "agents" : cleaned
    }

    /// Port of `is_protected`.
    public func isProtected(_ path: String) -> Bool {
        protectedGlobs.contains { g in
            guard !g.isEmpty else { return false }
            var base = g
            while base.hasSuffix("*") { base.removeLast() }
            while base.hasSuffix("/") { base.removeLast() }
            return fnmatch(path, g) || path.hasPrefix(base + "/")
        }
    }
}

public struct RoleDefaults: Equatable, Sendable {
    public var model: String
    public var effort: String
    public var worktree: Bool
    public var runtime: String
}

/// agentops/roles.tsv (port of `roles()`); `hasRuntimeColumn` says whether any row names a runtime.
public struct Roles: Equatable, Sendable {
    public var byRole: [String: RoleDefaults]
    public var hasRuntimeColumn: Bool

    public static func runtimeName(_ v: String) -> String {
        let v = v.trimmed.lowercased()
        return ["claude", "codex"].contains(v) ? v : "claude"
    }

    public static func parse(_ text: String?) -> Roles {
        var out: [String: RoleDefaults] = [:]
        var hasRuntime = false
        for raw in (text ?? "").lines {
            let line = raw.partition("#").0.trimmed
            guard !line.isEmpty else { continue }
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard p.count >= 4 else { continue }
            if p.count > 4, ["claude", "codex"].contains(p[4].lowercased()) { hasRuntime = true }
            out[p[0]] = RoleDefaults(model: p[1], effort: p[2], worktree: p[3] == "yes",
                                     runtime: runtimeName(p.count > 4 ? p[4] : ""))
        }
        return Roles(byRole: out, hasRuntimeColumn: hasRuntime)
    }

    /// Port of `infer_role`.
    public func inferRole(_ name: String) -> String {
        if byRole[name] != nil { return name }
        if name.hasPrefix("eng-"), byRole["engineer"] != nil { return "engineer" }
        for role in byRole.keys.sorted(by: { $0.count > $1.count || ($0.count == $1.count && $0 < $1) }) {
            if name.fullMatch("\(regexEscape(role))(-[\\w.-]+|\\d+)") { return role }
        }
        return ""
    }
}

/// .claude/ownership.tsv (port of `ownership_rules` and `owns`).
public struct Ownership: Sendable {
    public var rules: [(who: String, pattern: String)]

    public static func parse(_ text: String?) -> Ownership {
        var rules: [(String, String)] = []
        for raw in (text ?? "").lines {
            var line = raw.partition("#").0
            while line.last?.isWhitespace == true { line.removeLast() }
            guard !line.trimmed.isEmpty else { continue }
            let parts = line.trimmed.components(separatedBy: try! NSRegularExpression(pattern: "\\t+|\\s{2,}"))
            if parts.count >= 2 { rules.append((parts[0], parts[1])) }
        }
        return Ownership(rules: rules)
    }

    public func owns(_ name: String, _ path: String) -> Bool {
        rules.contains { fnmatch(name, $0.who) && fnmatch(path, $0.pattern.replacingOccurrences(of: "$NAME", with: name)) }
    }
}

extension String {
    func components(separatedBy re: NSRegularExpression) -> [String] {
        let ns = self as NSString
        var out: [String] = []
        var last = 0
        for m in re.matches(in: self, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
        }
        out.append(ns.substring(from: last))
        return out
    }
}
