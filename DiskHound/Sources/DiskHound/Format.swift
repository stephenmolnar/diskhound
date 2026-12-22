import Foundation

enum Fmt {
    static let byteFmt: ByteCountFormatter = { let f = ByteCountFormatter(); f.countStyle = .file; f.allowsNonnumericFormatting = false; return f }()
    static func bytes(_ b: Int64) -> String { byteFmt.string(fromByteCount: b) }
    static func bytes(_ b: Double) -> String { byteFmt.string(fromByteCount: Int64(b)) }
    static func signed(_ b: Int64) -> String { b == 0 ? "±0" : (b > 0 ? "+" : "−") + bytes(abs(b)) }
    static func rate(_ bph: Double) -> String {
        let a = abs(bph)
        if a < 1 { return "steady" }
        let s = bph > 0 ? "+" : "−"
        if a >= 3600 * 1_000_000 { return s + bytes(a / 60) + "/min" }
        return s + bytes(a) + "/h"
    }
    static func pct(_ v: Double) -> String { String(format: "%.1f%%", v * 100) }
    static func duration(_ s: Double) -> String {
        let s = Int(s.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        if s < 86400 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        return "\(s / 86400)d \((s % 86400) / 3600)h"
    }
    static func eta(_ h: Double?) -> String {
        guard let h, h.isFinite, h > 0 else { return "never" }
        if h > 24 * 365 * 3 { return "years" }
        return duration(h * 3600)
    }
    static func dayKey(_ d: Date) -> String { dayFmt.string(from: d) }
    static let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()
    static let dateTime: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MMM d, HH:mm"; return f }()
    static let shortDay: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE MMM d"; return f }()
    static func t(_ ts: Double) -> String { time.string(from: Date(timeIntervalSince1970: ts)) }
    static func dt(_ ts: Double) -> String { dateTime.string(from: Date(timeIntervalSince1970: ts)) }
    static func day(_ key: String) -> String { dayFmt.date(from: key).map { shortDay.string(from: $0) } ?? key }
    static func ago(_ ts: Double) -> String {
        if ts == 0 { return "never" }
        let d = Date().timeIntervalSince1970 - ts
        return d < 5 ? "just now" : duration(d) + " ago"
    }
    static func count(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 10_000 ? String(format: "%.0fK", Double(n) / 1e3) : "\(n)" }
    static func shortPath(_ p: String) -> String {
        var s = p.hasPrefix("/System/Volumes/Data") ? String(p.dropFirst("/System/Volumes/Data".count)) : p
        if s.isEmpty { s = "/" }
        if s.hasPrefix("/Users/"), let r = s.range(of: #"^/Users/[^/]+"#, options: .regularExpression) { s.replaceSubrange(r, with: "~") }
        return s
    }
}
