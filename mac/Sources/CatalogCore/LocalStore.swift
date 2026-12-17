import Foundation

/// Settings and identity for this Mac.
public struct AppConfig: Codable, Sendable {
    public var serverURL: String = ""
    public var deviceId: String = ""
    public var token: String = ""
    public var deviceName: String = ""
    public var pauseOnBattery: Bool = true
    public var weeklyRescan: Bool = true
    /// The person chose to use the app without a server for now.
    public var localOnly: Bool = false
    /// Look for a new version on the team server at launch and every few hours.
    public var autoCheckUpdates: Bool = true
    /// The build that ran last time, to notice that an update was just installed.
    public var lastRunBuild: Int = 0
    /// What's new in the version being installed, shown after it reopens.
    public var updateNotes: String = ""
    public var updateDate: Int64 = 0
    public init() {}

    enum CodingKeys: String, CodingKey { case serverURL, deviceId, token, deviceName, pauseOnBattery, weeklyRescan, localOnly, autoCheckUpdates, lastRunBuild, updateNotes, updateDate }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? ""
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? ""
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        pauseOnBattery = try c.decodeIfPresent(Bool.self, forKey: .pauseOnBattery) ?? true
        weeklyRescan = try c.decodeIfPresent(Bool.self, forKey: .weeklyRescan) ?? true
        localOnly = try c.decodeIfPresent(Bool.self, forKey: .localOnly) ?? false
        autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
        lastRunBuild = try c.decodeIfPresent(Int.self, forKey: .lastRunBuild) ?? 0
        updateNotes = try c.decodeIfPresent(String.self, forKey: .updateNotes) ?? ""
        updateDate = try c.decodeIfPresent(Int64.self, forKey: .updateDate) ?? 0
    }
    public var isRegistered: Bool { !token.isEmpty && !serverURL.isEmpty }
}

/// The synced catalog as last seen by this Mac.
public struct CatalogState: Codable, Sendable {
    public var seq: Int64 = 0
    public var drives: [String: DriveRecord] = [:]
    public var devices: [String: DeviceRecord] = [:]
    public var marks: [String: MarkRecord] = [:]
    /// The revision of each drive's folder list held locally.
    public var folderRevisions: [String: Int64] = [:]
    /// Drives this Mac chose not to track before the server knew about them.
    public var localIgnored: Set<String> = []
    /// Hardware serials shared by more than one drive (cheap enclosures often
    /// report the same one), so they can't be used to recognise a drive.
    public var ambiguousSerials: Set<String> = []
    public init() {}

    enum CodingKeys: String, CodingKey { case seq, drives, devices, marks, folderRevisions, localIgnored, ambiguousSerials }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        seq = try c.decodeIfPresent(Int64.self, forKey: .seq) ?? 0
        drives = try c.decodeIfPresent([String: DriveRecord].self, forKey: .drives) ?? [:]
        devices = try c.decodeIfPresent([String: DeviceRecord].self, forKey: .devices) ?? [:]
        marks = try c.decodeIfPresent([String: MarkRecord].self, forKey: .marks) ?? [:]
        folderRevisions = try c.decodeIfPresent([String: Int64].self, forKey: .folderRevisions) ?? [:]
        localIgnored = try c.decodeIfPresent(Set<String>.self, forKey: .localIgnored) ?? []
        ambiguousSerials = try c.decodeIfPresent(Set<String>.self, forKey: .ambiguousSerials) ?? []
    }
}

/// Work waiting to be sent to the server ("local queue first"): everything is
/// saved here before upload, so nothing is lost while offline.
public enum OutboxOp: Codable, Hashable, Sendable {
    case mount(driveId: String, info: DriveInfo, at: Int64)
    case unmount(driveId: String, used: Int64, at: Int64)
    case snapshot(driveId: String)
    case mark(MarkRecord)
    case ignore(driveId: String, ignored: Bool)
    case heartbeat(state: String)
}

/// Files under ~/Library/Application Support/SSD Catalog (the app's old name, kept so renaming it to SSD Pety moved no data).
public final class LocalStore: @unchecked Sendable {
    public let dir: URL
    private let lock = NSLock()

    /// Developer testing only: SSD_PETY_DATA_DIR points a test copy at its own folder.
    public static var dataDirOverride: String? { ProcessInfo.processInfo.environment["SSD_PETY_DATA_DIR"].flatMap { $0.isEmpty ? nil : $0 } }

    public init(dir: URL? = nil) {
        let base = dir ?? LocalStore.dataDirOverride.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SSD Catalog", isDirectory: true)
        self.dir = base
        for sub in ["", "folders", "scancache"] {
            try? FileManager.default.createDirectory(at: base.appendingPathComponent(sub, isDirectory: true), withIntermediateDirectories: true)
        }
    }

    static func safe(_ id: String) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
    }

    private func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, _ name: String, privateFile: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? JSONEncoder().encode(value) else { return }
        let url = dir.appendingPathComponent(name)
        try? data.write(to: url, options: .atomic)
        if privateFile { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
    }

    public func loadConfig() -> AppConfig { read(AppConfig.self, "config.json") ?? AppConfig() }
    public func saveConfig(_ c: AppConfig) { write(c, "config.json", privateFile: true) }

    public func loadState() -> CatalogState { read(CatalogState.self, "state.json") ?? CatalogState() }
    public func saveState(_ s: CatalogState) { write(s, "state.json") }

    public func loadOutbox() -> [OutboxOp] { read([OutboxOp].self, "outbox.json") ?? [] }
    public func saveOutbox(_ ops: [OutboxOp]) { write(ops, "outbox.json") }

    public func loadFolders(_ driveId: String) -> [FolderRecord]? { read([FolderRecord].self, "folders/\(LocalStore.safe(driveId)).json") }
    public func saveFolders(_ driveId: String, _ f: [FolderRecord]) { write(f, "folders/\(LocalStore.safe(driveId)).json") }

    public func loadScanCache(_ driveId: String) -> ScanCache? { read(ScanCache.self, "scancache/\(LocalStore.safe(driveId)).json") }
    public func saveScanCache(_ driveId: String, _ c: ScanCache) { write(c, "scancache/\(LocalStore.safe(driveId)).json") }
}

/// Adds an operation, merging it with what is already queued.
public func enqueue(_ op: OutboxOp, into ops: inout [OutboxOp]) {
    switch op {
    case .snapshot(let id):
        ops.removeAll { if case .snapshot(let x) = $0 { return x == id }; return false }
    case .heartbeat:
        ops.removeAll { if case .heartbeat = $0 { return true }; return false }
    case .mark(let m):
        ops.removeAll { if case .mark(let x) = $0 { return x.key == m.key }; return false }
    case .ignore(let id, _):
        ops.removeAll { if case .ignore(let x, _) = $0 { return x == id }; return false }
    default: break
    }
    ops.append(op)
}
