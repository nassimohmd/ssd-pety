import SwiftUI
import CatalogCore

/// The menu bar window: search, what's plugged in, recent drives.
struct PopoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @State private var hits: [SearchHit] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search folders", text: $query)
                    .textFieldStyle(.plain)
                    .onSubmit { if let h = hits.first { open(.drive(id: h.driveId, path: h.folder.path)) } }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.track, in: .rect(cornerRadius: 10))
            .padding(.horizontal, 12)

            if !query.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if hits.isEmpty {
                        Text("No folders match").font(.system(size: 12)).foregroundStyle(.secondary).padding(14)
                    }
                    ForEach(hits.prefix(6)) { h in
                        Button { open(.drive(id: h.driveId, path: h.folder.path)) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(highlighted(h.folder.name, h.highlight)).font(.system(size: 12)).lineLimit(1)
                                    Text(model.drive(h.driveId)?.name ?? "").font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(Fmt.bytes(h.folder.size)).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6).padding(.top, 6)
            }

            section("Plugged in") {
                let plugged = model.pluggedDrives
                if plugged.isEmpty {
                    Text("No drives plugged in").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 16)
                }
                ForEach(plugged) { d in row(d) }
            }

            section("Recent") {
                ForEach(model.drives.filter { !$0.isPlugged }.sorted { $0.lastSeenAt > $1.lastSeenAt }.prefix(3)) { d in row(d) }
            }

            Divider().padding(.top, 10)

            HStack(spacing: 8) {
                Button { open(nil) } label: {
                    Text("Open Dashboard").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .tint(.primary)
                .controlSize(.large)
                SettingsLink { Image(systemName: "gearshape") }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .help("Settings")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .help("Quit SSD Catalog")
            }
            .padding(12)
        }
        .frame(width: 340)
        .task(id: query + "|\(model.catalogVersion)") {
            guard !query.isEmpty else { hits = []; return }
            let index = model.index, q = query
            hits = await Task.detached(priority: .userInitiated) { index.search(q, limit: 6).hits }.value
        }
    }

    private var header: some View {
        HStack {
            Text("SSD Catalog").font(.system(size: 14, weight: .semibold))
            Spacer()
            HStack(spacing: 5) {
                Circle().fill(statusColor).frame(width: 6, height: 6)
                Text(statusText).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private var statusColor: Color {
        switch model.syncStatus {
        case .online: return Theme.plugged
        case .connecting: return Theme.thisWeek
        case .local: return Theme.older
        default: return Theme.danger
        }
    }

    private var statusText: String {
        switch model.syncStatus {
        case .online: return model.pendingUploads > 0 ? "Syncing" : "Synced"
        case .connecting: return "Connecting"
        case .local: return "Local only"
        case .offline: return "Offline"
        case .unauthorized: return "Reconnect in Settings"
        }
    }

    @ViewBuilder private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold)).tracking(0.6)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
        content()
    }

    private func row(_ d: DriveRecord) -> some View {
        Button { open(.drive(id: d.id, path: "")) } label: {
            HStack(spacing: 10) {
                RecencyDot(drive: d, size: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(d.name).font(.system(size: 13, weight: .medium))
                    Group {
                        if let n = model.scanProgress[d.id] { Text("Indexing… \(Fmt.count(n)) folders") }
                        else if d.isPlugged { Text(d.deviceId == model.me || d.deviceId.isEmpty ? "This Mac · up to date" : model.status(of: d)) }
                        else { Text(model.status(of: d)) }
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(Fmt.bytes(d.free)) free").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                    UsageBar(fraction: d.usedFraction, height: 3).frame(width: 60)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 5)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func open(_ route: Route?) {
        if let route { model.go(route) }
        openWindow(id: "dashboard")
        NSApp.activate()
    }
}
