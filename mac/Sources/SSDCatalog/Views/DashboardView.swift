import SwiftUI
import CatalogCore

struct DashboardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if !model.config.isRegistered && !model.config.localOnly {
                OnboardingView()
            } else {
                NavigationSplitView {
                    Sidebar()
                        .navigationSplitViewColumnWidth(min: 210, ideal: 236, max: 300)
                } detail: {
                    RouteView(route: model.route)
                        // minWidth/minHeight 0: a page may never force the window bigger than it is.
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                        .background(Theme.background)
                        .toolbar { DashboardToolbar() }
                }
            }
        }
        .overlay {
            if model.showSearch {
                SearchPalette()
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.showSearch)
        .dockPresence()
    }
}

private struct DashboardToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.goBack() } label: { Image(systemName: "chevron.left") }
                .help("Back")
                .disabled(!model.canGoBack)
            Button { model.goForward() } label: { Image(systemName: "chevron.right") }
                .help("Forward")
                .disabled(!model.canGoForward)
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.showSearch = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                    Text("Search folders").foregroundStyle(.secondary)
                    Text("⌘K").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 4)
            }
            .help("Search every drive (⌘K)")
        }
    }
}

struct RouteView: View {
    let route: Route
    var body: some View {
        switch route {
        case .overview: OverviewView()
        case .allDrives: AllDrivesView()
        case .cleanUp: CleanUpView()
        case .drive(let id, let path): DriveBrowserView(driveId: id, path: path).id(id)
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: Binding(get: { model.sidebarSelection }, set: { if let s = $0 { model.open(s) } })) {
            Section {
                Label("Overview", systemImage: "square.grid.2x2").tag(SidebarItem.overview)
                Label("All Drives", systemImage: "externaldrive")
                    .badge(model.drives.count)
                    .tag(SidebarItem.allDrives)
                Label("Clean Up", systemImage: "trash").tag(SidebarItem.cleanUp)
            }
            Section {
                ForEach(model.recentDrives(limit: 6)) { d in
                    SidebarDriveRow(drive: d).tag(SidebarItem.drive(d.id))
                }
                if model.drives.isEmpty {
                    Text("Plug in a drive to start").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            } header: {
                // A plain Text header: sentence case, and not clipped like a collapsible section title.
                Text("Recently plugged in")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(nil)
                    .padding(.top, 8)
            }
            .collapsible(false)
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { SyncFooter() }
    }
}

private struct SidebarDriveRow: View {
    @Environment(AppModel.self) private var model
    let drive: DriveRecord
    var body: some View {
        HStack(spacing: 8) {
            RecencyDot(drive: drive, size: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(drive.name).lineLimit(1)
                Text(drive.isPlugged ? (model.scanProgress[drive.id] != nil ? "Indexing…" : "Plugged in") : Fmt.ago(drive.lastSeenAt))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct SyncFooter: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
    private var color: Color {
        switch model.syncStatus {
        case .online: return Theme.plugged
        case .connecting: return Theme.thisWeek
        case .offline, .unauthorized: return Theme.danger
        case .local: return Theme.older
        }
    }
    private var text: String {
        switch model.syncStatus {
        case .online: return model.pendingUploads > 0 ? "Syncing…" : "Synced"
        case .connecting: return "Connecting…"
        case .offline: return "Offline · \(model.pendingUploads) waiting"
        case .unauthorized: return "Disconnected – see Settings"
        case .local: return "Local only"
        }
    }
}
