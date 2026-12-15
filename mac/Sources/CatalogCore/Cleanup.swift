import Foundation

public enum CleanupTool: String, CaseIterable, Identifiable, Sendable {
    case old, duplicates, cache, finished, largest, empty, deletionList

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .old: return "Old folders"
        case .duplicates: return "Duplicates"
        case .cache: return "Cache & proxies"
        case .finished: return "Finished projects"
        case .largest: return "Largest folders"
        case .empty: return "Empty folders"
        case .deletionList: return "Deletion list"
        }
    }
    public var subtitle: String {
        switch self {
        case .old: return "Untouched for a long time"
        case .duplicates: return "Same folder on 2+ drives"
        case .cache: return "Apps can rebuild these"
        case .finished: return "Exported, then left alone"
        case .largest: return "Biggest space users"
        case .empty: return "Nothing inside"
        case .deletionList: return "Reviewed, waiting to delete"
        }
    }
    public var explanation: String {
        switch self {
        case .old: return "Folders nobody has changed in a while, judged by when the folder last changed on the drive (the Mac’s clock), not by camera dates."
        case .duplicates: return "Folders with the same name, size and file count on more than one drive. Deleting the extras keeps one copy."
        case .cache: return "Render caches, optimized media and proxies from Resolve, Final Cut and Premiere, plus FX3 proxy clips. Safe to delete: they can be regenerated."
        case .finished: return "Project folders that contain Exports or Final and have not changed in months. Good candidates to archive or trim the raw footage."
        case .largest: return "The biggest top-level folders across all drives."
        case .empty: return "Folders with no files in them at any depth."
        case .deletionList: return "Folders reviewed and marked for deletion. Each drive’s folders are moved to its Trash only on a Mac where that drive is plugged in, after someone there confirms."
        }
    }
}

public struct CleanupCopy: Hashable, Sendable {
    public var driveId: String
    public var path: String
}

public struct CleanupItem: Identifiable, Hashable, Sendable {
    public var id: String { MarkRecord.key(driveId, path) }
    public var tool: CleanupTool
    public var driveId: String
    public var path: String
    public var name: String
    public var size: Int64
    /// Space that deleting this would free.
    public var reclaim: Int64
    /// Newest change below this folder (unix seconds).
    public var latest: Int64
    /// Other drives holding the same folder (duplicates only).
    public var copies: [CleanupCopy]
    /// A short reason, e.g. "DaVinci Resolve cache".
    public var detail: String

    public init(tool: CleanupTool, driveId: String, path: String, name: String, size: Int64, reclaim: Int64, latest: Int64,
                copies: [CleanupCopy] = [], detail: String = "") {
        self.tool = tool; self.driveId = driveId; self.path = path; self.name = name; self.size = size
        self.reclaim = reclaim; self.latest = latest; self.copies = copies; self.detail = detail
    }
}

public struct CleanupEngine: Sendable {
    public static let minSize: Int64 = 1_000_000_000 // 1 GB

    static let cacheNames: [String: String] = [
        "cacheclip": "DaVinci Resolve cache",
        "optimized media": "DaVinci optimized media",
        "optimizedmedia": "DaVinci optimized media",
        "proxymedia": "Proxy media",
        "proxy media": "Proxy media",
        "proxy": "Proxy media",
        "proxies": "Proxy media",
        "render files": "Final Cut Pro renders",
        "transcoded media": "Final Cut Pro transcodes",
        "media cache files": "Premiere Pro media cache",
        "media cache": "Premiere Pro media cache",
        "peak files": "Premiere Pro audio peaks",
        "render cache": "Render cache",
    ]
    static let exportNames: Set<String> = ["exports", "export", "final", "finals", "deliverables", "masters"]

    public let drives: [String: DriveRecord]
    public let folders: [String: [FolderRecord]]
    public let marks: [String: MarkRecord]
    public let now: Int64

    public init(drives: [DriveRecord], folders: [String: [FolderRecord]], marks: [String: MarkRecord], now: Int64 = unixNow()) {
        var d: [String: DriveRecord] = [:]
        for x in drives where !x.ignored { d[x.id] = x }
        self.drives = d
        self.folders = folders.filter { d[$0.key] != nil }
        self.marks = marks
        self.now = now
    }

    func isKept(_ driveId: String, _ path: String) -> Bool { marks[MarkRecord.key(driveId, path)]?.action == .keep }

