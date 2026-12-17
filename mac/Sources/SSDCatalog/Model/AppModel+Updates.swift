import Foundation
import CatalogCore

/// Where an update stands. New versions come from the team's own server
/// (uploaded with scripts/release.sh), so there's nothing to set up per Mac.
enum UpdatePhase: Equatable {
    case idle
    case checking
    case upToDate
    case available(ReleaseInfo)
    /// Update was pressed while a drive is indexing or ejecting; starts when it's done.
    case waiting(ReleaseInfo)
    case downloading(ReleaseInfo, Double)
    case installing(ReleaseInfo)
    case failed(String, ReleaseInfo?)

    var release: ReleaseInfo? {
        switch self {
        case .available(let r), .waiting(let r), .downloading(let r, _), .installing(let r): return r
        case .failed(_, let r): return r
        default: return nil
        }
    }

    var isBusy: Bool {
        switch self {
        case .waiting, .downloading, .installing: return true
        default: return false
        }
    }
}

extension AppModel {
    static let updateCheckInterval: Duration = .seconds(4 * 3600)

    var currentVersion: String { Installer.version }
    var currentBuild: Int { Installer.build }

    /// Notices a just-installed update, then checks now and every few hours.
    func startUpdates() {
        let build = currentBuild
        if config.lastRunBuild > 0, build > config.lastRunBuild {
            let r = ReleaseInfo(version: currentVersion, build: build, notes: config.updateNotes, publishedAt: config.updateDate)
            justUpdated = r
            whatsNew = r
        }
        if config.lastRunBuild != build {
            config.lastRunBuild = build
            saveConfig()
        }
        updateLoop?.cancel()
        updateLoop = Task {
            try? await Task.sleep(for: .seconds(20))
            while !Task.isCancelled {
                if config.autoCheckUpdates { await checkForUpdates(manual: false) }
                try? await Task.sleep(for: Self.updateCheckInterval)
            }
        }
    }

    /// Asks the server for the newest version. Quiet unless `manual`.
    func checkForUpdates(manual: Bool) async {
        guard !update.isBusy else { return }
        guard let client else {
            if manual { update = .failed("Updates come from your team’s server. Connect in Settings › Server.", nil) }
            return
        }
        let previous = update
        if manual { update = .checking }
        do {
            let latest = try await client.latestRelease()
            lastUpdateCheck = Date()
            if let latest, latest.build > currentBuild {
                if !update.isBusy { update = .available(latest) }
            } else {
                update = .upToDate
            }
        } catch {
            update = manual ? .failed("Couldn’t check for updates. \(error.localizedDescription)", nil) : previous
        }
    }

    /// Download, check, swap and reopen. Waits for indexing or ejecting first.
    func installUpdate() {
        guard let release = update.release, !update.isBusy else { return }
        Task { await runUpdate(release) }
    }

    private var busyForUpdate: Bool { !scanProgress.isEmpty || isEjecting || ejectBatchTotal > 0 }

    private func runUpdate(_ release: ReleaseInfo) async {
        guard let client else { update = .failed("This Mac isn’t connected to a server.", release); return }
        if busyForUpdate {
            update = .waiting(release)
            while busyForUpdate {
                try? await Task.sleep(for: .seconds(2))
                guard case .waiting = update else { return }
            }
        }
        update = .downloading(release, 0)
        let zip = FileManager.default.temporaryDirectory.appendingPathComponent("SSD-Pety-\(release.build).zip")
        do {
            try await client.downloadRelease(build: release.build, to: zip) { fraction in
                Task { @MainActor in
                    let m = AppModel.shared
                    if case .downloading(let r, let old) = m.update, fraction - old >= 0.02 || fraction >= 1 {
                        m.update = .downloading(r, fraction)
                    }
                }
            }
            update = .installing(release)
            // Saved before the swap so the new version can show what changed.
            config.updateNotes = release.notes
            config.updateDate = release.publishedAt
            saveConfig()
            saveState()
            let app = try await Task.detached(priority: .userInitiated) { try Installer.install(zip: zip, release: release) }.value
            try? FileManager.default.removeItem(at: zip)
            Installer.relaunch(app)
        } catch {
            try? FileManager.default.removeItem(at: zip)
            update = .failed(error.localizedDescription, release)
        }
    }

    /// Stops waiting for a drive to finish before updating.
    func cancelWaitingUpdate() {
        if case .waiting(let r) = update { update = .available(r) }
    }
}
