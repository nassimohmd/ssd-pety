import SwiftUI
import CatalogCore

/// The row at the top of the menu bar window: ready, updating, or just updated.
struct UpdateBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let r = model.justUpdated {
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                Text("Updated to \(r.shortVersion)")
                if !r.noteLines.isEmpty {
                    Text("·").foregroundStyle(.secondary)
                    Button("What’s new") { showWhatsNew(r) }.buttonStyle(.plain).underline()
                }
                Spacer()
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Theme.plugged)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Theme.plugged.opacity(0.12), in: .rect(cornerRadius: 8))
            .padding(.horizontal, 12).padding(.top, 10)
        } else if let r = model.update.release, showsCard {
            card(r)
                .padding(.horizontal, 12).padding(.top, 10)
        }
    }

    private var showsCard: Bool {
        switch model.update {
        case .available, .waiting, .downloading, .installing: return true
        case .failed(_, let r): return r != nil
        default: return false
        }
    }

    private func card(_ r: ReleaseInfo) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Theme.update)
            VStack(alignment: .leading, spacing: 3) {
                switch model.update {
                case .available:
                    Text("SSD Pety \(r.shortVersion) is ready").font(.system(size: 12.5, weight: .semibold))
                    HStack(spacing: 4) {
                        Text("About 10 seconds ·")
                        if !r.noteLines.isEmpty {
                            Button("What’s new") { showWhatsNew(r) }.buttonStyle(.plain).foregroundStyle(Theme.update)
                        }
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                case .waiting:
                    Text("Updating to \(r.shortVersion) soon").font(.system(size: 12.5, weight: .semibold))
                    Text("Starts when indexing or ejecting is done").font(.system(size: 11)).foregroundStyle(.secondary)
                case .downloading(_, let f):
                    Text("Updating to \(r.shortVersion)…").font(.system(size: 12.5, weight: .semibold))
                    UpdateProgress(fraction: f).padding(.vertical, 3)
                    Text("Downloading · SSD Pety reopens by itself").font(.system(size: 11)).foregroundStyle(.secondary)
                case .installing:
                    Text("Updating to \(r.shortVersion)…").font(.system(size: 12.5, weight: .semibold))
                    UpdateProgress(fraction: 1).padding(.vertical, 3)
                    Text("Installing · SSD Pety reopens by itself").font(.system(size: 11)).foregroundStyle(.secondary)
                case .failed(let message, _):
                    Text("Couldn’t update to \(r.shortVersion)").font(.system(size: 12.5, weight: .semibold))
                    Text(message).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                default:
                    EmptyView()
                }
            }
            Spacer(minLength: 4)
            switch model.update {
            case .available:
                updateButton("Update") { model.installUpdate() }
            case .failed:
                updateButton("Try again") { model.installUpdate() }
            case .waiting:
                Button("Cancel") { model.cancelWaitingUpdate() }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
            default:
                EmptyView()
            }
        }
        .padding(10)
        .background(Theme.update.opacity(0.10), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.update.opacity(0.25)))
    }

    private func updateButton(_ title: String, action: @escaping () -> Void) -> some View {
        UpdateButton(title: title, action: action)
    }

    private func showWhatsNew(_ r: ReleaseInfo) {
        model.whatsNew = r
        openWindow(id: "whatsnew")
        NSApp.activate()
    }
}

/// A thin blue bar for download progress.
struct UpdateProgress: View {
    let fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule().fill(Theme.update).frame(width: max(4, g.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 4)
        .animation(.easeOut(duration: 0.25), value: fraction)
    }
}

