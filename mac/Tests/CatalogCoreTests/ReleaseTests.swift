import XCTest
@testable import CatalogCore

final class ReleaseTests: XCTestCase {
    func testNotesAndVersion() {
        let r = ReleaseInfo(version: "1.1.0", build: 2, notes: "- Eject from the menu bar\n\n• New app icon\nFaster search  ")
        XCTAssertEqual(r.shortVersion, "1.1")
        XCTAssertEqual(ReleaseInfo.short("1.2.3"), "1.2.3")
        XCTAssertEqual(r.noteLines, ["Eject from the menu bar", "New app icon", "Faster search"])
    }

    func testDecodesServerJSON() throws {
        let json = #"{"version":"1.1.0","build":2,"notes":"Eject\nNew icon","size":6,"sha256":"ab","publishedAt":1797503136}"#
        let r = try JSONDecoder().decode(ReleaseInfo.self, from: Data(json.utf8))
        XCTAssertEqual(r.build, 2)
        XCTAssertEqual(r.noteLines.count, 2)
    }

    func testSHA256() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pety-sha-test")
        try Data("hello\n".utf8).write(to: url)
        XCTAssertEqual(try ReleaseInfo.sha256(of: url), "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03")
    }

    func testOldConfigStillLoads() throws {
        let c = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"serverURL":"x","token":"t"}"#.utf8))
        XCTAssertTrue(c.autoCheckUpdates)
        XCTAssertEqual(c.lastRunBuild, 0)
    }
}
