import AppKit
import CatalogCore

extension AppModel {
    // MARK: Plug in / eject

    func volumeMounted(_ url: URL) {
        Task {
            let info = await Task.detached(priority: .utility) { VolumeInspector.inspect(url) }.value
            guard let info else { return }
            // Ejectable from the menu bar whether or not it is catalogued.
            if EjectVolume.isEjectable(info), FileManager.default.fileExists(atPath: url.path) {
                ejectables[url.path] = EjectVolume(info)
            }
            if let reason = info.exclusion {
                NSLog("SSD Pety: not tracking \(info.name) (\(reason))")
                return
            }
            if mounted.values.contains(where: { $0.volume.url == url }) { return }
            attach(info, id: identify(info))
        }
    }

    /// Finds the catalog entry for a volume. A drive is recognised by its volume
    /// UUID; if that is new but the hardware serial matches a known drive, the
    /// drive was probably reformatted, so we ask whether it is the same drive.
    private func identify(_ v: VolumeInfo) -> String {
        if !v.uuid.isEmpty, let d = state.drives.values.first(where: { $0.volumeUUID.caseInsensitiveCompare(v.uuid) == .orderedSame }) {
            return d.id
        }
        if state.drives[v.newDriveId] != nil { return v.newDriveId }
        if !v.serial.isEmpty, !state.ambiguousSerials.contains(v.serial) {
            let matches = state.drives.values.filter { $0.hwSerial == v.serial && mounted[$0.id] == nil && !$0.ignored }
            if matches.count == 1, let old = matches.first {
                if askSameDrive(new: v, old: old) { return old.id }
                state.ambiguousSerials.insert(v.serial)
                saveState()
            } else if matches.count > 1 {
                state.ambiguousSerials.insert(v.serial)
                saveState()
            }
        }
        return v.newDriveId
    }

    private func askSameDrive(new v: VolumeInfo, old: DriveRecord) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Is “\(v.name)” the same drive as “\(old.name)”?"
        alert.informativeText = "It has the same hardware as “\(old.name)” but a new format. If it was erased and reused, keep it as the same drive so its history stays together. Its folder list will be replaced with what’s on it now."
        alert.addButton(withTitle: "Same Drive")
        alert.addButton(withTitle: "Add as New Drive")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func attach(_ v: VolumeInfo, id: String) {
        if state.localIgnored.contains(id) || state.drives[id]?.ignored == true { return }
        let now = unixNow()
        var d = state.drives[id] ?? DriveRecord(id: id)
        let reformatted = !d.volumeUUID.isEmpty && d.volumeUUID != v.uuid
        d.name = v.name
        d.volumeUUID = v.uuid
        d.hwSerial = v.serial
        d.fsType = v.fsType
        d.capacity = v.capacity
        d.used = v.used
        d.state = "plugged"
        d.deviceId = me
        d.deviceName = config.deviceName
        d.pluggedAt = now
        d.lastSeenAt = now
        state.drives[id] = d
        saveState()
        mounted[id] = MountedDrive(driveId: id, volume: v)
        enqueue(.mount(driveId: id, info: v.info, at: now))
        startWatching(id)
        scan(id, full: reformatted)
    }

    func volumeWillUnmount(_ url: URL) {
        guard let id = mountedId(for: url) else { return }
        stopWatching(id)
        scanFlags[id]?.cancel()
    }

    func volumeUnmounted(_ url: URL) {
        ejectables[url.path] = nil
        ejectStates[url.path] = nil
        guard let id = mountedId(for: url), let m = mounted[id] else { return }
        stopWatching(id)
        scanFlags[id]?.cancel()
        mounted[id] = nil
        let now = unixNow()
        if var d = state.drives[id] {
            d.state = "unplugged"
            d.lastSeenAt = now
            state.drives[id] = d
            saveState()
        }
        enqueue(.unmount(driveId: id, used: m.volume.used, at: now))
    }

