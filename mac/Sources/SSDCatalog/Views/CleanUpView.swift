import SwiftUI
import CatalogCore

struct CleanUpView: View {
    @Environment(AppModel.self) private var model
    @State private var tool: CleanupTool = DevSnapshots.startTool
    @State private var oldMonths = 12
    @State private var items: [CleanupItem] = []
    @State private var summary: [CleanupTool: (count: Int, bytes: Int64)] = [:]
    @State private var selection = Set<String>()
    @State private var loading = false
    @State private var confirmTrash: [CleanupItem]? = nil
    @State private var trashReport: String? = nil

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            toolList
                .frame(width: 250)
                .background(Theme.background)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tool.title).font(.system(size: 22, weight: .bold)).tracking(-0.3)
                    Text(tool.explanation).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                }
                HStack(spacing: 10) {
                    Picker("Drive", selection: $model.cleanupDriveFilter) {
                        Text("All drives").tag(String?.none)
                        ForEach(model.drives) { d in Text(d.name).tag(Optional(d.id)) }
                    }
                    .frame(width: 200)
                    if tool == .old {
                        Picker("Not changed in", selection: $oldMonths) {
                            Text("6 months").tag(6)
                            Text("1 year").tag(12)
                            Text("2 years").tag(24)
                            Text("3 years").tag(36)
                        }
                        .frame(width: 220)
                    }
                    Spacer()
                    let total = items.reduce(Int64(0)) { $0 + $1.reclaim }
                    Text("\(items.count) folders · \(Fmt.bytes(total))").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                }

                if tool == .deletionList {
                    DeletionListView(items: items, confirmTrash: $confirmTrash)
                } else {
                    itemTable
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .bottom) { bulkBar }
        }
        .task(id: "\(model.catalogVersion)|\(tool.rawValue)|\(oldMonths)|\(model.cleanupDriveFilter ?? "")") { await reload() }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirmTrash != nil }, set: { if !$0 { confirmTrash = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let list = confirmTrash {
                    let r = model.moveToTrash(list)
                    trashReport = r.failed.isEmpty ? "Moved \(r.moved) folders to the drive’s Trash." :
                        "Moved \(r.moved). Couldn’t move:\n" + r.failed.joined(separator: "\n")
                }
                confirmTrash = nil
            }
            Button("Cancel", role: .cancel) { confirmTrash = nil }
        } message: {
            Text("They go to the Trash on the drive itself. Empty the Trash with the drive plugged in to free the space.")
        }
        .alert(trashReport ?? "", isPresented: Binding(get: { trashReport != nil }, set: { if !$0 { trashReport = nil } })) {
            Button("OK") { trashReport = nil }
        }
    }

    private var confirmTitle: String {
        let list = confirmTrash ?? []
        let bytes = list.reduce(Int64(0)) { $0 + $1.size }
        return "Move \(list.count) folder\(list.count == 1 ? "" : "s") (\(Fmt.bytes(bytes))) to the Trash?"
    }

    private var toolList: some View {
        List(selection: Binding(get: { tool }, set: { if let t = $0 { tool = t; selection = [] } })) {
            ForEach(CleanupTool.allCases) { t in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.system(size: 13, weight: .medium))
                        Text(t.subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let s = summary[t], s.count > 0 {
                        Text(t == .largest ? "\(s.count)" : Fmt.bytes(s.bytes)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .padding(.vertical, 3)
                .tag(t)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }

    private var itemTable: some View {
        Table(items, selection: $selection) {
            TableColumn("Folder") { i in
                VStack(alignment: .leading, spacing: 2) {
                    Text(i.name).fontWeight(.medium).lineLimit(1)
                    Text(i.path).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .width(min: 200, ideal: 340)
            TableColumn("Drive") { i in
                HStack(spacing: 6) {
                    if let d = model.drive(i.driveId) { RecencyDot(drive: d, size: 6) }
                    Text(model.drive(i.driveId)?.name ?? "–")
                }
            }
            .width(min: 80, ideal: 110)
            TableColumn("Size") { i in Text(Fmt.bytes(i.size)).monospacedDigit() }
                .width(min: 60, ideal: 80)
            TableColumn("Last change") { i in Text(Fmt.months(since: i.latest)).foregroundStyle(.secondary) }
                .width(min: 80, ideal: 100)
            TableColumn("Details") { i in Text(i.detail).foregroundStyle(.secondary).lineLimit(1).help(i.detail) }
                .width(min: 80, ideal: 140)
            // Table cells are built lazily by AppKit and can miss the environment: pass the model in.
            TableColumn("") { i in MarkButtons(item: i).environment(model) }
                .width(min: 150, ideal: 170)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            Button("Mark for Deletion") { mark(ids, .delete) }
            Button("Keep") { mark(ids, .keep) }
            Button("Clear Mark") { mark(ids, .none) }
        } primaryAction: { ids in
            if let i = items.first(where: { ids.contains($0.id) }) { model.go(.drive(id: i.driveId, path: i.path)) }
        }
        .overlay {
            if items.isEmpty && !loading {
                ContentUnavailableView("Nothing here", systemImage: "checkmark.circle", description: Text("No folders match this tool right now."))
            }
        }
    }

    @ViewBuilder private var bulkBar: some View {
        if selection.count > 1 && tool != .deletionList {
            let bytes = items.filter { selection.contains($0.id) }.reduce(Int64(0)) { $0 + $1.reclaim }
            HStack(spacing: 12) {
                Text("\(selection.count) selected · \(Fmt.bytes(bytes))").font(.system(size: 13, weight: .medium)).monospacedDigit()
                Button("Mark for Deletion") { mark(selection, .delete) }.tint(Theme.danger)
                Button("Keep") { mark(selection, .keep) }
                Button("Deselect") { selection = [] }.buttonStyle(.borderless)
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 20)
        }
    }

    private func mark(_ ids: Set<String>, _ action: MarkRecord.Action) {
        for i in items where ids.contains(i.id) { model.setMark(i.driveId, i.path, size: i.size, action) }
        selection = []
    }

    private func reload() async {
        loading = true
        let engine = model.cleanupEngine()
        let tool = self.tool, months = oldMonths, filter = model.cleanupDriveFilter
        let r = await Task.detached(priority: .userInitiated) { () -> ([CleanupItem], [CleanupTool: (count: Int, bytes: Int64)]) in
            let list = engine.items(tool, oldMonths: months, driveId: filter)
            var sum: [CleanupTool: (count: Int, bytes: Int64)] = [:]
            for t in CleanupTool.allCases {
                let l = t == tool ? list : engine.items(t, oldMonths: months, driveId: filter)
                sum[t] = (l.count, l.reduce(Int64(0)) { $0 + $1.reclaim })
            }
            return (list, sum)
        }.value
        items = r.0
        summary = r.1
        loading = false
    }
}

/// Keep / Delete toggles for one folder.
struct MarkButtons: View {
    @Environment(AppModel.self) private var model
    let item: CleanupItem
    var body: some View {
        let current = model.mark(item.driveId, item.path)
        HStack(spacing: 6) {
            Button {
                model.setMark(item.driveId, item.path, size: item.size, current == .keep ? .none : .keep)
            } label: {
                Label("Keep", systemImage: current == .keep ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .tint(current == .keep ? Theme.keep : .secondary)
            Button {
                model.setMark(item.driveId, item.path, size: item.size, current == .delete ? .none : .delete)
            } label: {
                Label("Delete", systemImage: current == .delete ? "trash.fill" : "trash")
            }
            .tint(current == .delete ? Theme.danger : .secondary)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .labelStyle(.titleAndIcon)
    }
}

/// Everything marked for deletion, grouped by drive. Deleting only works on a
/// Mac the drive is plugged into.
private struct DeletionListView: View {
    @Environment(AppModel.self) private var model
    let items: [CleanupItem]
    @Binding var confirmTrash: [CleanupItem]?

    var body: some View {
        let groups = Dictionary(grouping: items, by: \.driveId)
        let ids = groups.keys.sorted { a, b in
            guard let x = model.drive(a), let y = model.drive(b) else { return a < b }
            return AppModel.naturalOrder(x, y)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if items.isEmpty {
                    ContentUnavailableView("The deletion list is empty", systemImage: "trash",
                                           description: Text("Mark folders for deletion with the other tools or in a drive’s folder view."))
                        .padding(.top, 40)
                }
                ForEach(ids, id: \.self) { id in
                    let list = groups[id] ?? []
                    let here = model.isMountedHere(id)
                    Card(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                if let d = model.drive(id) { RecencyDot(drive: d) }
                                Text(model.drive(id)?.name ?? id).font(.system(size: 14, weight: .semibold))
                                Text(Fmt.bytes(list.reduce(Int64(0)) { $0 + $1.size })).foregroundStyle(.secondary).monospacedDigit()
                                Spacer()
                                if here {
                                    Button("Move \(list.count) to Trash…") { confirmTrash = list }
                                        .buttonStyle(.borderedProminent)
                                        .tint(Theme.danger)
                                } else {
                                    Text("Plug this drive into this Mac to delete").font(.system(size: 12)).foregroundStyle(.secondary)
                                }
                            }
                            ForEach(list) { i in
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(i.name).font(.system(size: 13))
                                        Text(i.path).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    Text(i.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                                    Text(Fmt.bytes(i.size)).font(.system(size: 12)).monospacedDigit().frame(width: 80, alignment: .trailing)
                                    Button { model.setMark(i.driveId, i.path, size: i.size, .none) } label: { Image(systemName: "xmark.circle") }
                                        .buttonStyle(.borderless)
                                        .help("Take off the list")
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
            }
        }
    }
}
