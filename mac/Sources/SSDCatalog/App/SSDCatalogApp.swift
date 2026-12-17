import SwiftUI
import CatalogCore

@main
struct SSDCatalogApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(model)
        } label: {
            Image(systemName: model.menuBarSymbol)
        }
        .menuBarExtraStyle(.window)

        Window("SSD Pety", id: "dashboard") {
            DashboardView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .defaultSize(width: 1320, height: 840)
        .defaultLaunchBehavior(CommandLine.arguments.contains("--dashboard") ? .presented : .suppressed)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Back") { model.goBack() }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!model.canGoBack)
                Button("Forward") { model.goForward() }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(!model.canGoForward)
                Divider()
                Button("Search Folders…") { model.showSearch = true }
                    .keyboardShortcut("k", modifiers: .command)
            }
        }

        Window("What’s New", id: "whatsnew") {
            WhatsNewView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        MainActor.assumeIsolated {
            let args = CommandLine.arguments
            // Developer check, without starting the catalog: SSDCatalog --eject-test /Volumes/Name [force]
            if let i = args.firstIndex(of: "--eject-test"), i + 1 < args.count {
                let url = URL(fileURLWithPath: args[i + 1])
                let force = args.contains("force")
                Task {
                    let outcome = await Ejector.eject(url, force: force)
                    print("outcome: \(outcome)")
                    if outcome != .ejected { print("holders: \(Ejector.holders(of: url))") }
                    exit(0)
                }
                return
            }
            AppModel.shared.start()
            // Developer check: look for an update and install it straight away.
            if args.contains("--update-now") {
                Task {
                    await AppModel.shared.checkForUpdates(manual: true)
                    print("update: \(AppModel.shared.update)")
                    AppModel.shared.installUpdate()
                }
            }
            if let i = args.firstIndex(of: "--snapshot-updates"), i + 1 < args.count {
                DevSnapshots.runUpdates(to: URL(fileURLWithPath: args[i + 1]))
            }
            if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
                DevSnapshots.run(to: URL(fileURLWithPath: args[i + 1]))
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

extension AppModel {
    var menuBarSymbol: String {
        if syncStatus == .unauthorized { return "externaldrive.badge.exclamationmark" }
        if !scanProgress.isEmpty { return "externaldrive.badge.timemachine" }
        return mounted.isEmpty ? "externaldrive" : "externaldrive.fill"
    }
}

/// Shows the app in the Dock and app switcher only while a window is open.
struct DockPresence: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onAppear {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate()
            }
            .onDisappear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    let visible = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) && !($0.className.contains("MenuBarExtra")) }
                    if !visible { NSApp.setActivationPolicy(.accessory) }
                }
            }
    }
}

extension View {
    func dockPresence() -> some View { modifier(DockPresence()) }
}