    func item(_ tool: CleanupTool, _ driveId: String, _ f: FolderRecord, reclaim: Int64? = nil, copies: [CleanupCopy] = [], detail: String = "") -> CleanupItem {
        CleanupItem(tool: tool, driveId: driveId, path: f.path, name: f.name, size: f.size, reclaim: reclaim ?? f.size,
                    latest: f.latest, copies: copies, detail: detail)
    }

    /// Keeps only the highest folder of each chain: drops any path that sits
    /// inside another selected path on the same drive.
    static func topmost(_ paths: [FolderRecord]) -> [FolderRecord] {
        let set = Set(paths.map(\.path))
        return paths.filter { f in
            var p = f.parentPath
            while !p.isEmpty {
                if set.contains(p) { return false }
                p = FolderRecord(path: p).parentPath
            }
            return true
        }
    }

    public func items(_ tool: CleanupTool, oldMonths: Int = 12, driveId: String? = nil) -> [CleanupItem] {
        var out: [CleanupItem]
        switch tool {
        case .old: out = old(months: oldMonths)
        case .duplicates: out = duplicates()
        case .cache: out = caches()
        case .finished: out = finished()
        case .largest: out = largest()
        case .empty: out = empties()
        case .deletionList: out = deletionList()
        }
        if let d = driveId { out = out.filter { $0.driveId == d || $0.copies.contains { $0.driveId == d } } }
        if tool != .deletionList { out = out.filter { !isKept($0.driveId, $0.path) } }
        return out
    }

