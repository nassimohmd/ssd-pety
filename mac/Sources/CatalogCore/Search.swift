import Foundation

/// Splits names into search words: "ClientX_FinalCut-v3_240312" becomes
/// client, x, final, cut, v, 3, 240312, plus 2024 and mar/march from the date.
public enum Tokenizer {
    static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    public static func words(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var prev: Character? = nil
        func flush() { if !cur.isEmpty { out.append(cur.lowercased()); cur = "" } }
        for ch in s {
            if !(ch.isLetter || ch.isNumber) { flush(); prev = nil; continue }
            if let p = prev {
                let split = (p.isLowercase && ch.isUppercase) || (p.isLetter && ch.isNumber) || (p.isNumber && ch.isLetter)
                if split { flush() }
            }
            cur.append(ch)
            prev = ch
        }
        flush()
        return out
    }

    /// Words plus extra date words found in the name.
    public static func indexTokens(_ s: String) -> [String] {
        var t = words(s)
        t.append(contentsOf: dateWords(t))
        return t
    }

    static func dateWords(_ tokens: [String]) -> [String] {
        var extra: [String] = []
        func addMonth(_ m: Int, year: Int?) {
            guard (1...12).contains(m) else { return }
            extra.append(months[m - 1]); extra.append(monthNames[m - 1])
            if let y = year { extra.append(String(y)) }
        }
        for (i, t) in tokens.enumerated() where t.allSatisfy(\.isNumber) {
            if t.count == 8, let y = Int(t.prefix(4)), (1990...2100).contains(y), let m = Int(t.dropFirst(4).prefix(2)), let d = Int(t.suffix(2)), (1...31).contains(d) {
                addMonth(m, year: y)
            } else if t.count == 6, let yy = Int(t.prefix(2)), let m = Int(t.dropFirst(2).prefix(2)), let d = Int(t.suffix(2)), (1...12).contains(m), (1...31).contains(d) {
                addMonth(m, year: 2000 + yy)
            } else if t.count == 4, let y = Int(t), (1990...2100).contains(y), i + 1 < tokens.count, tokens[i + 1].count == 2, let m = Int(tokens[i + 1]) {
                addMonth(m, year: nil)
            }
        }
        return extra
    }
}

public struct SearchFilters: Equatable, Sendable {
    public var driveName: String? = nil
    public var minSize: Int64? = nil
    public var maxSize: Int64? = nil
    public var addedPrefix: (year: Int, month: Int?)? = nil
    public var pluggedOnly = false
    public init() {}
    public static func == (a: SearchFilters, b: SearchFilters) -> Bool {
        a.driveName == b.driveName && a.minSize == b.minSize && a.maxSize == b.maxSize && a.pluggedOnly == b.pluggedOnly
            && a.addedPrefix?.year == b.addedPrefix?.year && a.addedPrefix?.month == b.addedPrefix?.month
    }
}

public struct SearchHit: Identifiable, Sendable {
    public var id: String { driveId + "|" + folder.path }
    public var driveId: String
    public var folder: FolderRecord
    public var score: Double
    /// Character offsets of the matched part of the folder name, for bold.
    public var highlight: Range<Int>?
}

public struct SearchResult: Sendable {
    public var hits: [SearchHit]
    public var total: Int
    /// A corrected query when typos were fixed, e.g. "dubai interview".
    public var suggestion: String?

    public init(hits: [SearchHit] = [], total: Int = 0, suggestion: String? = nil) {
        self.hits = hits; self.total = total; self.suggestion = suggestion
    }
}

/// Search over every folder on every drive. Built once per catalog change;
/// queries take a few milliseconds even with hundreds of thousands of folders.
public final class SearchIndex: @unchecked Sendable {
    struct Entry {
        let driveId: String
        let folder: FolderRecord
        let depth: Int
    }
    // tier: 3 = folder name, 2 = parent folder, 1 = folders above and drive name
    struct Posting { let entry: Int32; let tier: UInt8 }

    private var entries: [Entry] = []
    private var postings: [String: [Posting]] = [:]
    private var vocabByFirst: [Character: [String]] = [:]
    private var vocab: [String] = []
    private var drives: [String: DriveRecord] = [:]