    func volumeRenamed(_ old: URL, _ new: URL) {
        if var v = ejectables.removeValue(forKey: old.path) {
            v.url = new
            v.name = new.lastPathComponent
            ejectables[new.path] = v
        }
        ejectStates[old.path] = nil
        guard let id = mountedId(for: old), var m = mounted[id] else { return }
        stopWatching(id)
        m.volume.url = new
        m.volume.name = new.lastPathComponent
        mounted[id] = m
        if var d = state.drives[id] { d.name = m.volume.name; state.drives[id] = d; saveState() }
        enqueue(.mount(driveId: id, info: m.volume.info, at: unixNow()))
        startWatching(id)
        rebuildAfterRename()
    }

    private func rebuildAfterRename() { foldersChanged() }

    private func mountedId(for url: URL) -> String? {
        mounted.first { $0.value.volume.url.standardizedFileURL.path == url.standardizedFileURL.path }?.key
    }

    /// After launch: drives this Mac had marked as plugged in that aren't mounted any more.
    func reconcileUnplugged() {
        let now = unixNow()
        for d in state.drives.values where d.isPlugged && mounted[d.id] == nil && (d.deviceId == me || d.deviceId.isEmpty) {
            var u = d
            u.state = "unplugged"
            state.drives[d.id] = u
            enqueue(.unmount(driveId: d.id, used: d.used, at: now))
        }
        saveState()
    }

    func willSleep() {
        // The drives stay "plugged in" while the Mac sleeps; the server only learns the Mac is asleep.
        guard let client else { return }
        Task { try? await client.heartbeat(state: "asleep") }
    }

    func didWake() {
        restartPull()
        if let client { Task { try? await client.heartbeat(state: "awake") } }
        // Drives unplugged during sleep are reported by didUnmount; new ones by didMount.
        monitor.rescanMounted()
        for id in mounted.keys { scheduleRescan(id, after: 30) }
    }

    // MARK: Never track

    func setIgnored(_ id: String, _ ignored: Bool) {
        if ignored {
            state.localIgnored.insert(id)
            stopWatching(id)
            scanFlags[id]?.cancel()
            mounted[id] = nil
        } else {
            state.localIgnored.remove(id)
        }
        if var d = state.drives[id] { d.ignored = ignored; state.drives[id] = d }
        saveState()
        enqueue(.ignore(driveId: id, ignored: ignored))
        foldersChanged()
        if !ignored { monitor.rescanMounted() }
    }

    // MARK: Live updates

    func startWatching(_ id: String) {
        guard let m = mounted[id] else { return }
        watchers[id]?.stop()
        watchers[id] = LiveWatcher(url: m.volume.url, latency: 5) { [weak self] in
            MainActor.assumeIsolated { self?.folderChanged(on: id) }
        }
    }

    func stopWatching(_ id: String) {
        watchers[id]?.stop()
        watchers[id] = nil
        rescanTimers[id]?.cancel()
        rescanTimers[id] = nil
    }

    private func folderChanged(on id: String) {
        // At most one rescan every 15 seconds while the drive is busy (a minute
        // on battery). A rescan only lists folders whose date changed.
        let minGap: TimeInterval = SystemInfo.onACPower || !config.pauseOnBattery ? 15 : 60
        let since = lastScanEnd[id].map { Date().timeIntervalSince($0) } ?? minGap
        scheduleRescan(id, after: max(5, minGap - since))
    }

    func scheduleRescan(_ id: String, after seconds: TimeInterval) {
        guard rescanTimers[id] == nil else { return }
        rescanTimers[id] = Task {
            try? await Task.sleep(for: .seconds(seconds))
            rescanTimers[id] = nil
            if !Task.isCancelled { scan(id) }
        }
    }

    // MARK: Scanning