/// The small blue button used for Update.
struct UpdateButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).frame(height: 24)
                .background(Theme.update, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

/// A small window listing what changed in a version.
struct WhatsNewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        let r = model.whatsNew
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("What’s new in \(r?.shortVersion ?? model.currentVersion)").font(.system(size: 16, weight: .semibold))
                    if let t = r?.publishedAt, t > 0 {
                        Text(Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .long, time: .omitted))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                let lines = r?.noteLines ?? []
                if lines.isEmpty { Text("Small fixes and improvements.").foregroundStyle(.secondary) }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(.secondary).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                        Text(line).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.system(size: 13))
            HStack {
                Spacer()
                if case .available = model.update, r?.build == model.update.release?.build {
                    Button("Later") { dismissWindow(id: "whatsnew") }
                    Button("Update") { model.installUpdate(); dismissWindow(id: "whatsnew") }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") { dismissWindow(id: "whatsnew") }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
        .dockPresence()
    }
}

/// Settings › About: version, updates and where things are.
struct AboutSettings: View {
    @Environment(AppModel.self) private var model
    @State private var catalogBytes: Int64?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                    Text("SSD Pety").font(.system(size: 18, weight: .semibold))
                    Text("Version \(model.currentVersion) (\(model.currentBuild))")
                        .font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("Pety, from petti: box in Malayalam").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            Section {
                LabeledContent("Software update") { updateStatus }
                Toggle("Check for updates automatically", isOn: $model.config.autoCheckUpdates)
                if case .available(let r) = model.update, !r.noteLines.isEmpty {
                    Text(r.noteLines.joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            Section {
                LabeledContent("This Mac", value: model.config.deviceName)
                LabeledContent("Server") {
                    HStack(spacing: 6) {
                        if model.config.isRegistered {
                            Circle().fill(model.syncStatus == .online ? Theme.plugged : Theme.danger).frame(width: 6, height: 6)
                            Text(model.config.serverURL)
                        } else {
                            Text("Not connected")
                        }
                    }
                }
                LabeledContent("Catalogue on this Mac") {
                    HStack(spacing: 8) {
                        Text("\(model.drives.count) \(model.drives.count == 1 ? "drive" : "drives")" + (catalogBytes.map { " · \(Fmt.bytes($0))" } ?? ""))
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.store.dir]) }.controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.config.autoCheckUpdates) { model.saveConfig() }
        .task {
            let dir = model.store.dir
            catalogBytes = await Task.detached(priority: .utility) { Self.size(of: dir) }.value
        }
    }

    @ViewBuilder private var updateStatus: some View {
        switch model.update {
        case .checking:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary) }
        case .available(let r):
            HStack(spacing: 8) {
                Text("\(r.shortVersion) is ready").foregroundStyle(Theme.update)
                UpdateButton(title: "Update") { model.installUpdate() }
            }
        case .waiting(let r):
            Text("Updating to \(r.shortVersion) after indexing…").foregroundStyle(.secondary)
        case .downloading(let r, let f):
            HStack(spacing: 8) {
                Text("Updating to \(r.shortVersion)…").foregroundStyle(.secondary)
                UpdateProgress(fraction: f).frame(width: 80)
            }
        case .installing(let r):
            Text("Installing \(r.shortVersion)…").foregroundStyle(.secondary)
        case .failed(let message, _):
            HStack(spacing: 8) {
                Text(message).foregroundStyle(.secondary).lineLimit(2).font(.system(size: 11.5))
                checkButton
            }
        case .upToDate, .idle:
            HStack(spacing: 8) {
                Text(upToDateText).foregroundStyle(.secondary)
                checkButton
            }
        }
    }

    private var upToDateText: String {
        guard let t = model.lastUpdateCheck else { return model.config.isRegistered ? "Not checked yet" : "Needs a server" }
        let ago = t.timeIntervalSinceNow > -60 ? "just now" : t.formatted(.relative(presentation: .named))
        return "Up to date · checked \(ago)"
    }

    private var checkButton: some View {
        Button("Check now") { Task { await model.checkForUpdates(manual: true) } }.controlSize(.small)
    }

    nonisolated static func size(of dir: URL) -> Int64 {
        var total: Int64 = 0
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        while let u = e?.nextObject() as? URL {
            total += Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }
}
