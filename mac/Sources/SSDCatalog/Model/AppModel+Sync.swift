import Foundation
import CatalogCore

/// Sync: everything is written to a local queue first (outbox.json) and sent in
/// order when the server can be reached. Changes from other Macs arrive through
/// a long-poll request that the server answers as soon as something changes.
extension AppModel {
    func startSync() {
        guard config.isRegistered else { syncStatus = .local; return }
        client = SyncClient(serverURL: config.serverURL, token: config.token)
        syncStatus = .connecting
        kickFlush()
        restartPull()
    }

    func stopSync() {
        flushTask?.cancel(); flushTask = nil
        pullTask?.cancel(); pullTask = nil
        client = nil
    }

    /// Connects this Mac to the team server with the shared team key.
    func connect(server: String, teamKey: String, macName: String) async throws {
        guard SyncClient.normalize(server) != nil else { throw SyncError.badURL }
        let c = SyncClient(serverURL: server, token: "")
        try await c.health()
        let r = try await c.register(teamKey: teamKey, name: macName, userName: SystemInfo.userName, machineId: SystemInfo.machineID)
        stopSync()
        config.serverURL = server
        config.token = r.token
        config.deviceId = r.deviceId
        config.deviceName = macName
        config.localOnly = false
        saveConfig()
        // Drives this Mac logged before it had an ID now belong to it.
        for (id, d) in state.drives where d.isPlugged && (d.deviceId.isEmpty || mounted[id] != nil) {
            var u = d; u.deviceId = r.deviceId; u.deviceName = macName; state.drives[id] = u
        }
        // Upload every drive this Mac has indexed.
        for id in mounted.keys { enqueue(.snapshot(driveId: id)) }
        saveState()
        startSync()
    }

    func disconnect() {
        stopSync()
        config.token = ""
        config.deviceId = ""
        saveConfig()
        syncStatus = .local
    }

    // MARK: Outbox

    func enqueue(_ op: OutboxOp) {
        if let f = inFlight, outbox.first == f {
            // Leave the request that's being sent alone; merge into the rest.
            var rest = Array(outbox.dropFirst())
            CatalogCore.enqueue(op, into: &rest)
            outbox = [f] + rest
        } else {
            CatalogCore.enqueue(op, into: &outbox)
        }
        store.saveOutbox(outbox)
        pendingUploads = outbox.count
        kickFlush()
    }

    func kickFlush() {
        guard client != nil, flushTask == nil else { return }
        flushTask = Task {
            await flushLoop()
            flushTask = nil
        }
    }

