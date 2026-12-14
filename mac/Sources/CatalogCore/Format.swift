import Foundation

public enum Fmt {
    /// Decimal units, matching Finder: 1 GB = 1,000,000,000 bytes.
    public static func bytes(_ b: Int64) -> String {
        if b <= 0 { return "Zero KB" }
        let v = Double(b)
        if v >= 1e12 { return String(format: "%.2f TB", v / 1e12) }
        if v >= 1e10 { return String(format: "%.0f GB", v / 1e9) }
        if v >= 1e9 { return String(format: "%.1f GB", v / 1e9) }
        if v >= 1e6 { return String(format: "%.0f MB", v / 1e6) }
        return String(format: "%.0f KB", max(1, v / 1e3))
    }

    public static func count(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    /// "Just now", "12 min ago", "3 hours ago", "Yesterday", "5 days ago", "14 Mar 2025".
    public static func ago(_ t: Int64, now: Int64 = unixNow()) -> String {
        guard t > 0 else { return "Never" }
        let s = max(0, now - t)
        if s < 60 { return "Just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { let h = s / 3600; return h == 1 ? "1 hour ago" : "\(h) hours ago" }
        let d = s / 86400
        if d == 1 { return "Yesterday" }
        if d < 60 { return "\(d) days ago" }
        return date(t)
    }

    public static func date(_ t: Int64) -> String {
        guard t > 0 else { return "—" }
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
    }

    public static func months(since t: Int64, now: Int64 = unixNow()) -> String {
        let m = max(0, (now - t) / (30 * 86400))
        if m < 1 { return "This month" }
        if m < 24 { return "\(m) mo ago" }
        return "\(m / 12) yrs ago"
    }
}
