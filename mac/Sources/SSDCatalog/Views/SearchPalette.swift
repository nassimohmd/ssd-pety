import SwiftUI
import CatalogCore

/// ⌘K search across every folder on every drive.
struct SearchPalette: View {
    @Environment(AppModel.self) private var model
    @State private var result = SearchResult(hits: [], total: 0, suggestion: nil)
    @State private var selected = 0
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .top) {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundStyle(.secondary)
                    TextField("Search folders on every drive", text: $model.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 19))
                        .focused($focused)
                        .onSubmit { openSelected() }
                    if !model.searchText.isEmpty {
                        Button { model.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)

                if !model.searchText.isEmpty {
                    Divider()
                    results
                } else {
                    Divider()
                    tips
                }
            }
            .frame(width: 680)
            .background(Theme.card.opacity(0.9), in: .rect(cornerRadius: 22))
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .shadow(color: .black.opacity(0.35), radius: 40, y: 20)
            .padding(.top, 70)
        }
        .onAppear { focused = true }
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(.downArrow) { selected = min(selected + 1, max(0, result.hits.count - 1)); return .handled }
        .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
        .task(id: model.searchText + "|\(model.catalogVersion)") {
            let q = model.searchText
            let index = model.index
            try? await Task.sleep(for: .milliseconds(60))
            if Task.isCancelled { return }
            let r = await Task.detached(priority: .userInitiated) { index.search(q, limit: 60) }.value
            if Task.isCancelled { return }
            result = r
            selected = 0
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let s = result.suggestion {
                Button { model.searchText = s } label: {
                    Text("Did you mean \(Text(s).fontWeight(.semibold).foregroundStyle(.primary))").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 18).padding(.top, 10)
            }
            if result.hits.isEmpty {
                Text("No folders match").foregroundStyle(.secondary).font(.system(size: 13))
                    .padding(18)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(result.hits.enumerated()), id: \.element.id) { i, hit in
                                SearchRow(hit: hit, selected: i == selected)
                                    .id(i)
                                    .onTapGesture { selected = i; openSelected() }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 440)
                    .onChange(of: selected) { proxy.scrollTo(selected) }
                }
                Text(result.total > result.hits.count ? "Showing \(result.hits.count) of \(Fmt.count(result.total))" : "\(result.total) folder\(result.total == 1 ? "" : "s")")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 18).padding(.bottom, 10)
            }
        }
    }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Search by any part of a name, in any order. Typos are fine.").foregroundStyle(.secondary)
            Text("Filters:  ssd:14   size:>100gb   added:2024-03   plugged").foregroundStyle(.tertiary)
                .font(.system(size: 12, design: .monospaced))
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
    }

    private func openSelected() {
        guard result.hits.indices.contains(selected) else { return }
        let h = result.hits[selected]
        model.go(.drive(id: h.driveId, path: h.folder.path))
        close()
    }

    private func close() { model.showSearch = false }
}

private struct SearchRow: View {
    @Environment(AppModel.self) private var model
    let hit: SearchHit
    let selected: Bool
    var body: some View {
        let d = model.drive(hit.driveId)
        HStack(spacing: 12) {
            Image(systemName: "folder.fill").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(highlighted(hit.folder.name, hit.highlight)).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.85)).lineLimit(1)
                Text(hit.folder.parentPath.isEmpty ? "Top level" : hit.folder.parentPath)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(Fmt.bytes(hit.folder.size)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            if let d {
                HStack(spacing: 5) {
                    RecencyDot(drive: d, size: 6)
                    Text(d.name).font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Theme.track, in: .capsule)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(selected ? Color.primary.opacity(0.09) : .clear, in: .rect(cornerRadius: 10))
        .contentShape(.rect)
    }
}