    private func flushLoop() async {
        var delay = 2.0
        while let op = outbox.first, let client, !Task.isCancelled {
            inFlight = op
            do {
                try await perform(op, client)
                inFlight = nil
                if outbox.first == op { outbox.removeFirst() }
                store.saveOutbox(outbox)
                pendingUploads = outbox.count
                delay = 2
                if syncStatus != .online { syncStatus = .online }
            } catch SyncError.unauthorized {
                inFlight = nil
                syncStatus = .unauthorized
                Notifier.problem("auth", title: "SSD Catalog can’t sync",
                                 body: "The server no longer accepts this Mac. Reconnect it in Settings › Server.")
                return
            } catch SyncError.http(let code, let msg) where (400..<500).contains(code) && code != 408 && code != 429 {
                // The server refused this request for good; drop it so the queue keeps moving.
                inFlight = nil
                NSLog("SSD Catalog: server refused \(op): \(code) \(msg)")
                if outbox.first == op { outbox.removeFirst() }
                store.saveOutbox(outbox)
                pendingUploads = outbox.count
            } catch {
                inFlight = nil
                if Task.isCancelled { return }
                syncStatus = .offline(error.localizedDescription)
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 300)
            }
        }
    }

    private func perform(_ op: OutboxOp, _ client: SyncClient) async throws {
        switch op {
        case .mount(let id, let info, let at):
            let rec = try await client.mount(driveId: id, info: info, at: at)
            merge(rec)
        case .unmount(let id, let used, let at):
            let rec = try await client.unmount(driveId: id, used: used, at: at)
            merge(rec)
        case .snapshot(let id):
            guard let d = state.drives[id], let list = folders[id] ?? store.loadFolders(id) else { return }
            let info = mounted[id]?.volume.info
                ?? DriveInfo(name: d.name, volumeUUID: d.volumeUUID, hwSerial: d.hwSerial, fsType: d.fsType, capacity: d.capacity, used: d.used)
            let body = SnapshotBody(drive: info, scannedAt: d.indexedAt > 0 ? d.indexedAt : unixNow(), folders: list)
            let rec = try await client.putSnapshot(driveId: id, body: body)
            state.folderRevisions[id] = rec.revision
            merge(rec)
        case .mark(let m):
            let rec = try await client.putMark(m)
            if rec.action == .none { state.marks[rec.key] = nil } else { state.marks[rec.key] = rec }
            saveState()
        case .ignore(let id, let ignored):
            let rec = try await client.setIgnored(driveId: id, ignored: ignored)
            merge(rec)
        case .heartbeat(let s):
            try await client.heartbeat(state: s)
        }
    }

    /// Takes a drive record from the server, keeping what this Mac knows better.
    private func merge(_ rec: DriveRecord) {
        var r = rec
        if let local = state.drives[rec.id] {
            if rec.seq < local.seq { return }
            // While plugged in here, this Mac is the authority on its state.
            if mounted[rec.id] != nil { r.state = "plugged"; r.deviceId = local.deviceId.isEmpty ? r.deviceId : local.deviceId }
            if state.localIgnored.contains(rec.id) { r.ignored = true }
        }
        state.drives[rec.id] = r
        saveState()
    }

    // MARK: Changes from other Macs

    func restartPull() {
        pullTask?.cancel()
        guard client != nil else { return }
        pullTask = Task { await pullLoop() }
    }

    private func pullLoop() async {
        var delay = 2.0
        var wait = 0
        while !Task.isCancelled, let client {
            do {
                let ch = try await client.changes(since: state.seq, wait: wait)
                if Task.isCancelled { return }
                apply(ch)
                if outbox.isEmpty { syncStatus = .online }
                delay = 2
                wait = 50
                await downloadStaleFolders(client)
            } catch SyncError.unauthorized {
                syncStatus = .unauthorized
                return
            } catch {
                if Task.isCancelled { return }
                syncStatus = .offline(error.localizedDescription)
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 120)
                wait = 0
                kickFlush()
            }
        }
    }

    private func apply(_ ch: ChangesResponse) {
        var marksChanged = false
        for d in ch.drives { merge(d) }
        for m in ch.marks {
            if m.action == .none { if state.marks.removeValue(forKey: m.key) != nil { marksChanged = true } }
            else { state.marks[m.key] = m; marksChanged = true }
        }
        for dev in ch.devices { state.devices[dev.id] = dev }
        state.seq = max(state.seq, ch.seq)
        saveState()
        if marksChanged || !ch.drives.isEmpty { catalogVersion += 1 }
    }

    /// Fetches folder lists that other Macs updated.
    private func downloadStaleFolders(_ client: SyncClient) async {
        let stale = state.drives.values.filter { d in
            !d.ignored && d.revision > 0 && d.revision > (state.folderRevisions[d.id] ?? 0) && mounted[d.id] == nil
        }
        var changed = false
        for d in stale {
            guard !Task.isCancelled else { return }
            do {
                let list = try await client.folders(driveId: d.id)
                store.saveFolders(d.id, list)
                folders[d.id] = list
                state.folderRevisions[d.id] = d.revision
                changed = true
            } catch {
                NSLog("SSD Catalog: couldn’t download folders for \(d.name): \(error.localizedDescription)")
            }
        }
        if changed { saveState(); foldersChanged() }
    }
}
