import SwiftUI
import CatalogCore

/// One drive's folders in columns (like Finder's column view), with details on the right.
struct DriveBrowserView: View {
    @Environment(AppModel.self) private var model
    let driveId: String
    let path: String
    @AppStorage("showEmptyFolders") private var showEmpty = false

    private var components: [String] { path.split(separator: "/").map(String.init) }

    /// The parent path of each column: the drive root, then each selected folder.
    private var levels: [String] {
        var out = [""]
        var acc = ""
        for c in components {
            acc = acc.isEmpty ? c : acc + "/" + c
            out.append(acc)
        }
        return out
    }

    var body: some View {
        if let d = model.drive(driveId) {
            VStack(spacing: 0) {
                header(d)
                if (model.folders[driveId] ?? []).isEmpty {
                    emptyState(d)
                } else {
                    // Same card look as the other pages; columns stay unstriped, like Finder.
                    HStack(spacing: 14) {
                        columns
                            .background(Theme.card)
                            .clipShape(.rect(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline))
                        FolderInspector(drive: d, folder: model.folder(driveId, path))
                            .frame(width: 290)
                            .background(Theme.card)
                            .clipShape(.rect(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline))
                    }
                    .padding([.horizontal, .bottom], 22)
                }
            }
        } else {
            ContentUnavailableView("Drive not found", systemImage: "externaldrive.badge.questionmark")
        }
    }

    private func header(_ d: DriveRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: d.isPlugged ? "externaldrive.fill" : "externaldrive")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(d.name).font(.system(size: 22, weight: .bold)).tracking(-0.3)
                        RecencyDot(drive: d)
                    }
                    Text(headerDetail(d)).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    Text("\(Fmt.bytes(d.free)) free of \(Fmt.bytes(d.capacity))").font(.system(size: 12)).monospacedDigit()
                    UsageBar(fraction: d.usedFraction).frame(width: 180)
                }
                if model.isMountedHere(driveId) {
                    Button { model.revealInFinder(driveId, path) } label: { Image(systemName: "folder") }
                        .help("Show in Finder")
                }
            }
            HStack(spacing: 4) {
                Button(d.name) { model.replace(.drive(id: driveId, path: "")) }
                    .buttonStyle(.plain)
                    .foregroundStyle(path.isEmpty ? .primary : .secondary)
                ForEach(Array(levels.dropFirst().enumerated()), id: \.offset) { i, p in
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    Button(components[i]) { model.replace(.drive(id: driveId, path: p)) }
                        .buttonStyle(.plain)
                        .foregroundStyle(i == components.count - 1 ? .primary : .secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("Show empty folders", isOn: $showEmpty).toggleStyle(.checkbox).font(.system(size: 12))
            }
            .font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }

    private func headerDetail(_ d: DriveRecord) -> String {
        var parts = [model.status(of: d)]
        if let n = model.scanProgress[driveId] { parts.append("indexing… \(plural(n, "folder"))") }
        else if d.isPlugged && !model.isAsleep(d.deviceId) { parts.append("up to date") }
        else if d.indexedAt > 0 { parts.append("indexed \(Fmt.ago(d.indexedAt).lowercased())") }
        parts.append(plural(Int(d.folderCount), "folder"))
        if !d.fsType.isEmpty { parts.append(d.fsType.uppercased()) }
        return parts.joined(separator: " · ")
    }

    private var columns: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(levels.enumerated()), id: \.offset) { i, parent in
                        let items = model.children(of: driveId, path: parent).filter { showEmpty || !$0.isEmpty || $0.size > 0 }
                        let selected = i < components.count ? (i == 0 ? components[0] : levels[i] + "/" + components[i]) : nil
                        FolderColumn(items: items, selected: selected) { f in
                            model.replace(.drive(id: driveId, path: f.path))
                        }
                        .frame(width: 250)
                        .id(i)
                        Divider()
                    }
                }
            }
            .onChange(of: path) {
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(levels.count - 1, anchor: .trailing) }
            }
        }
    }

    private func emptyState(_ d: DriveRecord) -> some View {
        VStack(spacing: 10) {
            if model.scanProgress[driveId] != nil {
                ProgressView()
                Text("Indexing folders…").foregroundStyle(.secondary)
            } else {
                Image(systemName: "folder").font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
                Text(d.revision > 0 ? "Downloading folder list…" : "No folders indexed yet").foregroundStyle(.secondary)
                Text("Folders appear after the drive is plugged into a Mac with SSD Pety.").font(.system(size: 12)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FolderColumn: View {
    let items: [FolderRecord]
    let selected: String?
    let onSelect: (FolderRecord) -> Void

    var body: some View {
        List(selection: Binding(get: { selected }, set: { p in if let p, let f = items.first(where: { $0.path == p }) { onSelect(f) } })) {
            ForEach(items, id: \.path) { f in
                HStack(spacing: 8) {
                    Image(systemName: f.isEmpty && f.folders == 0 ? "folder" : "folder.fill")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12))
                    Text(f.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(Fmt.bytes(f.size)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                    if f.folders > 0 {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                }
                .tag(f.path)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay {
            if items.isEmpty {
                Text("No subfolders").font(.system(size: 12)).foregroundStyle(.tertiary)
            }
        }
    }
}

private struct FolderInspector: View {
    @Environment(AppModel.self) private var model
    let drive: DriveRecord
    let folder: FolderRecord?

    var body: some View {
        ScrollView {
            if let f = folder {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: "folder.fill").font(.system(size: 30)).foregroundStyle(.secondary)
                        Text(f.name).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
                        Text(f.path).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        row("Size", Fmt.bytes(f.size))
                        row("Folders inside", Fmt.count(Int(f.folders)))
                        if f.clips > 0 { row("Video clips", Fmt.count(Int(f.clips))) }
                        if f.photos > 0 { row("Photos", Fmt.count(Int(f.photos))) }
                        if f.other > 0 { row("Other files", Fmt.count(Int(f.other))) }
                        if let r = f.range { row("Files", r) }
                        Divider().gridCellColumns(2)
                        row("Created", Fmt.date(f.created))
                        row("Changed", Fmt.date(f.changed))
                        row("Newest inside", Fmt.date(f.latest))
                    }
                    .font(.system(size: 12))
                    Text("Dates are from the drive (when folders were made or changed on a Mac), not from camera files.")
                        .font(.system(size: 10)).foregroundStyle(.tertiary)

                    reviewSection(f)

                    if model.isMountedHere(drive.id) {
                        Button { model.revealInFinder(drive.id, f.path) } label: { Label("Show in Finder", systemImage: "folder") }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Select a folder").font(.system(size: 15, weight: .semibold))
                    Text("Its size, contents and dates show here.").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func reviewSection(_ f: FolderRecord) -> some View {
        let key = MarkRecord.key(drive.id, f.path)
        let m = model.state.marks[key]
        VStack(alignment: .leading, spacing: 8) {
            Text("Review").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            MarkButtons(item: CleanupItem(tool: .deletionList, driveId: drive.id, path: f.path, name: f.name, size: f.size,
                                          reclaim: f.size, latest: f.latest, copies: [], detail: ""))
            if let m {
                Text("\(m.action == .delete ? "Marked for deletion" : "Marked keep") by \(m.byName.isEmpty ? "someone" : m.byName), \(Fmt.ago(m.at).lowercased())")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).monospacedDigit().textSelection(.enabled)
        }
    }
}
