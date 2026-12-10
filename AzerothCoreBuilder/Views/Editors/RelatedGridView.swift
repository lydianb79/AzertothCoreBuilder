import SwiftUI

struct RelatedGridView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    let spec: RelatedSpec
    @State private var showPicker = false
    @State private var simulate = false

    /// Loot tables keyed by their own entry (not the reverse "dropped by" view)
    private var isLootTable: Bool { spec.table.hasSuffix("_loot_template") && spec.foreignKey.caseInsensitiveCompare("Entry") == .orderedSame }
    @State private var hovered: UUID?

    var body: some View {
        if let state = model.related[spec.id] {
            VStack(alignment: .leading, spacing: 0) {
                infoBar(state)
                Divider()
                if blockedReason != nil {
                    EmptyStateView(symbol: "lock", title: "Save first", message: blockedReason!)
                } else if state.rows.isEmpty {
                    VStack(spacing: 14) {
                        EmptyStateView(symbol: spec.icon, title: "No \(spec.title.lowercased()) yet",
                                       message: spec.help ?? "Add a row to get started.")
                        addButtons.controlSize(.large)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    grid(state)
                }
            }
            .sheet(isPresented: $simulate) {
                LootSimulatorSheet(title: "\(spec.title) of \(model.displayName) · \(spec.table)",
                                   rows: (model.related[spec.id]?.rows ?? []).map { LootRow($0.values) },
                                   onSetChance: { column, key, chance in
                                       guard let state = model.related[spec.id] else { return }
                                       let itemCol = state.schema.resolve("Item") ?? "Item", refCol = state.schema.resolve("Reference") ?? "Reference"
                                       let chanceCol = state.schema.resolve("Chance") ?? "Chance"
                                       for r in state.rows {
                                           let ref = abs(r.values[refCol]?.int ?? 0)
                                           let match = column == "Item" ? (ref == 0 && r.values[itemCol]?.int == key) : ref == key
                                           if match { model.relatedBinding(spec, row: r.id, column: chanceCol).wrappedValue = .double(chance) }
                                       }
                                   })
            }
            .sheet(isPresented: $showPicker) {
                if let k = quickAddKind {
                    EntityPickerSheet(kind: k) { id in
                        guard id > 0, let col = quickAddColumn else { return }
                        model.addRelatedRow(spec, prefill: [col: .integer(id)])
                    }
                }
            }
        } else {
            EmptyStateView(symbol: "tablecells.badge.ellipsis", title: "Table not available",
                           message: "\(spec.table) does not exist in this database version.")
        }
    }

    private var blockedReason: String? {
        if model.relatedKeyIsPending(spec) {
            return "The key column for \(spec.title.lowercased()) has unsaved changes. Save the record, then edit these rows."
        }
        if model.isNew && model.relatedKey(for: spec) == 0 { return "Set the key column (e.g. Loot ID) first." }
        return nil
    }

    /// The first reference column — used for the "Add …" picker shortcut.
    private var quickAddColumn: String? {
        spec.columns.first { if case .reference = $0.kind { return true } else { return false } }?.column
    }
    private var quickAddKind: EntityKind? {
        for c in spec.columns { if case .reference(let k) = c.kind { return k } }
        return nil
    }

    private func infoBar(_ state: RelatedState) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(spec.table).font(.callout.monospaced()).foregroundStyle(.secondary)
                    if case .column(let c) = spec.keySource {
                        let k = model.relatedKey(for: spec)
                        Badge(text: "\(c) = \(k)", color: k == 0 ? .red : .blue)
                        if k == 0, let col = model.column(c) {
                            Button("Use entry as \(c)") { model.values[col] = .integer(model.recordID) }
                                .controlSize(.small)
                        }
                    }
                }
                if let help = spec.help { Text(help).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if !state.rows.isEmpty { addButtons }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var addButtons: some View {
        HStack(spacing: 8) {
            if isLootTable && !(model.related[spec.id]?.rows.isEmpty ?? true) {
                Button { simulate = true } label: { Label("Simulate…", systemImage: "dice") }
                    .help("Roll this loot table many times and see the real drop rates, including shared loot tables")
            }
            if let k = quickAddKind {
                Button {
                    showPicker = true
                } label: { Label("Add \(k.singular)…", systemImage: "plus.magnifyingglass") }
                .disabled(blockedReason != nil)
            }
            Button {
                model.addRelatedRow(spec)
            } label: { Label("Add Row", systemImage: "plus") }
            .disabled(blockedReason != nil)
        }
    }

    /// Fixed width, or nil for columns that grow (names, text).
    private func width(_ f: FieldSpec) -> CGFloat? {
        switch f.kind {
        case .reference, .dbc, .display: return nil
        case .text, .multiline, .suggestions: return nil
        case .bool: return 70
        case .enumeration: return 160
        case .flags: return 170
        case .money: return 210
        default: return 100
        }
    }

    /// Room a growing column always keeps (a reference shows ID, icon and the full name).
    private func minWidth(_ f: FieldSpec) -> CGFloat {
        switch f.kind {
        case .reference, .dbc: return 270
        case .display: return 200
        default: return width(f) ?? 160
        }
    }

    private func sized<V: View>(_ v: V, _ col: FieldSpec) -> some View {
        Group {
            if let w = width(col) { v.frame(width: w, alignment: .leading) }
            else { v.frame(minWidth: minWidth(col), maxWidth: .infinity, alignment: .leading) }
        }
    }

    private func grid(_ state: RelatedState) -> some View {
        GeometryReader { geo in
        // Scrolls sideways when the columns need more room than the pane has (instead of squeezing names away)
        ScrollView([.vertical, .horizontal]) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    ForEach(spec.columns) { col in
                        sized(Text(col.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1), col)
                    }
                    Color.clear.frame(width: 24)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)

                ForEach(Array(state.rows.enumerated()), id: \.element.id) { index, row in
                    HStack(spacing: 10) {
                        ForEach(spec.columns) { col in
                            sized(cell(col, row: row, schema: state.schema), col)
                        }
                        Button {
                            withAnimation(.snappy) { model.removeRelatedRows(spec, ids: [row.id]) }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(hovered == row.id ? .red : .secondary)
                        }
                        .buttonStyle(.plain)
                        .frame(width: 24)
                        .help("Remove row")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
                    .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                    .onHover { hovered = $0 ? row.id : (hovered == row.id ? nil : hovered) }
                }
            }
            .padding(.bottom, 20)
            .frame(minWidth: geo.size.width, alignment: .topLeading)
        }
        }
    }

    @ViewBuilder
    private func cell(_ col: FieldSpec, row: RelatedRow, schema: TableSchema) -> some View {
        // Loot rows that point to a shared loot table use Item only as a slot number
        if col.column.lowercased() == "item", let rc = schema.resolve("Reference"), let ref = row.values[rc]?.int, ref != 0 {
            HStack(spacing: 6) {
                IntegerField(value: model.relatedBinding(spec, row: row.id, column: col.column), width: 72)
                SharedLootLabel(reference: ref)
            }
        } else {
            FieldControl(spec: col, column: schema.column(col.column),
                         value: model.relatedBinding(spec, row: row.id, column: col.column), compact: true)
        }
    }
}


