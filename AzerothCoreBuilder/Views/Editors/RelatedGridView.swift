import SwiftUI

struct RelatedGridView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    let spec: RelatedSpec
    @State private var showPicker = false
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

    private func width(_ f: FieldSpec) -> CGFloat? {
        switch f.kind {
        case .reference, .dbc: return nil
        case .text, .multiline, .suggestions: return nil
        case .bool: return 60
        case .enumeration: return 150
        case .decimal: return 80
        default: return 80
        }
    }

    private func grid(_ state: RelatedState) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    ForEach(spec.columns) { col in
                        Text(col.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: width(col), alignment: .leading)
                            .frame(maxWidth: width(col) == nil ? .infinity : nil, alignment: .leading)
                    }
                    Color.clear.frame(width: 24)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)

                ForEach(Array(state.rows.enumerated()), id: \.element.id) { index, row in
                    HStack(spacing: 10) {
                        ForEach(spec.columns) { col in
                            cell(col, row: row, schema: state.schema)
                                .frame(width: width(col), alignment: .leading)
                                .frame(maxWidth: width(col) == nil ? .infinity : nil, alignment: .leading)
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
        }
    }

    private func cell(_ col: FieldSpec, row: RelatedRow, schema: TableSchema) -> some View {
        FieldControl(spec: col, column: schema.column(col.column),
                     value: model.relatedBinding(spec, row: row.id, column: col.column), compact: true)
    }
}
