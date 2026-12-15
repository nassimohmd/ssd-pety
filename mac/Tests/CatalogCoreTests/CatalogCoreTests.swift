import XCTest
@testable import CatalogCore

final class TokenizerTests: XCTestCase {
    func testSplitsMessyNames() {
        let w = Tokenizer.words("ClientX_FinalCut-v3 240312")
        XCTAssertTrue(w.contains("client"))
        XCTAssertTrue(w.contains("final"))
        XCTAssertTrue(w.contains("cut"))
    }
}

final class SearchTests: XCTestCase {
    private func sample() -> SearchIndex {
        let drives = [DriveRecord(id: "a", name: "SSD 3", capacity: 2_000_000_000_000, used: 1_000_000_000_000, state: "plugged"),
                      DriveRecord(id: "b", name: "Dubai Project", capacity: 1_000_000_000_000)]
        let folders: [String: [FolderRecord]] = [
            "a": [FolderRecord(path: "Weddings", size: 500), FolderRecord(path: "Weddings/Sara Interview", size: 400),
                  FolderRecord(path: "Weddings/Sara Interview/CLIP", size: 300)],
            "b": [FolderRecord(path: "Interview Dubai Marina", size: 900), FolderRecord(path: "Broll", size: 100)],
        ]
        return SearchIndex(drives: drives, folders: folders)
    }

    func testFindsWordsInAnyOrder() {
        let r = sample().search("marina interview")
        XCTAssertEqual(r.hits.first?.folder.path, "Interview Dubai Marina")
    }

    func testTypoIsForgiven() {
        let r = sample().search("intreview")
        XCTAssertFalse(r.hits.isEmpty)
    }

    func testDriveFilter() {
        let r = sample().search("interview ssd:3")
        XCTAssertTrue(r.hits.allSatisfy { $0.driveId == "a" })
        XCTAssertFalse(r.hits.isEmpty)
    }

    func testEditDistance() {
        XCTAssertEqual(SearchIndex.editDistance("kitten", "sitting"), 3)
        XCTAssertEqual(SearchIndex.editDistance("abc", "abc"), 0)
    }
}

final class ScannerTests: XCTestCase {
    func testNumberedRange() {
        let names = (1...212).map { String(format: "C%04d.MP4", $0) } + ["notes.txt"]
        XCTAssertEqual(FolderScanner.numberedRange(names), "C0001–C0212")
        XCTAssertNil(FolderScanner.numberedRange(["a.mp4", "b.mp4"]))
    }

    func testScanAndIncrementalRescan() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ssdcat-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Project/CLIP"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        try Data(count: 1000).write(to: root.appendingPathComponent("Project/CLIP/C0001.MP4"))
        try Data(count: 500).write(to: root.appendingPathComponent("Project/CLIP/C0001.JPG"))
        defer { try? fm.removeItem(at: root) }

        let first = try FolderScanner(root: root, cache: nil).scan()
        let paths = Set(first.folders.map(\.path))
        XCTAssertEqual(paths, ["Project", "Project/CLIP", "Empty"])
        let project = first.folders.first { $0.path == "Project" }!
        XCTAssertEqual(project.size, 1500)
        XCTAssertEqual(project.clips, 1)
        XCTAssertEqual(project.photos, 1)
        XCTAssertEqual(project.folders, 1)

        let second = try FolderScanner(root: root, cache: first.cache).scan()
        XCTAssertEqual(second.listedFolders, 0)
        XCTAssertEqual(second.folders.sorted { $0.path < $1.path }, first.folders.sorted { $0.path < $1.path })
    }
}

final class CleanupTests: XCTestCase {
    func testFindsCacheAndDuplicates() {
        let now = unixNow()
        let old = now - 3 * 365 * 86400
        let gb: Int64 = 1_000_000_000
        let drives = [DriveRecord(id: "a", name: "SSD 1"), DriveRecord(id: "b", name: "SSD 2")]
        let folders: [String: [FolderRecord]] = [
            "a": [FolderRecord(path: "Wedding", size: 50 * gb, folders: 1, other: 10, latest: old),
                  FolderRecord(path: "Wedding/CacheClip", size: 20 * gb, other: 10, latest: old)],
            "b": [FolderRecord(path: "Wedding", size: 50 * gb, folders: 1, other: 10, latest: old),
                  FolderRecord(path: "Wedding/CacheClip", size: 20 * gb, other: 10, latest: old)],
        ]
        let engine = CleanupEngine(drives: drives, folders: folders, marks: [:], now: now)
        XCTAssertEqual(engine.items(.cache).count, 2)
        XCTAssertFalse(engine.items(.duplicates).isEmpty)
        XCTAssertFalse(engine.items(.old, oldMonths: 12).isEmpty)
    }

