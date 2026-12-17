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
    private static var window: NSWindow?

    static func run(to dir: URL) {
        let model = AppModel.shared
        model.config.localOnly = true // in memory only, so the dashboard shows instead of onboarding
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let hosting = NSHostingView(rootView: DashboardView().environment(model))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        hosting.sizingOptions = [] // keep the window at a fixed size
        let w = makeWindow(size: NSSize(width: 1320, height: 840), title: "SSD Pety")
        w.contentView = hosting
        w.makeKeyAndOrderFront(nil)
        window = w

        Task {
            try? await Task.sleep(for: .seconds(4))
            var routes: [(String, Route)] = [("01-overview", .overview), ("02-all-drives", .allDrives)]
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

                // The Clean Up summary, then each tool.
                let pages: [(String, CleanUpPage)] = [("0-summary", .summary)] +
                    CleanupTool.allCases.enumerated().map { ("\($0.offset + 1)-\($0.element.rawValue)", .tool($0.element)) }
                for (label, page) in pages {
                    model.openCleanUp(page)
                    try? await Task.sleep(for: .seconds(1.5))
                    save(w, dir.appendingPathComponent("04-cleanup-\(label)-\(name).png"))
                }
                model.cleanupPage = .summary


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
                await render(PopoverView(), dark: name == "dark",
                             to: dir.appendingPathComponent("07-menu-bar-\(name).png"))

                // Eject states, with sample volumes (nothing is ejected).
                let real = model.ejectables
                let demo = [EjectVolume(demo: "SSD 21", kind: nil, capacity: 2_000_000_000_000, used: 1_360_000_000_000),
                            EjectVolume(demo: "Untitled", kind: "SD card", capacity: 128_000_000_000, used: 70_000_000_000),
                            EjectVolume(demo: "Backup", kind: "Time Machine", capacity: 4_000_000_000_000, used: 1_000_000_000_000)]
                let apps = EjectBlock(apps: ["DaVinci Resolve", "Terminal"], appPIDs: [], system: nil)
                let states: [(String, [String: EjectState], [String])] = [
                    ("1-ready", [:], []),
                    ("2-ejecting", [demo[0].path: .ejecting, demo[1].path: .waiting, demo[2].path: .waiting], []),
                    ("3-app-busy", [demo[0].path: .busy(apps)], ["T9"]),
                    ("4-macos-busy", [demo[0].path: .busy(EjectBlock(system: "Spotlight"))], []),
                    ("5-force", [demo[0].path: .confirmForce(apps)], []),
                    ("6-done", [:], ["SSD 21", "Untitled", "Backup"]),
                ]
                for (label, st, safe) in states {
                    model.ejectables = label == "6-done" ? [:] : Dictionary(uniqueKeysWithValues: demo.map { ($0.path, $0) })
                    try? await Task.sleep(for: .seconds(0.2))
                    model.ejectStates = st
                    model.safeToUnplug = safe
                    model.ejectBatchTotal = label == "2-ejecting" ? 3 : 0
                    await render(PopoverView(), dark: name == "dark",
                                 to: dir.appendingPathComponent("07-menu-bar-eject-\(label)-\(name).png"))
                }
                model.ejectables = real
                model.ejectStates = [:]
                model.safeToUnplug = []
                model.ejectBatchTotal = 0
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

    /// Only the update screens: SSDCatalog --snapshot-updates /tmp/shots
    static func runUpdates(to dir: URL) {
        let model = AppModel.shared
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let r = ReleaseInfo(version: "1.1.0", build: model.currentBuild + 1,
                            notes: "Eject from the menu bar, with who is using a drive\nNew app icon\nFaster search on large drives",
                            publishedAt: Int64(Date().timeIntervalSince1970))
        Task {
            try? await Task.sleep(for: .seconds(2))
            for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                NSApp.appearance = NSAppearance(named: look)
                let dark = name == "dark"
                let popovers: [(String, UpdatePhase, ReleaseInfo?)] = [
                    ("1-ready", .available(r), nil),
                    ("2-downloading", .downloading(r, 0.45), nil),
                    ("2b-waiting", .waiting(r), nil),
                    ("2c-failed", .failed("The download was damaged. Try again.", r), nil),
                    ("3-updated", .upToDate, r),
                ]
                for (label, phase, just) in popovers {
                    model.update = phase
                    model.justUpdated = just
                    await render(PopoverView(), dark: dark, to: dir.appendingPathComponent("10-update-\(label)-\(name).png"))
                }
                model.justUpdated = nil
                model.whatsNew = r
                model.update = .upToDate
                await shoot(WhatsNewView(), size: NSSize(width: 380, height: 260), fit: true,
                            to: dir.appendingPathComponent("11-whats-new-\(name).png"))
                model.lastUpdateCheck = Date().addingTimeInterval(-12 * 60)
                await shoot(AboutSettings(), size: NSSize(width: 560, height: 480),
                            to: dir.appendingPathComponent("12-about-up-to-date-\(name).png"))
                model.update = .available(r)
                await shoot(AboutSettings(), size: NSSize(width: 560, height: 480),
                            to: dir.appendingPathComponent("12-about-ready-\(name).png"))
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

    /// Draws the menu bar window straight to a picture. Capturing a hidden window
    /// sometimes came out blank, so this skips the window entirely.
    private static func render<V: View>(_ view: V, dark: Bool, to url: URL) async {
        try? await Task.sleep(for: .seconds(0.3))
        let content = view
            .frame(width: 340)
            .background(Theme.card)
            .environment(AppModel.shared)
            .environment(\.colorScheme, dark ? .dark : .light)
        let r = ImageRenderer(content: content)
        r.scale = 2
        guard let cg = r.cgImage else { return }
        let rep = NSBitmapImageRep(cgImage: cg)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func save(_ w: NSWindow, _ url: URL) {
        guard let v = w.contentView?.superview ?? w.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
