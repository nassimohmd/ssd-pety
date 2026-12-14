import Foundation
import CoreServices

/// Tells us when folders change on a mounted drive, using FSEvents (the same
/// mechanism Spotlight and Time Machine use). macOS batches the events, so
/// this costs next to nothing while the drive is idle.
final class LiveWatcher {
    private var stream: FSEventStreamRef?
    private let root: String
    private let handler: () -> Void

    init?(url: URL, latency: TimeInterval = 10, handler: @escaping () -> Void) {
        self.root = url.path
        self.handler = handler
        var ctx = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        ctx.info = Unmanaged.passUnretained(self).toOpaque()
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<LiveWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String]) ?? []
            if list.contains(where: { watcher.isVisibleChange($0) }) || list.count < count {
                watcher.handler()
            }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &ctx, [url.path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, DispatchQueue.main)
        FSEventStreamStart(s)
    }

    /// Ignores churn in hidden folders (.Spotlight-V100, .fseventsd, .Trashes…).
    private func isVisibleChange(_ path: String) -> Bool {
        guard path.hasPrefix(root) else { return true }
        let rel = path.dropFirst(root.count)
        return !rel.split(separator: "/").contains(where: { $0.hasPrefix(".") })
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }
}
