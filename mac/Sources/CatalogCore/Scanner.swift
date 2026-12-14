import Foundation

/// What the scanner remembers about one folder between scans. If a folder's
/// modified date is unchanged, its own file list is reused without listing it
/// again; subfolders are still visited, because a change deep down does not
/// change the dates of the folders above it.
public struct ScanCacheEntry: Codable, Sendable {
    public var mtime: Double
    public var created: Double
    public var subdirs: [String]
    public var files: FileStats
}

public struct FileStats: Codable, Sendable, Equatable {
    public var count: Int32 = 0
    public var bytes: Int64 = 0
    public var clips: Int32 = 0
    public var photos: Int32 = 0
    public var other: Int32 = 0
    public var range: String? = nil
    public init() {}
}

public struct ScanCache: Codable, Sendable {
    public var entries: [String: ScanCacheEntry] = [:]
    public var lastFullScan: Int64 = 0
    public init() {}
}

public struct ScanResult: Sendable {
    public var folders: [FolderRecord]
    public var cache: ScanCache
    public var listedFolders: Int
    public var reusedFolders: Int
}

public enum ScanError: Error { case cancelled }

public enum FileKind {
    static let video: Set<String> = ["mp4", "mov", "mxf", "braw", "r3d", "avi", "mkv", "m4v", "mts", "m2ts", "crm", "insv", "360", "wmv", "webm", "mpg", "mpeg", "ari", "dng_seq"]
    static let photo: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "arw", "cr2", "cr3", "nef", "dng", "raf", "orf", "rw2", "srw", "tif", "tiff", "psd", "gif", "webp", "hif", "avif"]

    public static func classify(_ name: String) -> (clip: Bool, photo: Bool) {
        let ext = (name as NSString).pathExtension.lowercased()
        return (video.contains(ext), photo.contains(ext))
    }
}

public final class FolderScanner: @unchecked Sendable {
    /// Hidden names and system folders that are never indexed.
    static let skipNames: Set<String> = ["$RECYCLE.BIN", "System Volume Information", "Backups.backupdb"]

    private let root: URL
    private var old: [String: ScanCacheEntry]
    private var new: [String: ScanCacheEntry] = [:]
    private var out: [FolderRecord] = []
    private var listed = 0
    private var reused = 0
    private let isCancelled: () -> Bool
    private let progress: (Int) -> Void

    /// - Parameters:
    ///   - cache: the previous scan's cache; pass nil (or an empty cache) for a full scan.
    ///   - progress: called every few hundred folders with the folder count so far.
    public init(root: URL, cache: ScanCache?, isCancelled: @escaping () -> Bool = { false }, progress: @escaping (Int) -> Void = { _ in }) {
        self.root = root
        self.old = cache?.entries ?? [:]
        self.isCancelled = isCancelled
        self.progress = progress
    }

    public func scan() throws -> ScanResult {
        _ = try visit("")
        var cache = ScanCache()
        cache.entries = new
        return ScanResult(folders: out, cache: cache, listedFolders: listed, reusedFolders: reused)
    }

    private struct Totals {
        var size: Int64 = 0, folders: Int32 = 0, clips: Int32 = 0, photos: Int32 = 0, other: Int32 = 0, latest: Int64 = 0
    }

    private func url(for rel: String) -> URL {
        rel.isEmpty ? root : root.appendingPathComponent(rel, isDirectory: true)
    }

    private func visit(_ rel: String) throws -> Totals {
        if isCancelled() { throw ScanError.cancelled }
        let dirURL = url(for: rel)
        let vals = try? dirURL.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        let mtime = vals?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let created = vals?.creationDate?.timeIntervalSince1970 ?? mtime

        var entry: ScanCacheEntry
        if let cached = old[rel], cached.mtime == mtime, mtime != 0 {
            entry = cached
            entry.created = created
            reused += 1
        } else {
            entry = list(dirURL, mtime: mtime, created: created)
            listed += 1
        }
        new[rel] = entry
        if (listed + reused) % 250 == 0 { progress(listed + reused) }

        var t = Totals(size: entry.files.bytes, folders: 0, clips: entry.files.clips, photos: entry.files.photos,
                       other: entry.files.other, latest: Int64(mtime))
        for sub in entry.subdirs {
            let childRel = rel.isEmpty ? sub : rel + "/" + sub
            let c = try visit(childRel)
            t.size += c.size
            t.folders += 1 + c.folders
            t.clips += c.clips
            t.photos += c.photos
            t.other += c.other
            t.latest = max(t.latest, c.latest)
        }
        if !rel.isEmpty {
            out.append(FolderRecord(path: rel, size: t.size, folders: t.folders, clips: t.clips, photos: t.photos, other: t.other,
                                    direct: entry.files.count, created: Int64(created), changed: Int64(mtime), latest: t.latest,
                                    range: entry.files.range))
        }
        return t
    }

    private func list(_ dirURL: URL, mtime: Double, created: Double) -> ScanCacheEntry {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: keys, options: [])) ?? []
        var subdirs: [String] = []
        var stats = FileStats()
        var names: [String] = []
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix(".") || FolderScanner.skipNames.contains(name) { continue }
            guard let v = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isSymbolicLink == true { continue }
            if v.isDirectory == true && v.isPackage != true {
                subdirs.append(name)
                continue
            }
            // Regular files, and packages (.fcpbundle, .photoslibrary…) counted as one file.
            let size: Int64 = v.isPackage == true ? FolderScanner.packageSize(item) : Int64(v.fileSize ?? 0)
            stats.count += 1
            stats.bytes += size
            let k = FileKind.classify(name)
            if k.clip { stats.clips += 1 } else if k.photo { stats.photos += 1 } else { stats.other += 1 }
            names.append(name)
        }
        stats.range = FolderScanner.numberedRange(names)
        subdirs.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return ScanCacheEntry(mtime: mtime, created: created, subdirs: subdirs, files: stats)
    }

    static func packageSize(_ url: URL) -> Int64 {
        var total: Int64 = 0
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: []) else { return 0 }
        for case let f as URL in e {
            if let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                total += Int64(v.fileSize ?? 0)
            }
        }
        return total
    }

    /// Finds the biggest run of numbered files with the same prefix and
    /// extension (C0001.MP4 … C0212.MP4) and returns "C0001–C0212".
    public static func numberedRange(_ names: [String]) -> String? {
        struct Run { var count = 0; var minN = Int.max; var maxN = Int.min; var minS = ""; var maxS = "" }
        var runs: [String: Run] = [:]
        for name in names {
            let ns = name as NSString
            let ext = ns.pathExtension.lowercased()
            let stem = ns.deletingPathExtension
            var digits = ""
            for ch in stem.reversed() {
                if ch.isASCII && ch.isNumber { digits.insert(ch, at: digits.startIndex) } else { break }
            }
            guard digits.count >= 3, let n = Int(digits) else { continue }
            let prefix = String(stem.dropLast(digits.count))
            let key = prefix.lowercased() + "|" + ext
            var r = runs[key] ?? Run()
            r.count += 1
            if n < r.minN { r.minN = n; r.minS = stem }
            if n > r.maxN { r.maxN = n; r.maxS = stem }
            runs[key] = r
        }
        guard let best = runs.values.max(by: { $0.count < $1.count }), best.count >= 10 else { return nil }
        return best.minS + "–" + best.maxS
    }
}