/// "Shared loot 1000005 · 12 items" for rows that reference reference_loot_template.
private struct SharedLootLabel: View {
    @Environment(AppModel.self) private var app
    let reference: Int64
    @State private var summary: String?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "square.stack.3d.down.right.fill").font(.caption).foregroundStyle(Wow.goldSoft)
            Text("Shared loot \(String(reference))\(summary.map { " · \($0)" } ?? "")").lineLimit(1).foregroundStyle(Wow.goldSoft)
        }
        .help("This row drops one item from the shared loot table \(reference) (reference_loot_template), used by many creatures. Item is only a slot number here.")
        .task(id: reference) {
            guard let db = app.db else { return }
            let r = try? await db.query("SELECT COUNT(*), (SELECT i.`name` FROM `reference_loot_template` l2 JOIN `item_template` i ON i.`entry` = l2.`Item` WHERE l2.`Entry` = \(abs(reference)) ORDER BY l2.`Chance` DESC LIMIT 1) FROM `reference_loot_template` WHERE `Entry` = \(abs(reference))")
            if let row = r?.rows.first {
                let n = row[0].int ?? 0, top = row[1].string
                summary = n == 0 ? "empty" : "\(n) items\(top.isEmpty ? "" : ", e.g. \(top)")"
            }
        }
    }
}