    public init(drives: [DriveRecord], folders: [String: [FolderRecord]]) {
        for d in drives { self.drives[d.id] = d }
        for d in drives where !d.ignored {
            let driveTokens = Tokenizer.words(d.name)
            for f in folders[d.id] ?? [] {
                let idx = Int32(entries.count)
                entries.append(Entry(driveId: d.id, folder: f, depth: f.depth))
                let parts = f.path.split(separator: "/").map(String.init)
                var seen: [String: UInt8] = [:]
                func add(_ toks: [String], _ tier: UInt8) {
                    for t in toks where (seen[t] ?? 0) < tier { seen[t] = tier }
                }
                add(Tokenizer.indexTokens(parts.last ?? ""), 3)
                if parts.count >= 2 { add(Tokenizer.indexTokens(parts[parts.count - 2]), 2) }
                if parts.count >= 3 { add(parts.dropLast(2).flatMap { Tokenizer.indexTokens($0) }, 1) }
                add(driveTokens, 1)
                for (t, tier) in seen { postings[t, default: []].append(Posting(entry: idx, tier: tier)) }
            }
        }
        vocab = Array(postings.keys)
        for v in vocab { if let c = v.first { vocabByFirst[c, default: []].append(v) } }
    }

    public var folderCount: Int { entries.count }

    /// Parses filters out of the query: ssd:14, size:>100gb, size:<5gb,
    /// added:2025 or added:2025-03, plugged.
    public static func parse(_ query: String) -> (words: [String], raw: [String], filters: SearchFilters) {
        var f = SearchFilters()
        var words: [String] = []
        var raw: [String] = []
        for part in query.split(whereSeparator: \.isWhitespace).map(String.init) {
            let p = part.lowercased()
            if p.hasPrefix("ssd:") || p.hasPrefix("drive:") {
                let v = String(p.split(separator: ":", maxSplits: 1).last ?? "")
                f.driveName = v.allSatisfy(\.isNumber) ? "ssd " + v : v
            } else if p.hasPrefix("size:>") || p.hasPrefix("size:<") {
                let isMin = p.hasPrefix("size:>")
                if let b = parseSize(String(p.dropFirst(6))) { if isMin { f.minSize = b } else { f.maxSize = b } }
            } else if p.hasPrefix("added:") {
                let v = p.dropFirst(6).split(separator: "-")
                if let y = v.first.flatMap({ Int($0) }) { f.addedPrefix = (y, v.count > 1 ? Int(v[1]) : nil) }
            } else if p == "plugged" || p == "plugged-in" {
                f.pluggedOnly = true
            } else {
                raw.append(part)
                words.append(contentsOf: Tokenizer.words(part))
            }
        }
        return (words, raw, f)
    }

    static func parseSize(_ s: String) -> Int64? {
        let units: [(String, Double)] = [("tb", 1e12), ("gb", 1e9), ("mb", 1e6), ("t", 1e12), ("g", 1e9), ("m", 1e6)]
        for (u, mult) in units where s.hasSuffix(u) {
            if let n = Double(s.dropLast(u.count)) { return Int64(n * mult) }
        }
        return Double(s).map { Int64($0 * 1e9) }
    }

    struct TokenMatch { let token: String; let score: Double; let isFix: Bool }

    func matches(for word: String) -> [TokenMatch] {
        var out: [TokenMatch] = []
        // Exact, prefix and substring matches.
        for t in vocab {
            if t == word { out.append(TokenMatch(token: t, score: 1, isFix: false)) }
            else if t.hasPrefix(word) { out.append(TokenMatch(token: t, score: 0.9, isFix: false)) }
            else if word.count >= 3 && t.contains(word) { out.append(TokenMatch(token: t, score: 0.7, isFix: false)) }
        }
        // Typo tolerance: 1 edit for 4+ letters, 2 edits for 7+.
        if word.count >= 4 && !out.contains(where: { $0.score == 1 }) {
            let maxD = word.count >= 7 ? 2 : 1
            for t in vocab where abs(t.count - word.count) <= maxD && !t.hasPrefix(word) {
                let d = SearchIndex.editDistance(word, t, limit: maxD)
                if d <= maxD { out.append(TokenMatch(token: t, score: d == 1 ? 0.6 : 0.5, isFix: true)) }
            }
        }
        return out
    }

