import AppKit
import SwiftUI
import CatalogCore

/// Development aid, not used in normal runs:
///   SSDCatalog --dashboard --snapshot /tmp/shots
/// saves a picture of each dashboard screen, dark and light, then quits.
@MainActor
enum DevSnapshots {
    static func run(to dir: URL) {
        let model = AppModel.shared
        model.config.localOnly = true // in memory only, so the dashboard shows instead of onboarding
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let hosting = NSHostingView(rootView: DashboardView().environment(model))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 840),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "SSD Catalog"
        w.contentView = hosting
        w.isReleasedWhenClosed = false
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
        Task {
            try? await Task.sleep(for: .seconds(4))
            var routes: [(String, Route)] = [("overview", .overview), ("drives", .allDrives), ("space", .findSpace), ("cleanup", .cleanUp)]
            if let d = model.drives.first {
                let top = model.children(of: d.id, path: "").first(where: { $0.folders > 0 }) ?? model.children(of: d.id, path: "").first
                let sub = top.flatMap { model.children(of: d.id, path: $0.path).first }
                routes.append(("drive", .drive(id: d.id, path: sub?.path ?? top?.path ?? "")))
            }
            for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                NSApp.appearance = NSAppearance(named: look)
                for (page, r) in routes {
                    model.go(r)
                    try? await Task.sleep(for: .seconds(1.5))
                    save(dir.appendingPathComponent("\(page)-\(name).png"))
                }
                if let word = model.folders.values.first?.first.map({ Tokenizer.words($0.name).first ?? $0.name }) {
                    model.searchText = word
                    model.showSearch = true
                    try? await Task.sleep(for: .seconds(1.5))
                    save(dir.appendingPathComponent("search-\(name).png"))
                    model.showSearch = false
                }
            }
            NSApp.terminate(nil)
        }
    }

    private static var window: NSWindow?

    private static func save(_ url: URL) {
        guard let w = window,
              let v = w.contentView?.superview ?? w.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
