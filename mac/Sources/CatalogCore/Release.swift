import Foundation
import CryptoKit

/// A version of the app on the team server (see scripts/release.sh).
public struct ReleaseInfo: Codable, Sendable, Equatable {
    public var version: String
    public var build: Int
    public var notes: String
    public var size: Int64
    public var sha256: String
    public var publishedAt: Int64

    public init(version: String, build: Int, notes: String = "", size: Int64 = 0, sha256: String = "", publishedAt: Int64 = 0) {
        self.version = version; self.build = build; self.notes = notes
        self.size = size; self.sha256 = sha256; self.publishedAt = publishedAt
    }

    /// "1.1" for "1.1.0", "1.2.3" stays as is.
    public var shortVersion: String { Self.short(version) }

    public var noteLines: [String] { Self.lines(notes) }

    public static func short(_ v: String) -> String {
        v.hasSuffix(".0") && v.split(separator: ".").count == 3 ? String(v.dropLast(2)) : v
    }

    /// One change per line; "- " and "• " at the start are dropped.
    public static func lines(_ notes: String) -> [String] {
        notes.split(whereSeparator: \.isNewline).map { line in
            var s = line.trimmingCharacters(in: .whitespaces)
            for p in ["- ", "• ", "* "] where s.hasPrefix(p) { s.removeFirst(p.count) }
            return s
        }.filter { !$0.isEmpty }
    }

    /// SHA-256 of a file, read in 1 MB pieces.
    public static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
