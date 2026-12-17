import SwiftUI
import CatalogCore

/// A soft true dark (#121214, cards a step lighter) and a clean light mode.
enum Theme {
    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static let background = dynamic(dark: rgb(0x12, 0x12, 0x14), light: NSColor(white: 0.975, alpha: 1))
    static let card = dynamic(dark: rgb(0x1b, 0x1b, 0x1e), light: NSColor(white: 1, alpha: 1))
    static let cardRaised = dynamic(dark: rgb(0x26, 0x26, 0x2a), light: NSColor(white: 0.955, alpha: 1))
    static let hairline = dynamic(dark: NSColor(white: 1, alpha: 0.07), light: NSColor(white: 0, alpha: 0.08))
    static let track = dynamic(dark: NSColor(white: 1, alpha: 0.10), light: NSColor(white: 0, alpha: 0.08))
    /// The selected segment of a segmented control.
    static let segmentOn = dynamic(dark: NSColor(white: 1, alpha: 0.18), light: NSColor(white: 1, alpha: 1))
    static let fill = dynamic(dark: NSColor(white: 0.92, alpha: 1), light: NSColor(white: 0.14, alpha: 1))

    static let plugged = Color(red: 0.20, green: 0.84, blue: 0.45)
    static let thisWeek = Color(red: 1.0, green: 0.72, blue: 0.20)
    static let older = Color.secondary.opacity(0.55)
    static let danger = Color(red: 1.0, green: 0.36, blue: 0.33)
    static let update = Color(red: 0.29, green: 0.64, blue: 1.0)
    static let keep = Color(red: 0.25, green: 0.70, blue: 1.0)
    /// SD cards and other volumes that are plugged in but not catalogued.
    static let untracked = Color(red: 0.61, green: 0.55, blue: 1.0)

    /// Colours for the parts of "Could be freed".
    static func color(for tool: CleanupTool) -> Color {
        switch tool {
        case .deletionList: return Color(red: 1.0, green: 0.48, blue: 0.42)
        case .duplicates: return Color(red: 1.0, green: 0.70, blue: 0.25)
        default: return Color(red: 0.39, green: 0.66, blue: 1.0)
        }
    }

    /// Green: plugged in. Amber: seen this week. Grey: older.
    static func recency(_ d: DriveRecord) -> Color {
        if d.isPlugged { return plugged }
        return unixNow() - max(d.lastSeenAt, d.pluggedAt) < 7 * 86400 ? thisWeek : older
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline))
    }
}

struct RecencyDot: View {
    let drive: DriveRecord
    var size: CGFloat = 8
    var body: some View {
        Circle().fill(Theme.recency(drive)).frame(width: size, height: size)
            .shadow(color: drive.isPlugged ? Theme.plugged.opacity(0.6) : .clear, radius: 3)
    }
}

/// A thin capacity bar.
struct UsageBar: View {
    let fraction: Double
    var height: CGFloat = 5
    var tint: Color = Theme.fill
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule().fill(tint.opacity(0.85)).frame(width: max(height, g.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
    }
}

struct SectionTitle: View {
    let text: String
    var trailing: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.system(size: 13, weight: .semibold))
            Spacer()
            if let trailing { Text(trailing).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
    }
}

struct PageHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 26, weight: .bold)).tracking(-0.4)
            if let subtitle { Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Folder name with the matched part of a search highlighted.
func highlighted(_ name: String, _ range: Range<Int>?) -> AttributedString {
    var s = AttributedString(name)
    guard let r = range, r.lowerBound >= 0, r.upperBound <= name.count, !r.isEmpty else { return s }
    let lower = s.index(s.startIndex, offsetByCharacters: r.lowerBound)
    let upper = s.index(s.startIndex, offsetByCharacters: r.upperBound)
    s[lower..<upper].font = .system(size: 13, weight: .bold)
    s[lower..<upper].foregroundColor = .primary
    return s
}

/// "1 drive", "3 drives".
func plural(_ n: Int, _ word: String) -> String { "\(Fmt.count(n)) \(word)\(n == 1 ? "" : "s")" }
