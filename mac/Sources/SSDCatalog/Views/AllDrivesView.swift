import SwiftUI
import CatalogCore

struct AllDrivesView: View {
    @Environment(AppModel.self) private var model
    @State private var filter = ""
    @State private var selection = Set<String>()
    @State private var sortOrder: [KeyPathComparator<DriveRow>] = [KeyPathComparator(\.order)]

    var body: some View {
        let rows = model.drives.enumerated()
            .map { DriveRow(drive: $0.element, order: $0.offset, status: model.status(of: $0.element)) }
            .filter { filter.isEmpty || $0.drive.name.localizedCaseInsensitiveContains(filter) }
            .sorted(using: sortOrder)

        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom) {
                PageHeader(title: "All Drives", subtitle: "\(plural(model.drives.count, "drive")) · double-click to browse")
                TextField("Filter", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
            .padding([.horizontal, .top], 28)

            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.order) { r in
                    HStack(spacing: 8) {
                        RecencyDot(drive: r.drive, size: 7)
                        Text(r.drive.name).fontWeight(.medium)
                    }
                }
                .width(min: 140, ideal: 180)
                TableColumn("Status", value: \.lastSeen) { r in
                    Text(model.scanProgress[r.drive.id] != nil ? "Indexing…" : r.status).foregroundStyle(.secondary)
                }
                .width(min: 160, ideal: 240)
                TableColumn("Free", value: \.free) { r in
                    Text(Fmt.bytes(r.drive.free)).monospacedDigit()
                }
                .width(min: 70, ideal: 90)
                TableColumn("Used", value: \.fraction) { r in
                    HStack(spacing: 8) {
                        UsageBar(fraction: r.drive.usedFraction, height: 4)
                        Text("\(Int((r.drive.usedFraction * 100).rounded()))%").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                            .frame(width: 34, alignment: .trailing)
                    }
                }
                .width(min: 110, ideal: 150)
                TableColumn("Size", value: \.capacity) { r in
                    Text(Fmt.bytes(r.drive.capacity)).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 70, ideal: 80)
                TableColumn("Folders", value: \.folders) { r in
                    Text(Fmt.count(Int(r.drive.folderCount))).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 80)
                TableColumn("Indexed", value: \.indexed) { r in
                    Text(Fmt.ago(r.drive.indexedAt)).foregroundStyle(.secondary)
                }
                .width(min: 90, ideal: 110)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first {
                    Button("Open") { model.go(.drive(id: id, path: "")) }
                    if model.isMountedHere(id) {
                        Button("Show in Finder") { model.revealInFinder(id, "") }
                        Button("Rescan Now") { model.rescanNow(id) }
                    }
                    Divider()
                    Button("Never Track This Drive") { model.setIgnored(id, true) }
                }
            } primaryAction: { ids in
                if let id = ids.first { model.go(.drive(id: id, path: "")) }
            }
            .scrollContentBackground(.hidden)
        }
    }
}

struct DriveRow: Identifiable {
    var id: String { drive.id }
    let drive: DriveRecord
    let order: Int
    let status: String
    var lastSeen: Int64 { drive.isPlugged ? Int64.max : max(drive.lastSeenAt, drive.pluggedAt) }
    var free: Int64 { drive.free }
    var fraction: Double { drive.usedFraction }
    var capacity: Int64 { drive.capacity }
    var folders: Int64 { drive.folderCount }
    var indexed: Int64 { drive.indexedAt }
}
