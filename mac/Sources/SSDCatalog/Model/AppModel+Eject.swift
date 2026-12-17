import AppKit
import CatalogCore

/// An external volume on this Mac that can be ejected, tracked or not.
struct EjectVolume: Identifiable, Equatable {
    var id: String { path }
    var url: URL
    var name: String
    /// Why it isn't catalogued ("SD card", "Time Machine", "camera card"), if it isn't.
    var kind: String?
    var capacity: Int64
    var used: Int64
    var path: String { url.path }

    init(_ v: VolumeInfo) {
        url = v.url
        name = v.name
        kind = v.exclusion
        capacity = v.capacity
        used = v.used
    }

    /// A sample volume for screenshots.
    init(demo name: String, kind: String?, capacity: Int64, used: Int64) {
        url = URL(fileURLWithPath: "/Volumes/\(name)")
        self.name = name
        self.kind = kind
        self.capacity = capacity
        self.used = used
    }

    /// Plugged-in volumes worth an eject button: physical drives and cards, not
    /// disk images, network shares or the Mac's own disks.
    static func isEjectable(_ v: VolumeInfo) -> Bool {
        guard v.url.path.hasPrefix("/Volumes/"), v.isLocal, !v.isInternal, v.capacity > 0 else { return false }
        return v.exclusion == nil || ["SD card", "Time Machine", "camera card"].contains(v.exclusion!)
    }
}

enum EjectState: Equatable {
    case waiting
    case ejecting
    case quitting
    case busy(EjectBlock)
    case confirmForce(EjectBlock)
    case failed(String)

    var isWorking: Bool { self == .waiting || self == .ejecting || self == .quitting }
}

extension AppModel {
    /// Volumes on this Mac in name order.
    var ejectList: [EjectVolume] {
        ejectables.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The catalog drive for a volume, if it is tracked.
    func trackedId(forVolume path: String) -> String? {
        mounted.first { $0.value.volume.url.path == path }?.key
    }

    var isEjecting: Bool { ejectStates.values.contains { $0.isWorking } }

    // MARK: Actions

    /// Ejects every drive on this Mac, one at a time, without asking.
    func ejectAll() {
        let targets = ejectList.map(\.path).filter { !(ejectStates[$0]?.isWorking ?? false) }
        guard !targets.isEmpty else { return }
        ejectBatchTotal = targets.count
        ejectBatchDone = 0
        for p in targets { ejectStates[p] = .waiting }
        Task {
            for p in targets {
                if ejectStates[p] == .waiting { await ejectOne(p) }
                ejectBatchDone += 1
            }
            ejectBatchTotal = 0
            ejectBatchDone = 0
            finishEjecting()
        }
    }

    func eject(_ path: String) {
        guard !(ejectStates[path]?.isWorking ?? false) else { return }
        Task {
            await ejectOne(path)
            finishEjecting()
        }
    }

    func askForceEject(_ path: String) {
        if case .busy(let b) = ejectStates[path] { ejectStates[path] = .confirmForce(b) }
        else if case .failed = ejectStates[path] { ejectStates[path] = .confirmForce(EjectBlock()) }
    }

    func cancelForceEject(_ path: String) {
        if case .confirmForce(let b) = ejectStates[path] { ejectStates[path] = .busy(b) }
    }

    func forceEject(_ path: String) {
        Task {
            await ejectOne(path, force: true)
            finishEjecting()
        }
    }

    /// Asks the apps using the drive to quit (as if you chose Quit, so they can
    /// ask to save), then tries the eject again.
    func quitHoldersAndEject(_ path: String) {
        guard case .busy(let b) = ejectStates[path] else { return }
        ejectStates[path] = .quitting
        let apps = b.appPIDs.compactMap { NSRunningApplication(processIdentifier: $0) }
        for app in apps { app.terminate() }
        Task {
            for _ in 0..<60 where apps.contains(where: { !$0.isTerminated }) {
                try? await Task.sleep(for: .seconds(0.5))
            }
            await ejectOne(path)
            finishEjecting()
        }
    }

    // MARK: Ejecting

    private func ejectOne(_ path: String, force: Bool = false) async {
        guard let v = ejectables[path] else { ejectStates[path] = nil; return }
        ejectStates[path] = .ejecting
        let id = trackedId(forVolume: path)
        // SSD Pety must never be what keeps a drive busy.
        if let id { await pauseForEject(id) }

        var outcome = await Ejector.eject(v.url, force: force)
        if outcome == .busy, !force {
            // Spotlight and Quick Look often let go within a few seconds.
            try? await Task.sleep(for: .seconds(5))
            outcome = await Ejector.eject(v.url, force: false)
        }

        switch outcome {
        case .ejected:
            ejectStates[path] = nil
            ejectables[path] = nil
            safeToUnplug.append(v.name)
        case .busy, .failed:
            let url = v.url
            let block = await Task.detached(priority: .userInitiated) { Ejector.holders(of: url) }.value
            if case .failed(let message) = outcome, block.apps.isEmpty, block.system == nil {
                ejectStates[path] = .failed(message)
            } else {
                ejectStates[path] = .busy(block)
            }
            if let id, mounted[id] != nil { resumeAfterEject(id) }
        }
    }

    private func pauseForEject(_ id: String) async {
        stopWatching(id)
        rescanPending.remove(id)
        scanFlags[id]?.cancel()
        for _ in 0..<30 where scanFlags[id] != nil {
            try? await Task.sleep(for: .seconds(0.1))
        }
    }

    private func resumeAfterEject(_ id: String) {
        startWatching(id)
    }

    /// When nothing is left to do: tell the user if the menu was closed meanwhile.
    private func finishEjecting() {
        guard !isEjecting, ejectBatchTotal == 0, !menuOpen else { return }
        if !safeToUnplug.isEmpty {
            Notifier.post("eject-done-\(UUID().uuidString)", title: "Safe to unplug", body: Self.list(safeToUnplug))
            safeToUnplug = []
        }
        for v in ejectList {
            guard case .busy(let b) = ejectStates[v.path] else { continue }
            let who = b.apps.isEmpty ? "macOS" : Self.list(b.apps)
            Notifier.post("eject-busy-\(v.path)", title: "\(v.name) wasn’t ejected",
                          body: "\(who) \(b.apps.count > 1 ? "are" : "is") using it. Open SSD Pety in the menu bar to choose what to do.")
        }
    }

    func menuOpened() { menuOpen = true }

    /// Called when the menu bar window closes. Only writes what actually changes,
    /// so closing never makes views redraw for nothing.
    func menuClosed() {
        menuOpen = false
        if !safeToUnplug.isEmpty { safeToUnplug = [] }
        if justUpdated != nil { justUpdated = nil }
        for (path, state) in ejectStates {
            if case .confirmForce(let b) = state { ejectStates[path] = .busy(b) }
        }
    }

    static func list(_ names: [String]) -> String {
        ListFormatter.localizedString(byJoining: names)
    }
}
