import SwiftUI
import Observation
import CatalogCore

enum Route: Hashable {
    case overview, allDrives, cleanUp
    case drive(id: String, path: String)
}

enum SidebarItem: Hashable {
    case overview, allDrives, cleanUp, drive(String)
}

/// What Clean Up shows: the "Could be freed" summary or one tool.
enum CleanUpPage: Hashable {
    case summary
    case tool(CleanupTool)
}

enum SyncStatus: Equatable {
    case local, connecting, online, offline(String), unauthorized

    var label: String {
        switch self {
        case .local: return "Not connected to a server"
        case .connecting: return "Connecting…"
        case .online: return "Synced"
        case .offline: return "Offline – changes are saved and will sync later"
        case .unauthorized: return "This Mac was disconnected from the server"
        }
    }
}

/// A drive plugged into this Mac right now.
struct MountedDrive {
    var driveId: String
    var volume: VolumeInfo
}

/// Thread-safe flag used to stop a scan when its drive is ejected.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    @ObservationIgnored let store = LocalStore()
    var config: AppConfig
    var state: CatalogState
    /// Folder lists by drive ID, for every drive in the catalog.
    var folders: [String: [FolderRecord]] = [:]
    var index = SearchIndex(drives: [], folders: [:])
    /// Bumped whenever folders or marks change, so views can recompute.
    var catalogVersion = 0
    var mounted: [String: MountedDrive] = [:]
    /// Folders scanned so far, for drives being indexed right now.
    var scanProgress: [String: Int] = [:]
    var syncStatus: SyncStatus = .local
    var pendingUploads = 0

    // Navigation
    var history: [Route] = [.overview]
    var position = 0
    var showSearch = false
    var searchText = ""
    /// "How much space do I need", for Find space on Overview.
    var spaceNeedGB: Double = 150
    var cleanupDriveFilter: String?
    var cleanupPage: CleanUpPage = .summary

    // Ejecting (menu bar)
    /// Every external volume on this Mac that can be ejected, tracked or not, by path.
    var ejectables: [String: EjectVolume] = [:]
    var ejectStates: [String: EjectState] = [:]
    /// Names ejected since the menu was last opened, for "safe to unplug".
    var safeToUnplug: [String] = []
    var ejectBatchTotal = 0
    var ejectBatchDone = 0
    // Updates
    var update: UpdatePhase = .idle
    var lastUpdateCheck: Date?
    /// Set after an update was installed and the app reopened: "Updated to 1.1".
    var justUpdated: ReleaseInfo?
    /// What the What's new window shows.
    var whatsNew: ReleaseInfo?
    @ObservationIgnored var updateLoop: Task<Void, Never>?

    /// Whether the menu bar window is showing. Not observed: no view depends on it.
    @ObservationIgnored var menuOpen = false

    @ObservationIgnored let monitor = VolumeMonitor()
    @ObservationIgnored var watchers: [String: LiveWatcher] = [:]
    @ObservationIgnored var scanFlags: [String: CancelFlag] = [:]
    @ObservationIgnored var rescanPending: Set<String> = []
    @ObservationIgnored var rescanTimers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var lastScanEnd: [String: Date] = [:]
    @ObservationIgnored var childCache: [String: [String: [FolderRecord]]] = [:]
    @ObservationIgnored var indexTask: Task<Void, Never>?
    @ObservationIgnored var client: SyncClient?
    @ObservationIgnored var outbox: [OutboxOp] = []
    @ObservationIgnored var inFlight: OutboxOp?
    @ObservationIgnored var flushTask: Task<Void, Never>?
    @ObservationIgnored var pullTask: Task<Void, Never>?
    @ObservationIgnored var started = false

    init() {
        config = store.loadConfig()
        state = store.loadState()
        if config.deviceName.isEmpty { config.deviceName = SystemInfo.computerName }
    }

    // MARK: Start-up

    func start() {
        guard !started else { return }
        started = true
        outbox = store.loadOutbox()
        pendingUploads = outbox.count
        loadAllFolders()

        monitor.onMount = { [weak self] url in self?.volumeMounted(url) }
        monitor.onWillUnmount = { [weak self] url in self?.volumeWillUnmount(url) }
        monitor.onUnmount = { [weak self] url in self?.volumeUnmounted(url) }
        monitor.onRename = { [weak self] old, new in self?.volumeRenamed(old, new) }
        monitor.onSleep = { [weak self] in self?.willSleep() }
        monitor.onWake = { [weak self] in self?.didWake() }
        monitor.start()

        // Drives this Mac had plugged in when the app last quit but that are gone now.
        Task {
            try? await Task.sleep(for: .seconds(5))
            reconcileUnplugged()
        }
        startSync()
        startUpdates()
    }

    private func loadAllFolders() {
        let ids = Array(state.drives.keys)
        let store = self.store
        Task {
            let loaded = await Task.detached(priority: .utility) { () -> [String: [FolderRecord]] in
                var out: [String: [FolderRecord]] = [:]
                for id in ids { if let f = store.loadFolders(id) { out[id] = f } }
                return out
            }.value
            for (id, f) in loaded where folders[id] == nil { folders[id] = f }
            foldersChanged()
        }
    }

    // MARK: Derived data

    var me: String { config.deviceId }

    /// Tracked drives, numbered ones in number order, then named ones.
    var drives: [DriveRecord] {
        state.drives.values.filter { !$0.ignored && !state.localIgnored.contains($0.id) && !$0.name.isEmpty }.sorted(by: Self.naturalOrder)
    }

    var ignoredDrives: [DriveRecord] {
        state.drives.values.filter { ($0.ignored || state.localIgnored.contains($0.id)) && !$0.name.isEmpty }.sorted(by: Self.naturalOrder)
    }

    nonisolated static func naturalOrder(_ a: DriveRecord, _ b: DriveRecord) -> Bool {
        switch (a.number, b.number) {
        case let (x?, y?) where x != y: return x < y
        case (.some, nil): return true
        case (nil, .some): return false
        default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    var pluggedDrives: [DriveRecord] { drives.filter(\.isPlugged) }

    /// Plugged-in drives first, then the most recently seen. At most `limit`.
    func recentDrives(limit: Int = 6) -> [DriveRecord] {
        let sorted = drives.sorted { a, b in
            if a.isPlugged != b.isPlugged { return a.isPlugged }
            return max(a.lastSeenAt, a.pluggedAt) > max(b.lastSeenAt, b.pluggedAt)
        }
        return Array(sorted.prefix(limit))
    }

    func drive(_ id: String) -> DriveRecord? { state.drives[id] }

    func deviceName(_ id: String) -> String {
        if id == me && !id.isEmpty { return "this Mac" }
        return state.devices[id]?.name ?? "another Mac"
    }

    func isAsleep(_ deviceId: String) -> Bool { state.devices[deviceId]?.state == "asleep" }

    /// "Plugged into Sam's MacBook Pro", "Plugged into this Mac",
    /// "Last seen 3 days ago on Sam's MacBook Pro".
    func status(of d: DriveRecord) -> String {
        if d.isPlugged {
            return "Plugged into \(lastMac(of: d))" + (isAsleep(d.deviceId) ? " (asleep)" : "")
        }
        return "Last seen " + Fmt.ago(max(d.lastSeenAt, d.pluggedAt)).lowercased() + " on \(lastMac(of: d))"
    }

    /// "Updating…" while this Mac indexes it, "Up to date" while it is plugged
    /// into an awake Mac (which watches it live), otherwise when it was indexed.
    func indexedText(_ d: DriveRecord) -> String {
        if scanProgress[d.id] != nil { return "Updating…" }
        if d.isPlugged && !isAsleep(d.deviceId) { return "Up to date" }
        return d.indexedAt > 0 ? Fmt.ago(d.indexedAt) : "Not yet"
    }

    /// The Mac the drive was last plugged into: its current name if that Mac
    /// is known, else the name saved with the drive.
    func lastMac(of d: DriveRecord) -> String {
        if d.deviceId.isEmpty || d.deviceId == me { return "this Mac" }
        if let name = state.devices[d.deviceId]?.name, !name.isEmpty { return name }
        return d.deviceName.isEmpty ? "another Mac" : d.deviceName
    }

    func isMountedHere(_ driveId: String) -> Bool { mounted[driveId] != nil }

    func children(of driveId: String, path: String) -> [FolderRecord] {
        if childCache[driveId] == nil {
            var map: [String: [FolderRecord]] = [:]
            for f in folders[driveId] ?? [] { map[f.parentPath, default: []].append(f) }
            for k in map.keys { map[k]!.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
            childCache[driveId] = map
        }
        return childCache[driveId]?[path] ?? []
    }

    func folder(_ driveId: String, _ path: String) -> FolderRecord? {
        guard !path.isEmpty else { return nil }
        let parent = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
        return children(of: driveId, path: parent).first { $0.path == path }
    }

    func mark(_ driveId: String, _ path: String) -> MarkRecord.Action {
        state.marks[MarkRecord.key(driveId, path)]?.action ?? .none
    }

    func cleanupEngine() -> CleanupEngine {
        CleanupEngine(drives: Array(state.drives.values), folders: folders, marks: state.marks)
    }

    func foldersChanged() {
        childCache = [:]
        catalogVersion += 1
        rebuildIndexSoon()
    }

    private func rebuildIndexSoon() {
        indexTask?.cancel()
        let drives = Array(state.drives.values.filter { !$0.ignored })
        let folders = self.folders
        indexTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
            let idx = await Task.detached(priority: .utility) { SearchIndex(drives: drives, folders: folders) }.value
            if Task.isCancelled { return }
            index = idx
        }
    }

    func saveState() { store.saveState(state) }
    func saveConfig() { store.saveConfig(config) }

    // MARK: Navigation (with back and forward)

    var route: Route { history[position] }
    var canGoBack: Bool { position > 0 }
    var canGoForward: Bool { position < history.count - 1 }

    func go(_ r: Route) {
        guard r != route else { return }
        history = Array(history.prefix(position + 1)) + [r]
        position = history.count - 1
        if history.count > 100 { history.removeFirst(); position -= 1 }
    }

    /// Changes the current screen without adding a history step (used for selecting folders).
    func replace(_ r: Route) { history[position] = r }

    /// Opens Clean Up on a page, optionally for one drive.
    func openCleanUp(_ page: CleanUpPage, drive: String? = nil) {
        cleanupPage = page
        if let drive { cleanupDriveFilter = drive }
        go(.cleanUp)
    }

    func goBack() { if canGoBack { position -= 1 } }
    func goForward() { if canGoForward { position += 1 } }

    var sidebarSelection: SidebarItem? {
        switch route {
        case .overview: return .overview
        case .allDrives: return .allDrives
        case .cleanUp: return .cleanUp
        case .drive(let id, _): return .drive(id)
        }
    }

    func open(_ item: SidebarItem) {
        switch item {
        case .overview: go(.overview)
        case .allDrives: go(.allDrives)
        case .cleanUp: go(.cleanUp)
        case .drive(let id): go(.drive(id: id, path: ""))
        }
    }
}