    /// Indexes a mounted drive. Incremental unless `full`: folders whose
    /// modified date hasn't changed reuse what was found last time.
    func scan(_ id: String, full: Bool = false) {
        guard let m = mounted[id] else { return }
        if scanFlags[id] != nil { rescanPending.insert(id); return }
        let flag = CancelFlag()
        scanFlags[id] = flag
        scanProgress[id] = 0
        let store = self.store
        let weekly = config.weeklyRescan && SystemInfo.onACPower
        let root = m.volume.url

        Task {
            let result = await Task.detached(priority: .background) { () -> ScanResult? in
                var cache = full ? nil : store.loadScanCache(id)
                let lastFull = cache?.lastFullScan ?? 0
                // A full rescan once a week, only on power, catches changes that don't touch folder dates.
                let doFull = full || cache == nil || (weekly && unixNow() - lastFull > 7 * 86400)
                if doFull { cache = nil }
                let scanner = FolderScanner(root: root, cache: cache, isCancelled: { flag.isCancelled }, progress: { n in
                    Task { @MainActor in if AppModel.shared.scanProgress[id] != nil { AppModel.shared.scanProgress[id] = n } }
                })
                guard var r = try? scanner.scan() else { return nil }
                r.cache.lastFullScan = doFull ? unixNow() : lastFull
                store.saveScanCache(id, r.cache)
                store.saveFolders(id, r.folders)
                return r
            }.value

            scanFlags[id] = nil
            scanProgress[id] = nil
            lastScanEnd[id] = Date()
            if let result, !flag.isCancelled { finishScan(id, result) }
            if rescanPending.remove(id) != nil, mounted[id] != nil { scan(id) }
        }
    }

    private func finishScan(_ id: String, _ r: ScanResult) {
        let changed = folders[id] != r.folders
        folders[id] = r.folders
        var used: Int64 = 0
        if var m = mounted[id], let fresh = VolumeInspector.inspect(m.volume.url) {
            m.volume.capacity = fresh.capacity
            m.volume.used = fresh.used
            used = fresh.used
            mounted[id] = m
        }
        if var d = state.drives[id] {
            if used > 0 { d.used = used }
            d.indexedAt = unixNow()
            d.folderCount = Int64(r.folders.count)
            d.lastSeenAt = unixNow()
            state.drives[id] = d
            saveState()
        }
        if changed || (state.drives[id]?.revision ?? 0) == 0 {
            enqueue(.snapshot(driveId: id))
            foldersChanged()
        }
    }

    func rescanNow(_ id: String) { scan(id, full: true) }

    // MARK: Review marks and deleting

    func setMark(_ driveId: String, _ path: String, size: Int64, _ action: MarkRecord.Action) {
        let m = MarkRecord(driveId: driveId, path: path, action: action, size: size, byDevice: me, byName: config.deviceName, at: unixNow())
        if action == .none { state.marks[m.key] = nil } else { state.marks[m.key] = m }
        saveState()
        catalogVersion += 1
        enqueue(.mark(m))
    }

    /// Moves folders marked for deletion to the drive's Trash. Only for drives
    /// plugged into this Mac. Returns how many were moved and what failed.
    func moveToTrash(_ items: [CleanupItem]) -> (moved: Int, failed: [String]) {
        var moved = 0
        var failed: [String] = []
        var touched: Set<String> = []
        for item in items {
            guard let m = mounted[item.driveId] else { failed.append(item.name + " (drive not plugged in)"); continue }
            let url = m.volume.url.appendingPathComponent(item.path, isDirectory: true)
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                moved += 1
                touched.insert(item.driveId)
                setMark(item.driveId, item.path, size: item.size, .none)
            } catch {
                if !FileManager.default.fileExists(atPath: url.path) {
                    setMark(item.driveId, item.path, size: item.size, .none)
                } else {
                    failed.append(item.name + " – " + error.localizedDescription)
                }
            }
        }
        for id in touched { scan(id) }
        return (moved, failed)
    }

    func revealInFinder(_ driveId: String, _ path: String) {
        guard let m = mounted[driveId] else { return }
        let url = path.isEmpty ? m.volume.url : m.volume.url.appendingPathComponent(path, isDirectory: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
