import SwiftUI

/// Display ID field with a "Browse…" button that opens the visual picker.
struct DisplayField: View {
    @Environment(AppModel.self) private var app
    let catalog: DisplayCatalog
    @Binding var value: SQLValue
    var compact = false
    @State private var show = false

    var body: some View {
        HStack(spacing: 6) {
            if catalog == .item, !compact {
                ItemIconView(displayID: value.int ?? 0, size: 22)
            }
            IntegerField(value: $value, width: compact ? 80 : 110)
            Button { show = true } label: {
                if compact { Image(systemName: "square.grid.2x2") } else { Label("Browse…", systemImage: "square.grid.2x2") }
            }
            .controlSize(.small)
            .disabled(app.models == nil)
            .help(app.models == nil ? "Add your WoW client in Settings → Client Data to browse" : "Pick visually")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $show) {
            DisplayPicker(catalog: catalog, current: value.int ?? 0) { value = .integer($0) }
        }
    }
}

/// Gallery of all creature / object models (rendered) or item icons, searchable.
struct DisplayPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let catalog: DisplayCatalog
    let current: Int64
    let pick: (Int64) -> Void
    @State private var all: [(id: Int64, name: String, detail: String)] = []
    @State private var query = ""
    @State private var selected: Int64?
    @State private var loading = true

    private var shown: [(id: Int64, name: String, detail: String)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        if let id = Int64(q) { return all.filter { String($0.id).hasPrefix(String(id)) } }
        let words = q.lowercased().split(separator: " ")
        return all.filter { e in
            let hay = (e.name + " " + e.detail).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(title).font(Wow.font(18)).foregroundStyle(Wow.gold)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(catalog == .item ? "Search icons (e.g. sword, helm, potion)" : "Search models (e.g. gnoll, chest, banner)", text: $query)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.45)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Wow.goldDark, lineWidth: 1))
                .frame(width: 340)
            }
            .padding(14)
            Divider()
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let list = shown
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: catalog == .item ? 92 : 128), spacing: 10)], spacing: 10) {
                        ForEach(list.prefix(3000), id: \.id) { e in cell(e) }
                    }
                    .padding(14)
                }
                if list.count > 3000 {
                    Text("Showing 3,000 of \(list.count) — search to narrow down").font(.caption).foregroundStyle(.secondary).padding(.bottom, 6)
                }
            }
            Divider()
            HStack {
                Text("\(shown.count) of \(all.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Display \(selected.map(String.init) ?? "")") {
                    if let selected { pick(selected) }
                    dismiss()
                }
                .buttonStyle(WowButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil)
            }
            .padding(12)
        }
        .frame(minWidth: 820, idealWidth: 960, minHeight: 600, idealHeight: 720)
        .background(WowBackground())
        .task {
            guard let lib = app.models else { return }
            let kind = catalog
            var items = await Task.detached(priority: .userInitiated) { lib.catalog(kind) }.value
            // the current display first
            if let i = items.firstIndex(where: { $0.id == current }) { items.insert(items.remove(at: i), at: 0) }
            all = items
            selected = current > 0 ? current : nil
            loading = false
        }
    }

    private var title: String {
        switch catalog {
        case .creature: return "Choose a Creature Model"
        case .gameObject: return "Choose an Object Model"
        case .item: return "Choose an Item Look"
        }
    }

    private func cell(_ e: (id: Int64, name: String, detail: String)) -> some View {
        let isSelected = selected == e.id
        return VStack(spacing: 4) {
            switch catalog {
            case .item:
                ItemIconView(displayID: e.id, size: 56)
            case .creature:
                ModelThumbnail(kind: .creature, kindKey: "c", displayID: e.id, size: 104) { placeholder }
            case .gameObject:
                ModelThumbnail(kind: .gameObject, kindKey: "g", displayID: e.id, size: 104) { placeholder }
            }
            Text(e.name).font(.caption).lineLimit(1).foregroundStyle(isSelected ? Wow.gold : Wow.cream)
            Text(verbatim: "\(e.id)\(e.detail.isEmpty ? "" : " · " + e.detail)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(6)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Wow.red.opacity(0.45) : Color.black.opacity(0.25)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isSelected ? Wow.goldSoft : Wow.goldDark.opacity(0.6), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { pick(e.id); dismiss() }
        .onTapGesture { selected = e.id }
        .help(e.detail.isEmpty ? e.name : "\(e.name)\n\(e.detail)")
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.35)).frame(width: 104, height: 104)
            .overlay(ProgressView().controlSize(.small))
    }
}
