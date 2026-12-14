import Foundation

public enum SpaceSort: String, CaseIterable, Identifiable, Sendable {
    case bestFit = "Best fit", mostFree = "Most free", pluggedFirst = "Plugged in first"
    public var id: String { rawValue }
}

public struct SpaceCandidate: Identifiable, Sendable {
    public var id: String { drive.id }
    public var drive: DriveRecord
    /// Free space counted for this search (may include the deletion list).
    public var free: Int64
    public var leftAfter: Int64
    /// For drives that only fit after cleaning: how much would come from cache and the deletion list.
    public var fromCache: Int64 = 0
    public var fromList: Int64 = 0
}

public enum SpaceFinder {
    /// Drives with at least `need` bytes free, and drives that would have
    /// enough after removing cache/proxies and what is on the deletion list.
    public static func find(need: Int64, drives: [DriveRecord], sort: SpaceSort, countDeletionList: Bool,
                            marked: [String: Int64], cache: [String: Int64]) -> (fits: [SpaceCandidate], almost: [SpaceCandidate]) {
        var fits: [SpaceCandidate] = []
        var almost: [SpaceCandidate] = []
        for d in drives where !d.ignored && d.capacity > 0 {
            let extra = countDeletionList ? (marked[d.id] ?? 0) : 0
            let free = d.free + extra
            if free >= need {
                fits.append(SpaceCandidate(drive: d, free: free, leftAfter: free - need))
            } else {
                let c = cache[d.id] ?? 0, m = countDeletionList ? 0 : (marked[d.id] ?? 0)
                if free + c + m >= need {
                    almost.append(SpaceCandidate(drive: d, free: d.free, leftAfter: 0, fromCache: c, fromList: m))
                }
            }
        }
        switch sort {
        case .bestFit: fits.sort { $0.leftAfter < $1.leftAfter }
        case .mostFree: fits.sort { $0.free > $1.free }
        case .pluggedFirst:
            fits.sort { a, b in
                if a.drive.isPlugged != b.drive.isPlugged { return a.drive.isPlugged }
                return a.drive.lastSeenAt > b.drive.lastSeenAt
            }
        }
        almost.sort { $0.free + $0.fromCache + $0.fromList > $1.free + $1.fromCache + $1.fromList }
        return (fits, almost)
    }
}
