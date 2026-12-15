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
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "Overview", subtitle: model.syncStatus.label)

                HStack(spacing: 14) {
                    Tile(label: "Drives", value: "\(drives.count)", detail: "\(drives.filter { $0.number != nil }.count) numbered · \(drives.filter { $0.number == nil }.count) named")
                    Tile(label: "Plugged in now", value: "\(plugged.count)", detail: plugged.isEmpty ? "None right now" : "On \(plural(macs, "Mac"))")
                    Tile(label: "Space used", value: Fmt.bytes(used), detail: "of \(Fmt.bytes(capacity))", fraction: capacity > 0 ? Double(used) / Double(capacity) : 0)
                    Button { model.openCleanUp(.summary) } label: {
                        Tile(label: "Could be freed", value: Fmt.bytes(freeable), detail: "Deletion list, duplicates and cache", opens: true)
                    }
                    .buttonStyle(.plain)
                    .help("See what makes up this total")
                }
                .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .top, spacing: 14) {
                    Card(padding: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            ListHeader(title: "Plugged in now",
                                       trailing: plugged.isEmpty ? nil : plural(plugged.count, "drive"),
                                       seeAll: plugged.count > Self.listLimit ? { model.go(.allDrives) } : nil)
                            if plugged.isEmpty {
                                Text("No drives are plugged in on any Mac.").font(.system(size: 13)).foregroundStyle(.secondary)
                                    .padding(.vertical, 8)
                            }
                            ForEach(plugged.prefix(Self.listLimit)) { d in DriveLine(drive: d) }
                        }
                    }
                    Card(padding: 16) {
                        let recent = drives.filter { !$0.isPlugged }.sorted { $0.lastSeenAt > $1.lastSeenAt }
                        VStack(alignment: .leading, spacing: 10) {
                            ListHeader(title: "Recently plugged in",
                                       trailing: recent.count > Self.listLimit ? "Last \(Self.listLimit)" : nil,
                                       seeAll: recent.count > Self.listLimit ? { model.go(.allDrives) } : nil)
                            if recent.isEmpty {
                                Text("Drives show up here after they’re ejected.").font(.system(size: 13)).foregroundStyle(.secondary)
                                    .padding(.vertical, 8)
                            }
                            ForEach(recent.prefix(Self.listLimit)) { d in DriveLine(drive: d) }
                        }
                    }
                }

                FindSpaceCard()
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

    /// Overview lists stop at five drives; "See all" opens All Drives.
    static let listLimit = 5
}

/// A card's title with a count and an optional "See all".
private struct ListHeader: View {
    let title: String
    var trailing: String? = nil
    var seeAll: (() -> Void)? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer()
            if let trailing { Text(trailing).font(.system(size: 12)).foregroundStyle(.secondary) }
            if let seeAll {
                Button("See all", action: seeAll).buttonStyle(.link).font(.system(size: 12, weight: .medium))
            }
        }
    }
}

private struct Tile: View {
    let label: String
    let value: String
    let detail: String
    var fraction: Double? = nil
    /// Shows a chevron: the tile opens a page.
    var opens = false
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    if opens { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary) }
                }
                Text(value).font(.system(size: 28, weight: .semibold)).tracking(-0.5).monospacedDigit()
                if let fraction { UsageBar(fraction: fraction).padding(.vertical, 2) }
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .contentShape(.rect)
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
                        Text("Indexing… \(plural(n, "folder"))").font(.system(size: 11)).foregroundStyle(.secondary)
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

/// "How much space do you need?": three best drives, and all of them on request.
private struct FindSpaceCard: View {
    @Environment(AppModel.self) private var model
    @State private var expanded = false
    @State private var countList = false
    @State private var marked: [String: Int64] = [:]
    @State private var cache: [String: Int64] = [:]

    var body: some View {
        @Bindable var model = model
        let need = Int64(model.spaceNeedGB * 1e9)
        let fits = SpaceFinder.find(need: need, drives: model.drives, sort: .bestFit, countDeletionList: countList,
                                    marked: marked, cache: cache).fits
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Find space").font(.system(size: 13, weight: .semibold))
                        Text("Drives with room to copy to, plugged in or not").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    NeedPicker(gb: $model.spaceNeedGB)
                }
                HStack {
                    Text(fits.isEmpty ? "No drive has room for \(Fmt.bytes(need))"
                                      : "\(plural(fits.count, "drive")) \(fits.count == 1 ? "has" : "have") room for \(Fmt.bytes(need))")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Toggle("Count deletion list as free", isOn: $countList)
                        .toggleStyle(.switch).controlSize(.mini)
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if fits.isEmpty {
                    Button("See what could be freed") { model.openCleanUp(.summary) }
                        .buttonStyle(.link).font(.system(size: 12))
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                        ForEach(expanded ? Array(fits) : Array(fits.prefix(3))) { c in FitTile(candidate: c) }
                    }
                    if fits.count > 3 {
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() }
                        } label: {
                            Label(expanded ? "Show fewer" : "Show all \(plural(fits.count, "drive"))",
                                  systemImage: expanded ? "chevron.up" : "chevron.down")
                                .labelStyle(TrailingIconLabel())
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .task(id: model.catalogVersion) {
            let engine = model.cleanupEngine()
            let r = await Task.detached(priority: .utility) { (engine.markedBytes(), engine.cacheBytes()) }.value
            marked = r.0
            cache = r.1
        }
    }
}

private struct FitTile: View {
    @Environment(AppModel.self) private var model
    let candidate: SpaceCandidate
    var body: some View {
        let d = candidate.drive
        Button { model.go(.drive(id: d.id, path: "")) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    RecencyDot(drive: d, size: 7)
                    Text(d.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Text(Fmt.bytes(candidate.free)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                }
                HStack {
                    Text(model.status(of: d)).lineLimit(1)
                    Spacer()
                    Text("free")
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
                UsageBar(fraction: d.usedFraction, height: 4).padding(.top, 4)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cardRaised, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct TrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon.font(.system(size: 9, weight: .bold)) }
    }
}

/// One segmented control: 50 GB · 150 GB · 300 GB · 500 GB · 1 TB · Other __ GB.
struct NeedPicker: View {
    @Binding var gb: Double
    static let presets: [Double] = [50, 150, 300, 500, 1000]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.presets, id: \.self) { p in
                let on = gb == p
                Button { gb = p } label: {
                    Text(p >= 1000 ? "1 TB" : "\(Int(p)) GB")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(on ? .primary : .secondary)
                        .padding(.horizontal, 11)
                        .frame(height: 24)
                        .background(on ? Theme.segmentOn : .clear, in: .rect(cornerRadius: 7))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Rectangle().fill(Theme.hairline).frame(width: 1, height: 14).padding(.horizontal, 4)
            HStack(spacing: 4) {
                Text("Other")
                TextField("–", value: Binding(get: { Self.presets.contains(gb) ? nil : gb },
                                              set: { if let v = $0, v > 0 { gb = v } }),
                          format: .number.precision(.fractionLength(0)))
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .padding(.horizontal, 6)
                    .frame(width: 52, height: 20)
                    .background(Theme.track, in: .rect(cornerRadius: 5))
                    .accessibilityLabel("Other amount in GB")
                Text("GB")
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.trailing, 6)
        }
        .padding(3)
        .background(Theme.track.opacity(0.6), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
    }
}