    func testKeepHidesAndDeleteLists() {
        let gb: Int64 = 1_000_000_000
        let drives = [DriveRecord(id: "a", name: "SSD 1")]
        let folders = ["a": [FolderRecord(path: "Old", size: 5 * gb, other: 3, latest: 1)]]
        let keep = MarkRecord(driveId: "a", path: "Old", action: .keep, size: 5 * gb)
        XCTAssertTrue(CleanupEngine(drives: drives, folders: folders, marks: [keep.key: keep]).items(.old).isEmpty)
        let del = MarkRecord(driveId: "a", path: "Old", action: .delete, size: 5 * gb)
        XCTAssertEqual(CleanupEngine(drives: drives, folders: folders, marks: [del.key: del]).items(.deletionList).count, 1)
    }

    func testBreakdownCountsEachFolderOnce() {
        let now = unixNow()
        let old = now - 3 * 365 * 86400
        let gb: Int64 = 1_000_000_000
        let drives = [DriveRecord(id: "a", name: "SSD 1")]
        let folders: [String: [FolderRecord]] = [
            "a": [FolderRecord(path: "Wedding", size: 50 * gb, folders: 1, other: 10, latest: old),
                  FolderRecord(path: "Wedding/CacheClip", size: 20 * gb, other: 10, latest: old),
                  FolderRecord(path: "Promo", size: 30 * gb, folders: 1, other: 4, latest: old),
                  FolderRecord(path: "Promo/Proxy", size: 4 * gb, other: 4, latest: old)],
        ]
        // Wedding is on the deletion list, so its cache must not be counted again.
        let del = MarkRecord(driveId: "a", path: "Wedding", action: .delete, size: 50 * gb)
        let b = CleanupEngine(drives: drives, folders: folders, marks: [del.key: del], now: now).breakdown()
        XCTAssertEqual(b.byTool[.deletionList], 50 * gb)
        XCTAssertEqual(b.byTool[.cache], 4 * gb)
        XCTAssertNil(b.byTool[.old])
        XCTAssertEqual(b.total, 54 * gb)
        XCTAssertEqual(b.byDrive["a"], 54 * gb)
    }
}

final class SpaceTests: XCTestCase {
    func testFitsAndAlmost() {
        let gb: Int64 = 1_000_000_000
        let drives = [DriveRecord(id: "a", name: "SSD 1", capacity: 1000 * gb, used: 800 * gb),
                      DriveRecord(id: "b", name: "SSD 2", capacity: 1000 * gb, used: 900 * gb),
                      DriveRecord(id: "c", name: "SSD 3", capacity: 1000 * gb, used: 990 * gb)]
        let r = SpaceFinder.find(need: 150 * gb, drives: drives, sort: .bestFit, countDeletionList: false,
                                 marked: ["b": 60 * gb], cache: [:])
        XCTAssertEqual(r.fits.map(\.drive.id), ["a"])
        XCTAssertEqual(r.almost.map(\.drive.id), ["b"])
    }
}

final class OutboxTests: XCTestCase {
    func testCoalescesSnapshots() {
        var ops: [OutboxOp] = []
        enqueue(.snapshot(driveId: "a"), into: &ops)
        enqueue(.heartbeat(state: "awake"), into: &ops)
        enqueue(.snapshot(driveId: "a"), into: &ops)
        XCTAssertEqual(ops.count, 2)
        XCTAssertEqual(ops.last, .snapshot(driveId: "a"))
    }

    func testFolderRecordShortKeys() throws {
        let f = FolderRecord(path: "A/B", size: 10, clips: 2, range: "C0001–C0012")
        let json = String(data: try JSONEncoder().encode(f), encoding: .utf8)!
        XCTAssertTrue(json.contains("\"p\":\"A\\/B\"") || json.contains("\"p\":\"A/B\""))
        XCTAssertEqual(try JSONDecoder().decode(FolderRecord.self, from: Data(json.utf8)), f)
    }

    func testFormatting() {
        XCTAssertEqual(Fmt.bytes(1_500_000_000_000), "1.50 TB")
        XCTAssertEqual(Fmt.bytes(150_000_000_000), "150 GB")
        XCTAssertEqual(Fmt.bytes(0), "0 KB")
        XCTAssertEqual(SyncClient.normalize("studio-pc:8090/")?.absoluteString, "http://studio-pc:8090")
    }
}
