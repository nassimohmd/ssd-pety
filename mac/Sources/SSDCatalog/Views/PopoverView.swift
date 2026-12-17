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

            UpdateBanner()

            if !model.safeToUnplug.isEmpty {
                Label(safeText, systemImage: "checkmark")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.plugged)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.plugged.opacity(0.12), in: .rect(cornerRadius: 8))
                    .padding(.horizontal, 12).padding(.top, 10)
            }

            // Only drives plugged into this Mac: these are the ones you can eject.
            section("This Mac", trailing: thisMacTrailing) {
                let list = model.ejectList
                if list.isEmpty {
                    Text("No drives plugged into this Mac").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 16)
                }
                ForEach(list) { v in EjectRow(volume: v, open: { open(.drive(id: $0, path: "")) }) }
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
                    .help("Quit SSD Pety")
            }
            .padding(12)
        }
        .frame(width: 340)
        .onAppear { model.menuOpened() }
        .onDisappear { model.menuClosed() }
        .task(id: query + "|\(model.catalogVersion)") {
            guard !query.isEmpty else { hits = []; return }
            let index = model.index, q = query
            hits = await Task.detached(priority: .userInitiated) { index.search(q, limit: 6).hits }.value
        }
    }

    private var header: some View {
        HStack {
            Text("SSD Pety").font(.system(size: 14, weight: .semibold))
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

    private var safeText: String {
        let names = model.safeToUnplug
        if names.count > 2 { return "\(names.count) drives are safe to unplug" }
        return "\(AppModel.list(names)) \(names.count == 1 ? "is" : "are") safe to unplug"
    }

    /// "Eject all", or progress while it runs.
    @ViewBuilder private var thisMacTrailing: some View {
        if model.ejectBatchTotal > 0 {
            Text("Ejecting \(min(model.ejectBatchDone + 1, model.ejectBatchTotal)) of \(model.ejectBatchTotal)…")
                .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
        } else if model.ejectList.count > 1 {
            Button { model.ejectAll() } label: {
                Label("Eject all", systemImage: "eject.fill")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 9).frame(height: 22)
                    .background(Theme.track, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .help("Eject every drive plugged into this Mac")
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        section(title, trailing: EmptyView(), content)
    }

    @ViewBuilder private func section<C: View, T: View>(_ title: String, trailing: T, @ViewBuilder _ content: () -> C) -> some View {
        HStack {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold)).tracking(0.6)
                .foregroundStyle(.tertiary)
            Spacer()
            trailing
        }
        .padding(.horizontal, 16).padding(.trailing, -4).padding(.top, 14).padding(.bottom, 6)
        content()
    }

    private func row(_ d: DriveRecord) -> some View {
        Button { open(.drive(id: d.id, path: "")) } label: {
            HStack(spacing: 10) {
                RecencyDot(drive: d, size: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(d.name).font(.system(size: 13, weight: .medium))
                    Group {
                        if let n = model.scanProgress[d.id] { Text("Indexing… \(plural(n, "folder"))") }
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

/// A drive or card plugged into this Mac, with its eject button and, if it
/// wouldn't eject, what is using it and what you can do.
private struct EjectRow: View {
    @Environment(AppModel.self) private var model
    let volume: EjectVolume
    let open: (String) -> Void

    private var state: EjectState? { model.ejectStates[volume.path] }
    private var driveId: String? { model.trackedId(forVolume: volume.path) }
    private var drive: DriveRecord? { driveId.flatMap { model.drive($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                // Tracked drives open in the dashboard; others are plain rows.
                Button { if let driveId { open(driveId) } } label: {
                    HStack(spacing: 10) {
                        if let drive { RecencyDot(drive: drive, size: 7) }
                        else { Circle().fill(Theme.untracked).frame(width: 7, height: 7) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(drive?.name ?? volume.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text(status).font(.system(size: 11)).foregroundStyle(statusColor).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("\(Fmt.bytes(free)) free").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                            UsageBar(fraction: usedFraction, height: 3).frame(width: 60)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .allowsHitTesting(driveId != nil)
                control
            }
            .opacity(state == .waiting ? 0.55 : 1)
            .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 5)

            if let state { note(for: state) }
        }
    }

    private var free: Int64 {
        if let drive { return drive.free }
        return max(0, volume.capacity - volume.used)
    }

    private var usedFraction: Double {
        if let drive { return drive.usedFraction }
        return volume.capacity > 0 ? Double(volume.used) / Double(volume.capacity) : 0
    }

    private var status: String {
        switch state {
        case .waiting: return "Waiting"
        case .ejecting: return "Ejecting…"
        case .quitting: return "Waiting for apps to quit…"
        case .busy, .confirmForce, .failed: return "Couldn’t eject"
        case nil: break
        }
        if let driveId {
            if let n = model.scanProgress[driveId] { return "Indexing… \(plural(n, "folder"))" }
            return "Up to date"
        }
        return volume.kind.map { "\($0) · not tracked" } ?? "Not tracked"
    }

    private var statusColor: Color {
        switch state {
        case .busy, .confirmForce, .failed: return Theme.thisWeek
        default: return .secondary
        }
    }

    @ViewBuilder private var control: some View {
        switch state {
        case .ejecting, .quitting:
            ProgressView().controlSize(.small).frame(width: 24, height: 24)
        case .waiting:
            Color.clear.frame(width: 24, height: 24)
        default:
            Button { model.eject(volume.path) } label: {
                Image(systemName: "eject.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Theme.track, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("Eject \(volume.name)")
            .accessibilityLabel("Eject \(volume.name)")
        }
    }

    @ViewBuilder private func note(for state: EjectState) -> some View {
        switch state {
        case .busy(let b):
            box {
                if b.apps.isEmpty {
                    let which = b.system.map { $0 == "macOS" ? "" : " (\($0))" } ?? ", usually Spotlight indexing a new drive"
                    Text("\(Text("In use by macOS").bold())\(which). Tried again after 5 seconds.")
                } else {
                    Text("\(Text("In use by \(AppModel.list(b.apps)).").bold()) Close \(b.apps.count == 1 ? "it" : "them"), or:")
                }
            } buttons: {
                Button("Try again") { model.eject(volume.path) }.buttonStyle(SmallButton())
                if !b.apps.isEmpty {
                    Button(b.apps.count == 1 ? "Quit \(b.apps[0])" : "Quit apps") { model.quitHoldersAndEject(volume.path) }
                        .buttonStyle(SmallButton())
                }
                Button("Force eject") { model.askForceEject(volume.path) }.buttonStyle(SmallButton(kind: .danger))
            }
        case .confirmForce(let b):
            box {
                Text("\(Text("Force eject \(volume.name)?").bold()) Anything \(b.apps.first ?? "an app") hasn’t saved to this drive may be lost or damaged.")
            } buttons: {
                Button("Cancel") { model.cancelForceEject(volume.path) }.buttonStyle(SmallButton(kind: .plain))
                Button("Force eject") { model.forceEject(volume.path) }.buttonStyle(SmallButton(kind: .danger))
            }
        case .failed(let message):
            box {
                Text(message)
            } buttons: {
                Button("Try again") { model.eject(volume.path) }.buttonStyle(SmallButton())
                Button("Force eject") { model.askForceEject(volume.path) }.buttonStyle(SmallButton(kind: .danger))
            }
        default:
            EmptyView()
        }
    }

    private func box<T: View, B: View>(@ViewBuilder _ text: () -> T, @ViewBuilder buttons: () -> B) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            text().font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) { buttons() }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.track.opacity(0.5), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
        .padding(.leading, 33).padding(.trailing, 12).padding(.top, 2).padding(.bottom, 6)
    }
}

/// The small buttons inside an eject message.
private struct SmallButton: ButtonStyle {
    enum Kind { case normal, danger, plain }
    var kind: Kind = .normal

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(kind == .danger ? Theme.danger : kind == .plain ? Color.secondary : Color.primary)
            .padding(.horizontal, 9).frame(height: 22)
            .background(background, in: .rect(cornerRadius: 6))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(.rect)
    }

    private var background: Color {
        switch kind {
        case .normal: return Theme.track
        case .danger: return Theme.danger.opacity(0.16)
        case .plain: return .clear
        }
    }
}
