import AppKit
import DiskArbitration
import IOKit
import Darwin

/// What is keeping a drive from ejecting.
struct EjectBlock: Equatable, Sendable {
    /// Apps you can quit, by name, with their process IDs.
    var apps: [String] = []
    var appPIDs: [pid_t] = []
    /// A macOS service holding the drive (Spotlight, Quick Look…), if one could be named.
    var system: String?
}

/// Ejects drives the way Finder does, and finds out what is holding one that won't go.
enum Ejector {
    enum Outcome: Sendable, Equatable {
        case ejected
        case busy
        case failed(String)
    }

    /// kDAReturnBusy: err_local | err_local_diskarbitration | 0x02.
    private static let busyStatus = Int32(bitPattern: 0xF8DA_0002)

    private final class Box: @unchecked Sendable {
        let done: (Int32, String?) -> Void
        init(_ done: @escaping (Int32, String?) -> Void) { self.done = done }
    }

    /// Unmounts every volume on the drive that `url` is on, then ejects the drive,
    /// so it can be unplugged. `force` unmounts even if files are open.
    static func eject(_ url: URL, force: Bool) async -> Outcome {
        let queue = DispatchQueue(label: "ssdcatalog.eject")
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return .failed("macOS couldn’t start the eject.") }
        guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) else {
            // Already gone (for example, another volume on the same drive was ejected first).
            return FileManager.default.fileExists(atPath: url.path) ? .failed("macOS couldn’t find this drive.") : .ejected
        }
        DASessionSetDispatchQueue(session, queue)
        defer { DASessionSetDispatchQueue(session, nil) }
        // For APFS the volume's whole disk is a virtual container; the drive you
        // unplug is the physical disk under it. Unmount both, eject the physical one.
        let whole = DADiskCopyWholeDisk(disk) ?? disk
        let physical = physicalDisk(under: disk, session: session) ?? whole
        var targets = [whole]
        if bsdName(physical) != bsdName(whole) { targets.append(physical) }

        var options = DADiskUnmountOptions(kDADiskUnmountOptionWhole)
        if force { options |= DADiskUnmountOptions(kDADiskUnmountOptionForce) }
        for target in targets {
            let (status, message) = await run { ctx, callback in DADiskUnmount(target, options, callback, ctx) }
            if status != 0 {
                return status == busyStatus ? .busy : .failed(message ?? "macOS couldn’t eject this drive.")
            }
        }
        // Unmounted: it is safe to unplug even if the eject that powers it down fails.
        _ = await run { ctx, callback in DADiskEject(physical, DADiskEjectOptions(kDADiskEjectOptionDefault), callback, ctx) }
        return .ejected
    }

    private static func bsdName(_ disk: DADisk) -> String {
        DADiskGetBSDName(disk).map { String(cString: $0) } ?? ""
    }

    /// The outermost whole disk above the volume in the I/O registry: the physical
    /// drive, even when the volume sits in an APFS container.
    private static func physicalDisk(under disk: DADisk, session: DASession) -> DADisk? {
        var entry = DADiskCopyIOMedia(disk)
        guard entry != 0 else { return nil }
        var outermost: String?
        while true {
            var parent: io_registry_entry_t = 0
            let ok = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS
            IOObjectRelease(entry)
            guard ok else { break }
            entry = parent
            if IOObjectConformsTo(entry, "IOMedia") != 0,
               let whole = IORegistryEntryCreateCFProperty(entry, "Whole" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool, whole,
               let name = IORegistryEntryCreateCFProperty(entry, "BSD Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
                outermost = name
            }
        }
        guard let outermost else { return nil }
        return DADiskCreateFromBSDName(kCFAllocatorDefault, session, outermost)
    }

    private static func run(_ start: (UnsafeMutableRawPointer, @escaping DADiskUnmountCallback) -> Void) async -> (Int32, String?) {
        await withCheckedContinuation { (cont: CheckedContinuation<(Int32, String?), Never>) in
            let ctx = Unmanaged.passRetained(Box { cont.resume(returning: ($0, $1)) }).toOpaque()
            start(ctx) { _, dissenter, ctx in
                guard let ctx else { return }
                let box = Unmanaged<Box>.fromOpaque(ctx).takeRetainedValue()
                if let dissenter {
                    box.done(DADissenterGetStatus(dissenter), DADissenterGetStatusString(dissenter) as String?)
                } else {
                    box.done(0, nil)
                }
            }
        }
    }

    // MARK: Who is using it

    /// Names of macOS background processes people would recognise.
    private static let systemNames: [String: String] = [
        "mds": "Spotlight", "mds_stores": "Spotlight", "mdworker": "Spotlight", "mdworker_shared": "Spotlight",
        "quicklookd": "Quick Look", "QuickLookUIService": "Quick Look", "photoanalysisd": "Photos",
        "backupd": "Time Machine", "fseventsd": "macOS", "revisiond": "macOS",
    ]

    /// Apps (and macOS services) with files open on the volume. Apps are found by
    /// walking up from each process, so a shell in Terminal counts as Terminal.
    static func holders(of url: URL) -> EjectBlock {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        // A mount point as the argument lists every file open on that volume.
        task.arguments = ["-w", "-F", "pc", url.path]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return EjectBlock() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        var processes: [(pid_t, String)] = []
        var pid: pid_t = 0
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if line.hasPrefix("p") { pid = pid_t(line.dropFirst()) ?? 0 }
            else if line.hasPrefix("c"), pid > 0 { processes.append((pid, String(line.dropFirst()))) }
        }

        var block = EjectBlock()
        let me = getpid()
        for (pid, command) in processes where pid != me {
            if let app = owningApp(pid), app.processIdentifier != me {
                if !block.appPIDs.contains(app.processIdentifier) {
                    block.appPIDs.append(app.processIdentifier)
                    block.apps.append(app.localizedName ?? command)
                }
            } else if block.system == nil {
                block.system = systemNames[command] ?? "macOS"
            }
        }
        return block
    }

    /// The app a process belongs to: itself, or the nearest parent that is an app.
    private static func owningApp(_ pid: pid_t) -> NSRunningApplication? {
        var p = pid
        for _ in 0..<12 where p > 1 {
            if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular { return app }
            p = parent(of: p)
        }
        return nil
    }

    private static func parent(of pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }
}