    public func search(_ query: String, limit: Int = 50) -> SearchResult {
        let (words, raw, f) = SearchIndex.parse(query)
        let now = unixNow()
        var allowed: Set<String>? = nil
        if let dn = f.driveName {
            allowed = Set(drives.values.filter { $0.name.lowercased() == dn || $0.name.lowercased().contains(dn) && dn.count > 3 }.map(\.id))
        }
        if f.pluggedOnly {
            let p = Set(drives.values.filter(\.isPlugged).map(\.id))
            allowed = allowed.map { $0.intersection(p) } ?? p
        }

        func passes(_ e: Entry) -> Bool {
            if let a = allowed, !a.contains(e.driveId) { return false }
            if let m = f.minSize, e.folder.size < m { return false }
            if let m = f.maxSize, e.folder.size > m { return false }
            if let ap = f.addedPrefix {
                let c = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date(timeIntervalSince1970: TimeInterval(e.folder.created)))
                if c.year != ap.year { return false }
                if let m = ap.month, c.month != m { return false }
            }
            return true
        }

        var scores: [Int32: Double] = [:]
        var fixes: [String: String] = [:]
        var nameHit: [Int32: String] = [:]
        if words.isEmpty {
            guard allowed != nil || f.minSize != nil || f.maxSize != nil || f.addedPrefix != nil else {
                return SearchResult(hits: [], total: 0, suggestion: nil)
            }
            for i in entries.indices where passes(entries[i]) { scores[Int32(i)] = 1 }
        } else {
            for (wi, w) in words.enumerated() {
                var best: [Int32: (Double, TokenMatch, UInt8)] = [:]
                for m in matches(for: w) {
                    for p in postings[m.token] ?? [] {
                        let s = m.score * Double(p.tier)
                        if (best[p.entry]?.0 ?? 0) < s { best[p.entry] = (s, m, p.tier) }
                    }
                }
                var next: [Int32: Double] = [:]
                for (e, b) in best {
                    if wi > 0 && scores[e] == nil { continue }
                    next[e] = (scores[e] ?? 0) + b.0
                    if b.2 == 3 && nameHit[e] == nil { nameHit[e] = b.1.token }
                    if b.1.isFix { fixes[w] = fixes[w] ?? b.1.token }
                }
                scores = next
                if scores.isEmpty { break }
            }
            scores = scores.filter { passes(entries[Int($0.key)]) }
        }

        var hits: [SearchHit] = scores.map { (i, s) in
            let e = entries[Int(i)]
            var score = s - Double(e.depth) * 0.02
            if let d = drives[e.driveId] {
                if d.isPlugged { score += 0.3 } else if now - d.lastSeenAt < 7 * 86400 { score += 0.15 }
            }
            var hl: Range<Int>? = nil
            if let tok = nameHit[i] { hl = SearchIndex.highlightRange(name: e.folder.name, token: tok) }
            return SearchHit(driveId: e.driveId, folder: e.folder, score: score, highlight: hl)
        }
        hits.sort { $0.score != $1.score ? $0.score > $1.score : $0.folder.size > $1.folder.size }
        let total = hits.count
        // Only suggest a correction when the best result needed one.
        var suggestion: String? = nil
        if !fixes.isEmpty, let top = hits.first {
            let topWords = Set(Tokenizer.indexTokens(top.folder.path.replacingOccurrences(of: "/", with: " ")))
            if fixes.values.contains(where: { topWords.contains($0) }) {
                suggestion = raw.map { part in
                    let ws = Tokenizer.words(part)
                    return ws.count == 1 ? (fixes[ws[0]] ?? part) : part
                }.joined(separator: " ")
            }
        }
        return SearchResult(hits: Array(hits.prefix(limit)), total: total, suggestion: suggestion)
    }

    static func highlightRange(name: String, token: String) -> Range<Int>? {
        let lower = name.lowercased()
        guard let r = lower.range(of: token) else { return nil }
        let start = lower.distance(from: lower.startIndex, to: r.lowerBound)
        return start..<(start + token.count)
    }

    /// Levenshtein distance, giving up early once it exceeds `limit`.
    public static func editDistance(_ a: String, _ b: String, limit: Int = .max) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            var rowMin = cur[0]
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                rowMin = min(rowMin, cur[j])
            }
            if rowMin > limit { return limit + 1 }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }
}
