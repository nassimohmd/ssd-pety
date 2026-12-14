import SwiftUI
import CatalogCore

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @State private var freeable: Int64 = 0

    var body: some View {
        let drives = model.drives
        let capacity = drives.reduce(Int64(0)) { $0 + $1.capacity }
        let used = drives.reduce(Int64(0)) { $0 + $1.used }
        let plugged = model.pluggedDrives
        let macs = Set(plugged.map(\.deviceId)).count

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Overview", subtitle: model.syncStatus.label)

                HStack(spacing: 14) {
                    Tile(label: "Drives", value: "\(drives.count)", detail: "\(drives.filter { $0.number != nil }.count) numbered · \(drives.filter { $0.number == nil }.count) named")
                    Tile(label: "Plugged in now", value: "\(plugged.count)", detail: plugged.isEmpty ? "None right now" : "On \(macs) Mac\(macs == 1 ? "" : "s")")
                    Tile(label: "Space used", value: Fmt.bytes(used), detail: "of \(Fmt.bytes(capacity))", fraction: capacity > 0 ? Double(used) / Double(capacity) : 0)
                    Tile(label: "Could be freed", value: Fmt.bytes(freeable), detail: "Cache, duplicates and deletion list")
                        .onTapGesture { model.go(.cleanUp) }
                }
                .fixedSize(horizontal: false, vertical: true)

                FindSpaceCard()

                HStack(alignment: .top, spacing: 14) {
                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionTitle(text: "Plugged in now", trailing: plugged.isEmpty ? nil : "\(plugged.count)")
                            if plugged.isEmpty {
                                Text("No drives are plugged in on any Mac.").font(.system(size: 13)).foregroundStyle(.secondary)
                                    .padding(.vertical, 8)
                            }
                            ForEach(plugged) { d in DriveLine(drive: d) }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionTitle(text: "Recently plugged in")
                            let recent = drives.filter { !$0.isPlugged }.sorted { $0.lastSeenAt > $1.lastSeenAt }.prefix(8)
                            if recent.isEmpty {
                                Text("Drives show up here after they’re ejected.").font(.system(size: 13)).foregroundStyle(.secondary)
                                    .padding(.vertical, 8)
                            }
                            ForEach(Array(recent)) { d in DriveLine(drive: d) }
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 1200)
            .frame(maxWidth: .infinity)
        }
        .task(id: model.catalogVersion) {
            let engine = model.cleanupEngine()
            freeable = await Task.detached(priority: .utility) { engine.totalFreeable() }.value
        }
    }
}

private struct Tile: View {
    let label: String
    let value: String
    let detail: String
    var fraction: Double? = nil
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Text(value).font(.system(size: 28, weight: .semibold)).tracking(-0.5).monospacedDigit()
                if let fraction { UsageBar(fraction: fraction).padding(.vertical, 2) }
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// One drive in a list: dot, name, where it is, free space.
struct DriveLine: View {
    @Environment(AppModel.self) private var model
    let drive: DriveRecord
    var body: some View {
        Button { model.go(.drive(id: drive.id, path: "")) } label: {
            HStack(spacing: 10) {
                RecencyDot(drive: drive)
                VStack(alignment: .leading, spacing: 2) {
                    Text(drive.name).font(.system(size: 13, weight: .medium))
                    if let n = model.scanProgress[drive.id] {
                        Text("Indexing… \(Fmt.count(n)) folders").font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        Text(model.status(of: drive)).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(Fmt.bytes(drive.free)) free").font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                    UsageBar(fraction: drive.usedFraction, height: 4).frame(width: 90)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// "How much space do you need?" with the best drives for it.
private struct FindSpaceCard: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let need = Int64(model.spaceNeedGB * 1e9)
        let fits = SpaceFinder.find(need: need, drives: model.drives, sort: .bestFit, countDeletionList: false, marked: [:], cache: [:]).fits
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionTitle(text: "Find space")
                    Spacer()
                    NeedPicker(gb: $model.spaceNeedGB)
                }
                if fits.isEmpty {
                    Text("No drive has \(Fmt.bytes(need)) free. Clean Up can show what could be removed.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 12) {
                        ForEach(fits.prefix(4)) { c in
                            Button { model.go(.drive(id: c.drive.id, path: "")) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) { RecencyDot(drive: c.drive, size: 7); Text(c.drive.name).font(.system(size: 13, weight: .semibold)) }
                                    Text("\(Fmt.bytes(c.free)) free").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                                    UsageBar(fraction: c.drive.usedFraction, height: 4)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.cardRaised, in: .rect(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Button("See all \(fits.count) drives with room") { model.go(.findSpace) }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                }
            }
        }
    }
}

/// Amount picker: presets plus a typed number, in GB.
struct NeedPicker: View {
    @Binding var gb: Double
    static let presets: [Double] = [50, 150, 300, 500, 1000]
    var body: some View {
        HStack(spacing: 6) {
            Text("I need").font(.system(size: 12)).foregroundStyle(.secondary)
            TextField("GB", value: $gb, format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 64)
                .multilineTextAlignment(.trailing)
            Text("GB").font(.system(size: 12)).foregroundStyle(.secondary)
            ForEach(Self.presets, id: \.self) { p in
                Button(p >= 1000 ? "1 TB" : "\(Int(p))") { gb = p }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(gb == p ? .primary : .secondary)
            }
        }
    }
}
