import Foundation

/// A tracked drive, as stored on the server.
public struct DriveRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var volumeUUID: String
    public var hwSerial: String
    public var fsType: String
    public var capacity: Int64
    public var used: Int64
    /// "plugged" or "unplugged". A drive stays plugged while its Mac sleeps.
    public var state: String
    public var deviceId: String
    public var deviceName: String
    public var pluggedAt: Int64
    public var lastSeenAt: Int64
    public var indexedAt: Int64
    public var revision: Int64
    public var folderCount: Int64
    public var ignored: Bool
    public var seq: Int64

    public init(id: String, name: String = "", volumeUUID: String = "", hwSerial: String = "", fsType: String = "",
                capacity: Int64 = 0, used: Int64 = 0, state: String = "unplugged", deviceId: String = "", deviceName: String = "",
                pluggedAt: Int64 = 0, lastSeenAt: Int64 = 0, indexedAt: Int64 = 0, revision: Int64 = 0, folderCount: Int64 = 0,
                ignored: Bool = false, seq: Int64 = 0) {
        self.id = id; self.name = name; self.volumeUUID = volumeUUID; self.hwSerial = hwSerial; self.fsType = fsType
        self.capacity = capacity; self.used = used; self.state = state; self.deviceId = deviceId; self.deviceName = deviceName
        self.pluggedAt = pluggedAt; self.lastSeenAt = lastSeenAt; self.indexedAt = indexedAt; self.revision = revision
        self.folderCount = folderCount; self.ignored = ignored; self.seq = seq
    }

    public var isPlugged: Bool { state == "plugged" }
    public var free: Int64 { max(0, capacity - used) }
    public var usedFraction: Double { capacity > 0 ? Double(used) / Double(capacity) : 0 }

    /// The number in names like "SSD 14", used to sort numbered drives naturally.
    public var number: Int? {
        let parts = name.split(whereSeparator: { !$0.isNumber })
        guard name.lowercased().hasPrefix("ssd"), let first = parts.first else { return nil }
        return Int(first)
    }
}

public struct DeviceRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var userName: String
    /// "awake" or "asleep".
    public var state: String
    public var lastSeenAt: Int64
    public var revoked: Bool

    public init(id: String, name: String, userName: String = "", state: String = "awake", lastSeenAt: Int64 = 0, revoked: Bool = false) {
        self.id = id; self.name = name; self.userName = userName; self.state = state; self.lastSeenAt = lastSeenAt; self.revoked = revoked
    }
}

/// A review decision on a folder.
public struct MarkRecord: Codable, Hashable, Sendable {
    public enum Action: String, Codable, Sendable { case delete, keep, none }
    public var driveId: String
    public var path: String
    public var action: Action
    public var size: Int64
    public var byDevice: String
    public var byName: String
    public var at: Int64
    public var seq: Int64

    public init(driveId: String, path: String, action: Action, size: Int64, byDevice: String = "", byName: String = "", at: Int64 = 0, seq: Int64 = 0) {
        self.driveId = driveId; self.path = path; self.action = action; self.size = size
        self.byDevice = byDevice; self.byName = byName; self.at = at; self.seq = seq
    }

    public var key: String { MarkRecord.key(driveId, path) }
    public static func key(_ driveId: String, _ path: String) -> String { driveId + "|" + path }
}

public struct ChangesResponse: Codable, Sendable {
    public var seq: Int64
    public var serverTime: Int64
    public var drives: [DriveRecord]
    public var marks: [MarkRecord]
    public var devices: [DeviceRecord]
}

/// One folder on a drive, with totals for everything below it.
/// Keys are short because a drive can have tens of thousands of folders.
public struct FolderRecord: Codable, Hashable, Sendable {
    /// Path from the volume root, "/"-separated, no leading slash.
    public var path: String
    /// Bytes, including all subfolders.
    public var size: Int64
    /// Number of folders below this one.
    public var folders: Int32
    public var clips: Int32
    public var photos: Int32
    public var other: Int32
    /// Files directly inside this folder.
    public var direct: Int32
    /// When the folder was created on the drive (unix seconds, Mac clock).
    public var created: Int64
    /// When the folder's own contents last changed (unix seconds, Mac clock).
    public var changed: Int64
    /// Newest change anywhere below this folder.
    public var latest: Int64
    /// The largest numbered file run directly inside, e.g. "C0001–C0212".
    public var range: String?

    enum CodingKeys: String, CodingKey {
        case path = "p", size = "s", folders = "f", clips = "c", photos = "ph", other = "o", direct = "d"
        case created = "cr", changed = "ch", latest = "lc", range = "r"
    }

    public init(path: String, size: Int64 = 0, folders: Int32 = 0, clips: Int32 = 0, photos: Int32 = 0, other: Int32 = 0,
                direct: Int32 = 0, created: Int64 = 0, changed: Int64 = 0, latest: Int64 = 0, range: String? = nil) {
        self.path = path; self.size = size; self.folders = folders; self.clips = clips; self.photos = photos
        self.other = other; self.direct = direct; self.created = created; self.changed = changed; self.latest = latest; self.range = range
    }

    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    public var parentPath: String {
        guard let i = path.lastIndex(of: "/") else { return "" }
        return String(path[..<i])
    }
    public var depth: Int { path.split(separator: "/").count }
    public var fileCount: Int { Int(clips) + Int(photos) + Int(other) }
    public var isEmpty: Bool { fileCount == 0 }
}

public struct DriveInfo: Codable, Hashable, Sendable {
    public var name: String
    public var volumeUUID: String
    public var hwSerial: String
    public var fsType: String
    public var capacity: Int64
    public var used: Int64

    public init(name: String, volumeUUID: String, hwSerial: String, fsType: String, capacity: Int64, used: Int64) {
        self.name = name; self.volumeUUID = volumeUUID; self.hwSerial = hwSerial; self.fsType = fsType; self.capacity = capacity; self.used = used
    }
}

public struct SnapshotBody: Codable, Sendable {
    public var drive: DriveInfo
    public var scannedAt: Int64
    public var folders: [FolderRecord]
    public init(drive: DriveInfo, scannedAt: Int64, folders: [FolderRecord]) {
        self.drive = drive; self.scannedAt = scannedAt; self.folders = folders
    }
}

public func unixNow() -> Int64 { Int64(Date().timeIntervalSince1970) }
