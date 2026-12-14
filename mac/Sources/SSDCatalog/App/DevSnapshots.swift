import AppKit
import SwiftUI
import CatalogCore

/// Development aid, not used in normal runs:
///   SSDCatalog --snapshot /tmp/shots
/// saves a picture of every screen (dashboard pages, each Clean Up tool,
/// search, the menu bar window, Settings tabs and first-run setup), dark and
/// light, then quits. Nothing is written to the app's own data.
@MainActor
enum DevSnapshots {
    /// The Clean Up tool a newly shown Clean Up page starts on.
    static var startTool: CleanupTool = .old

    private static var window: NSWindow?

    static func run(to dir: URL) {
        let model = AppModel.shared
        model.config.localOnly = true // in memory only, so the dashboard shows instead of onboarding
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let hosting = NSHostingView(rootView: DashboardView().environment(model))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        hosting.sizingOptions = [] // keep the window at a fixed size
        let w = makeWindow(size: NSSize(width: 1320, height: 840), title: "SSD Catalog")
        w.contentView = hosting
        w.makeKeyAndOrderFront(nil)
        window = w

        Task {
            try? await Task.sleep(for: .seconds(4))
            var routes: [(String, Route)] = [("01-overview", .overview), ("02-all-drives", .allDrives), ("03-find-space", .findSpace)]
            if let d = model.drives.first {
                let top = model.children(of: d.id, path: "").first(where: { $0.folders > 0 }) ?? model.children(of: d.id, path: "").first
                let sub = top.flatMap { model.children(of: d.id, path: $0.path).first }
                routes.append(("05-drive-root", .drive(id: d.id, path: "")))
                routes.append(("05-drive-folder", .drive(id: d.id, path: sub?.path ?? top?.path ?? "")))
            }
            for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                NSApp.appearance = NSAppearance(named: look)
                w.setContentSize(NSSize(width: 1320, height: 840))

                for (page, r) in routes {
                    model.go(r)
                    try? await Task.sleep(for: .seconds(1.5))
                    save(w, dir.appendingPathComponent("\(page)-\(name).png"))
                }

                // Each Clean Up tool. The page is rebuilt each time so it starts on that tool.
                for (i, tool) in CleanupTool.allCases.enumerated() {
                    startTool = tool
                    model.go(.overview)
                    try? await Task.sleep(for: .seconds(0.3))
                    model.go(.cleanUp)
                    try? await Task.sleep(for: .seconds(1.5))
                    save(w, dir.appendingPathComponent("04-cleanup-\(i + 1)-\(tool.rawValue)-\(name).png"))
                }
                startTool = .old

                if let word = model.folders.values.first?.first.map({ Tokenizer.words($0.name).first ?? $0.name }) {
                    model.go(.overview)
                    model.searchText = word
                    model.showSearch = true
                    try? await Task.sleep(for: .seconds(1.5))
                    save(w, dir.appendingPathComponent("06-search-\(name).png"))
                    model.searchText = "skybrideg" // a typo, to show the forgiving match
                    try? await Task.sleep(for: .seconds(1.5))
                    save(w, dir.appendingPathComponent("06-search-typo-\(name).png"))
                    model.showSearch = false
                    model.searchText = ""
                }

                // The smaller windows, each on its own.
                await shoot(PopoverView().background(Theme.card), size: NSSize(width: 340, height: 520), fit: true,
                            to: dir.appendingPathComponent("07-menu-bar-\(name).png"))
                await shoot(Form { GeneralSettings() }.formStyle(.grouped), size: NSSize(width: 560, height: 440),
                            to: dir.appendingPathComponent("08-settings-general-\(name).png"))
                await shoot(Form { ServerSettings() }.formStyle(.grouped), size: NSSize(width: 560, height: 440),
                            to: dir.appendingPathComponent("08-settings-server-\(name).png"))
                await shoot(Form { DriveSettings() }.formStyle(.grouped), size: NSSize(width: 560, height: 440),
                            to: dir.appendingPathComponent("08-settings-drives-\(name).png"))
                await shoot(OnboardingView(), size: NSSize(width: 760, height: 620),
                            to: dir.appendingPathComponent("09-first-run-setup-\(name).png"))
            }
            NSApp.terminate(nil)
        }
    }

    private static func makeWindow(size: NSSize, title: String) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        w.center()
        return w
    }

    /// Shows a view in its own window, saves it, and closes the window.
    /// With `fit`, the window height follows the view (used for the menu bar window).
    private static func shoot<V: View>(_ view: V, size: NSSize, fit: Bool = false, to url: URL) async {
        let host = NSHostingView(rootView: view.environment(AppModel.shared))
        host.sizingOptions = fit ? [.intrinsicContentSize] : []
        let w = makeWindow(size: size, title: "")
        w.titlebarAppearsTransparent = true
        w.contentView = host
        w.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(1.2))
        if fit {
            let h = min(max(host.fittingSize.height, 200), 900)
            w.setContentSize(NSSize(width: size.width, height: h))
            try? await Task.sleep(for: .seconds(0.5))
        }
        save(w, url)
        w.orderOut(nil)
    }

    private static func save(_ w: NSWindow, _ url: URL) {
        guard let v = w.contentView?.superview ?? w.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
