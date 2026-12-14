import AppKit
import DiskArbitration
import IOKit
import CatalogCore

/// What this Mac knows about a mounted volume.
struct VolumeInfo: Sendable {
    var url: URL
    var name: String
    var uuid: String
    var serial: String
    var fsType: String
    var capacity: Int64
    var used: Int64
    var protocolName: String
    var model: String
    var isInternal: Bool
    var isLocal: Bool
    var rootEntries: [String]
    /// Why the volume isn't tracked, or nil if it is.
    var exclusion: String?

    var info: DriveInfo {
        DriveInfo(name: name, volumeUUID: uuid, hwSerial: serial, fsType: fsType, capacity: capacity, used: used)
    }

    /// The catalog ID used the first time a drive is seen. It's derived from the
    /// volume so two Macs that see a new drive at the same time agree on it.
    var newDriveId: String {
        if !uuid.isEmpty { return uuid.lowercased() }
        if !serial.isEmpty { return "hw-" + serial.lowercased() }
        return "vol-" + name.lowercased().replacingOccurrences(of: " ", with: "-") + "-\(capacity)"
    }
}

enum VolumeInspector {
    /// Folders found at the root of camera cards (SD, CFexpress) rather than working drives.
    static let cardRootNames: Set<String> = ["DCIM", "PRIVATE", "MISC", "AVF_INFO", "M4ROOT", "CLIP", "XDROOT", "BPAV", "MP_ROOT"]

    static func inspect(_ url: URL) -> VolumeInfo? {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeUUIDStringKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeIsInternalKey, .volumeIsLocalKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
        let capacity = Int64(v.volumeTotalCapacity ?? 0)
        let available = Int64(v.volumeAvailableCapacity ?? 0)

        var info = VolumeInfo(url: url, name: v.volumeName ?? url.lastPathComponent, uuid: v.volumeUUIDString ?? "", serial: "",
                              fsType: fsTypeName(url), capacity: capacity, used: max(0, capacity - available),
                              protocolName: "", model: "", isInternal: v.volumeIsInternal ?? false, isLocal: v.volumeIsLocal ?? true,
                              rootEntries: [], exclusion: nil)

        if let session = DASessionCreate(kCFAllocatorDefault),
           let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) {
            if let desc = DADiskCopyDescription(disk) as NSDictionary? {
                info.protocolName = (desc[kDADiskDescriptionDeviceProtocolKey as String] as? String) ?? ""
                info.model = ((desc[kDADiskDescriptionDeviceModelKey as String] as? String) ?? "").trimmingCharacters(in: .whitespaces)
                if let onBoard = desc[kDADiskDescriptionDeviceInternalKey as String] as? Bool { info.isInternal = info.isInternal || onBoard }
                if let network = desc[kDADiskDescriptionVolumeNetworkKey as String] as? Bool, network { info.isLocal = false }
            }
            info.serial = hardwareSerial(disk)
        }
        info.rootEntries = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }
        info.exclusion = exclusionReason(info)
        return info
    }

    static func exclusionReason(_ v: VolumeInfo) -> String? {
        let path = v.url.path
        if !path.hasPrefix("/Volumes/") { return "system volume" }
        if !v.isLocal { return "network volume" }
        if v.isInternal { return "internal disk" }
        if v.capacity <= 0 { return "empty volume" }
        let proto = v.protocolName.lowercased(), model = v.model.lowercased()
        if proto.contains("virtual") || model.contains("disk image") { return "disk image" }
        if proto.contains("secure digital") || model.contains("sd card") || model.contains("sdxc") || model.contains("card reader") || model.contains("cardreader") {
            return "SD card"
        }
        if path.contains("/.timemachine") || v.name.hasPrefix("Backups of ") || v.rootEntries.contains("Backups.backupdb")
            || FileManager.default.fileExists(atPath: path + "/.com.apple.TimeMachine.SnapshotHistory.plist") {
            return "Time Machine"
        }
        let fs = v.fsType.lowercased()
        if (fs == "exfat" || fs == "msdos"), !v.rootEntries.isEmpty, v.rootEntries.allSatisfy({ cardRootNames.contains($0.uppercased()) }) {
            return "camera card"
        }
        return nil
    }

    static func fsTypeName(_ url: URL) -> String {
        var st = statfs()
        guard statfs(url.path, &st) == 0 else { return "" }
        return withUnsafePointer(to: &st.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
    }

    /// The drive's hardware serial number, from the USB / Thunderbolt / NVMe device it sits on.
    static func hardwareSerial(_ disk: DADisk) -> String {
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return "" }
        defer { IOObjectRelease(media) }
        let opts = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        for key in ["USB Serial Number", "kUSBSerialNumberString", "Serial Number"] {
            if let v = IORegistryEntrySearchCFProperty(media, kIOServicePlane, key as CFString, kCFAllocatorDefault, opts),
               let s = v as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if isUsableSerial(t) { return t }
            }
        }
        return ""
    }

    /// Rejects placeholder serials such as "000000000000" or "0123456789ABCDEF".
    static func isUsableSerial(_ s: String) -> Bool {
        guard s.count >= 6 else { return false }
        if Set(s).count <= 2 { return false }
        let placeholders = ["0123456789abcdef", "123456789", "0123456789", "000000000001", "default string", "none"]
        return !placeholders.contains(s.lowercased())
    }
}

private func volumeURL(_ n: Notification, _ key: String = NSWorkspace.volumeURLUserInfoKey) -> URL? {
    n.userInfo?[key] as? URL
}

/// Watches drives being plugged in, ejected, renamed, and the Mac sleeping.
/// Everything is event driven: nothing polls.
@MainActor
final class VolumeMonitor {
    var onMount: (URL) -> Void = { _ in }
    var onWillUnmount: (URL) -> Void = { _ in }
    var onUnmount: (URL) -> Void = { _ in }
    var onRename: (_ old: URL, _ new: URL) -> Void = { _, _ in }
    var onSleep: () -> Void = {}
    var onWake: () -> Void = {}
    private var tokens: [NSObjectProtocol] = []

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        tokens.append(nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] n in
            guard let u = volumeURL(n) else { return }
            MainActor.assumeIsolated { self?.onMount(u) }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main) { [weak self] n in
            guard let u = volumeURL(n) else { return }
            MainActor.assumeIsolated { self?.onWillUnmount(u) }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] n in
            guard let u = volumeURL(n) else { return }
            MainActor.assumeIsolated { self?.onUnmount(u) }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.didRenameVolumeNotification, object: nil, queue: .main) { [weak self] n in
            guard let new = volumeURL(n), let old = volumeURL(n, NSWorkspace.oldVolumeURLUserInfoKey) else { return }
            MainActor.assumeIsolated { self?.onRename(old, new) }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onSleep() }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onWake() }
        })
        rescanMounted()
    }

    /// Reports every volume that is mounted right now.
    func rescanMounted() {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        for u in urls where u.path.hasPrefix("/Volumes/") { onMount(u) }
    }
}