    public func old(months: Int) -> [CleanupItem] {
        let cutoff = now - Int64(months) * 30 * 86400
        var out: [CleanupItem] = []
        for (d, list) in folders {
            let byPath = Dictionary(list.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            for f in list where f.latest > 0 && f.latest < cutoff && f.size >= CleanupEngine.minSize {
                // Only the highest old folder: its parent must be newer (or be the drive itself).
                if let parent = byPath[f.parentPath], parent.latest < cutoff { continue }
                out.append(item(.old, d, f, detail: "Not changed since " + CleanupEngine.monthYear(f.latest)))
            }
        }
        return out.sorted { $0.reclaim > $1.reclaim }
    }

    public func duplicates() -> [CleanupItem] {
        struct Key: Hashable { let name: String; let size: Int64; let files: Int }
        var groups: [Key: [(String, FolderRecord)]] = [:]
        for (d, list) in folders {
            for f in list where f.size >= CleanupEngine.minSize {
                groups[Key(name: f.name.lowercased(), size: f.size, files: f.fileCount), default: []].append((d, f))
            }
        }
        var dupPaths: [String: Set<String>] = [:] // drive -> paths in a duplicate group
        var candidates: [[(String, FolderRecord)]] = []
        for (_, g) in groups where Set(g.map(\.0)).count >= 2 {
            candidates.append(g)
            for (d, f) in g { dupPaths[d, default: []].insert(f.path) }
        }
        var out: [CleanupItem] = []
        for g in candidates {
            // Skip if this group sits inside a bigger duplicate on every drive.
            let nested = g.allSatisfy { (d, f) in
                var p = f.parentPath
                while !p.isEmpty { if dupPaths[d]?.contains(p) == true { return true }; p = FolderRecord(path: p).parentPath }
                return false
            }
            if nested { continue }
            let sorted = g.sorted { (drives[$0.0]?.name ?? "").localizedStandardCompare(drives[$1.0]?.name ?? "") == .orderedAscending }
            let first = sorted[0]
            let copies = sorted.map { CleanupCopy(driveId: $0.0, path: $0.1.path) }
            out.append(item(.duplicates, first.0, first.1, reclaim: first.1.size * Int64(g.count - 1), copies: copies,
                            detail: "\(g.count) copies"))
        }
        return out.sorted { $0.reclaim > $1.reclaim }
    }

    public func caches() -> [CleanupItem] {
        var out: [CleanupItem] = []
        for (d, list) in folders {
            var hits: [FolderRecord] = []
            var reasons: [String: String] = [:]
            for f in list where f.size >= 10_000_000 {
                let n = f.name.lowercased()
                if let why = CleanupEngine.cacheNames[n] {
                    hits.append(f); reasons[f.path] = why
                } else if n == "sub", FolderRecord(path: f.parentPath).name.uppercased() == "M4ROOT" {
                    hits.append(f); reasons[f.path] = "FX3 proxy clips"
                }
            }
            for f in CleanupEngine.topmost(hits) { out.append(item(.cache, d, f, detail: reasons[f.path] ?? "")) }
        }
        return out.sorted { $0.reclaim > $1.reclaim }
    }

    public func finished(months: Int = 6) -> [CleanupItem] {
        let cutoff = now - Int64(months) * 30 * 86400
        var out: [CleanupItem] = []
        for (d, list) in folders {
            var children: [String: [FolderRecord]] = [:]
            for f in list { children[f.parentPath, default: []].append(f) }
            var hits: [FolderRecord] = []
            var reclaim: [String: Int64] = [:]
            for f in list where f.depth <= 3 && f.size >= 5 * CleanupEngine.minSize && f.latest > 0 && f.latest < cutoff {
                let kids = children[f.path] ?? []
                if let ex = kids.first(where: { CleanupEngine.exportNames.contains($0.name.lowercased()) }) {
                    hits.append(f); reclaim[f.path] = f.size - ex.size
                }
            }
            for f in CleanupEngine.topmost(hits) {
                let months = max(1, Int((now - f.latest) / (30 * 86400)))
                out.append(item(.finished, d, f, reclaim: reclaim[f.path], detail: "Has exports · untouched for \(months) months"))
            }
        }
        return out.sorted { $0.reclaim > $1.reclaim }
    }

    public func largest(limit: Int = 25) -> [CleanupItem] {
        var all: [CleanupItem] = []
        for (d, list) in folders {
            for f in list where f.depth == 1 && f.size > 0 { all.append(item(.largest, d, f)) }
        }
        return Array(all.sorted { $0.size > $1.size }.prefix(limit))
    }

    public func empties() -> [CleanupItem] {
        var out: [CleanupItem] = []
        for (d, list) in folders {
            for f in CleanupEngine.topmost(list.filter { $0.isEmpty && $0.size == 0 }) {
                out.append(item(.empty, d, f, reclaim: 0, detail: "Empty"))
            }
        }
        return out.sorted { ($0.driveId, $0.path) < ($1.driveId, $1.path) }
    }

    public func deletionList() -> [CleanupItem] {
        var out: [CleanupItem] = []
        for m in marks.values where m.action == .delete {
            let f = folders[m.driveId]?.first { $0.path == m.path } ?? FolderRecord(path: m.path, size: m.size)
            var it = item(.deletionList, m.driveId, f, reclaim: f.size, detail: "Marked by \(m.byName)")
            it.latest = m.at
            out.append(it)
        }
        return out.sorted { $0.driveId == $1.driveId ? $0.path < $1.path : $0.driveId < $1.driveId }
    }

    /// Space marked for deletion on each drive.
    public func markedBytes() -> [String: Int64] {
        var out: [String: Int64] = [:]
        for it in deletionList() { out[it.driveId, default: 0] += it.reclaim }
        return out
    }

    /// Cache and proxy space on each drive (safe to free).
    public func cacheBytes() -> [String: Int64] {
        var out: [String: Int64] = [:]
        for it in items(.cache) { out[it.driveId, default: 0] += it.reclaim }
        return out
    }

    /// Rough "could be freed" total: cache, extra duplicate copies, and
    /// folders untouched for a year, without double counting.
    /// What could be freed, without counting a folder twice: the deletion list
    /// first, then duplicates, then caches. Old folders and finished projects are
    /// only suggestions and are not counted.
    public func breakdown() -> FreeableBreakdown {
        var seen: [String: Set<String>] = [:]
        var out = FreeableBreakdown()
        func covered(_ it: CleanupItem) -> Bool {
            // Skip a folder that is, or sits inside, one already counted on its drive.
            guard let set = seen[it.driveId] else { return false }
            var p = it.path
            while true {
                if set.contains(p) { return true }
                let parent = FolderRecord(path: p).parentPath
                if parent == p || p.isEmpty { return false }
                p = parent
            }
        }
        for tool in FreeableBreakdown.counted {
            for it in items(tool) where !covered(it) {
                seen[it.driveId, default: []].insert(it.path)
                out.byTool[tool, default: 0] += it.reclaim
                out.byDrive[it.driveId, default: 0] += it.reclaim
            }
        }
        return out
    }

    public func totalFreeable() -> Int64 { breakdown().total }

    static func monthYear(_ t: Int64) -> String {
        let f = DateFormatter()
        f.dateFormat = "MMM yyyy"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
    }
}

/// "Could be freed", split by tool and by drive.
public struct FreeableBreakdown: Sendable, Equatable {
    /// The tools that count towards the total, in the order they are counted.
    public static let counted: [CleanupTool] = [.deletionList, .duplicates, .cache]
    public var byTool: [CleanupTool: Int64] = [:]
    public var byDrive: [String: Int64] = [:]
    public var total: Int64 { byTool.values.reduce(0, +) }
    public init() {}
}
