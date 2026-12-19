import Foundation

/// Times in the harness's files are ISO 8601 with an offset (`2026-12-19T20:31:07+05:30`), written by
/// `now()` in agentops_common.py. Python's `fromisoformat` also accepts fractions and a bare date.
public enum ISOTime {
    nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    public static func parse(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return plain.date(from: s) ?? fractional.date(from: s)
    }

    /// Whole minutes from `s` to `now`, as `minutes_since` in bin/status (floor division).
    public static func minutesSince(_ s: String?, now: Date) -> Int? {
        guard let d = parse(s) else { return nil }
        return Int((now.timeIntervalSince(d) / 60).rounded(.down))
    }

    public static func now() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: Date())
    }
}

/// Python's `fnmatch.fnmatch` on POSIX: `*` also matches `/`, no case folding.
public func fnmatch(_ name: String, _ pattern: String) -> Bool {
    Darwin.fnmatch(pattern, name, 0) == 0
}

extension String {
    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// `str.partition`: before, found, after.
    public func partition(_ sep: String) -> (String, Bool, String) {
        guard let r = range(of: sep) else { return (self, false, "") }
        return (String(self[..<r.lowerBound]), true, String(self[r.upperBound...]))
    }

    /// Python `splitlines()` for \n text (no trailing empty line).
    public var lines: [String] {
        var out = components(separatedBy: "\n")
        if out.last == "" { out.removeLast() }
        return out.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    }

    public func firstMatch(_ pattern: String, options: NSRegularExpression.Options = []) -> [String?]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let ns = self as NSString
        guard let m = re.firstMatch(in: self, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    public func allMatches(_ pattern: String, options: NSRegularExpression.Options = []) -> [[String?]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = self as NSString
        return re.matches(in: self, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { i in
                let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
        }
    }

    public func matches(_ pattern: String, options: NSRegularExpression.Options = []) -> Bool {
        firstMatch(pattern, options: options) != nil
    }

    public func fullMatch(_ pattern: String) -> Bool { matches("^(?:\(pattern))$") }
}

public func regexEscape(_ s: String) -> String { NSRegularExpression.escapedPattern(for: s) }

/// A file read that never throws: nil when missing or unreadable.
func readText(_ url: URL) -> String? {
    guard let d = try? Data(contentsOf: url) else { return nil }
    return String(decoding: d, as: UTF8.self)
}
