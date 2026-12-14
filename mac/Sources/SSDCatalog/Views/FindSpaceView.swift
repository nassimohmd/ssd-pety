import SwiftUI
import CatalogCore

struct FindSpaceView: View {
    @Environment(AppModel.self) private var model
    @State private var sort: SpaceSort = .bestFit
    @State private var countList = false
    @State private var marked: [String: Int64] = [:]
    @State private var cache: [String: Int64] = [:]

    var body: some View {
        @Bindable var model = model
        let need = Int64(model.spaceNeedGB * 1e9)
        let result = SpaceFinder.find(need: need, drives: model.drives, sort: sort, countDeletionList: countList, marked: marked, cache: cache)

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: "Find Space", subtitle: "Drives with enough room to copy to, including ones that aren’t plugged in.")

                Card {
                    HStack(spacing: 16) {
                        NeedPicker(gb: $model.spaceNeedGB)
                        Spacer()
                        Toggle("Count the deletion list as free", isOn: $countList).toggleStyle(.switch).controlSize(.small)
                        Picker("Sort", selection: $sort) {
                            ForEach(SpaceSort.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 300)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(text: "Has room for \(Fmt.bytes(need))", trailing: "\(result.fits.count) drives")
                    if result.fits.isEmpty {
                        Text("No drive has that much free right now.").foregroundStyle(.secondary).font(.system(size: 13))
                    }
                    ForEach(result.fits) { c in SpaceRow(candidate: c, need: need) }
                }

                if !result.almost.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle(text: "Could fit after clean up", trailing: "\(result.almost.count) drives")
                        ForEach(result.almost) { c in AlmostRow(candidate: c) }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .task(id: model.catalogVersion) {
            let engine = model.cleanupEngine()
            let r = await Task.detached(priority: .utility) { (engine.markedBytes(), engine.cacheBytes()) }.value
            marked = r.0
            cache = r.1
        }
    }
}

private struct SpaceRow: View {
    @Environment(AppModel.self) private var model
    let candidate: SpaceCandidate
    let need: Int64
    var body: some View {
        let d = candidate.drive
        Button { model.go(.drive(id: d.id, path: "")) } label: {
            HStack(spacing: 14) {
                RecencyDot(drive: d)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.name).font(.system(size: 14, weight: .semibold))
                    Text(model.status(of: d)).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(width: 260, alignment: .leading)
                // The bar shows what's used, plus what the copy would take.
                GeometryReader { g in
                    let w = g.size.width
                    let cap = max(1, Double(d.capacity))
                    let usedW = w * Double(d.capacity - candidate.free) / cap
                    let needW = w * Double(need) / cap
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.track)
                        Capsule().fill(Theme.fill.opacity(0.85)).frame(width: max(4, usedW))
                        Capsule().fill(Theme.plugged.opacity(0.7)).frame(width: max(3, needW)).offset(x: usedW)
                    }
                }
                .frame(height: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Fmt.bytes(candidate.free)) free").font(.system(size: 13, weight: .medium)).monospacedDigit()
                    Text("\(Fmt.bytes(candidate.leftAfter)) left after").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(width: 130, alignment: .trailing)
            }
            .padding(14)
            .background(Theme.card, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct AlmostRow: View {
    @Environment(AppModel.self) private var model
    let candidate: SpaceCandidate
    var body: some View {
        let d = candidate.drive
        HStack(spacing: 14) {
            RecencyDot(drive: d)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).font(.system(size: 14, weight: .semibold))
                Text("\(Fmt.bytes(candidate.free)) free now").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if candidate.fromCache > 0 { Text("+ \(Fmt.bytes(candidate.fromCache)) cache & proxies").font(.system(size: 12)).monospacedDigit() }
                if candidate.fromList > 0 { Text("+ \(Fmt.bytes(candidate.fromList)) on the deletion list").font(.system(size: 12)).monospacedDigit() }
            }
            .foregroundStyle(.secondary)
            Button("Review") {
                model.cleanupDriveFilter = d.id
                model.go(.cleanUp)
            }
            .buttonStyle(.bordered)
        }
        .padding(14)
        .background(Theme.card, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline))
    }
}
