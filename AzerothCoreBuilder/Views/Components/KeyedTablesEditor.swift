import SwiftUI

/// A server table whose rows belong to one spell / skill (e.g. spell_proc.SpellId = 133).
struct KeyedTableSpec: Identifiable, Sendable {
    let table: String
    let key: String
    let title: String
    let help: String
    /// GM command that makes the server pick up changes (nil = needs a restart)
    var reload: String? = nil
    /// Better editors for some columns
    var kinds: [String: FieldKind] = [:]
    /// Rows to show instead of `key = value` (e.g. "`race` = 1 AND `class` = 2"); new rows get `prefill`
    var filter: String? = nil
    var prefill: [String: Int64] = [:]
    var id: String { table }
}

/// Loads, edits and saves the rows of several tables for one key value.
@MainActor
@Observable
final class KeyedTablesModel {
    struct TableState {
        var schema: TableSchema
        var rows: [RelatedRow]
        var original: [[String: SQLValue]]
    }

    let specs: [KeyedTableSpec]
    let key: Int64
    let label: String
    var tables: [String: TableState] = [:]
    var loading = true
    var saving = false

    init(specs: [KeyedTableSpec], key: Int64, label: String) {
        self.specs = specs; self.key = key; self.label = label
    }

    func load(_ db: WorldDatabase) async {
        loading = true
        var out: [String: TableState] = [:]
        for spec in specs {
            guard let s = try? await db.schema(spec.table) else { continue }
            let k = s.resolve(spec.key) ?? spec.key
            let rows = (try? await db.fetchRows(spec.table, where: spec.filter ?? "\(SQL.ident(k)) = \(key)")) ?? []
            out[spec.table] = TableState(schema: s, rows: rows.map { RelatedRow(values: $0) }, original: rows)
        }
        tables = out
        loading = false
    }

    func isDirty(_ table: String) -> Bool {
        guard let t = tables[table] else { return false }
        return t.rows.map(\.values) != t.original
    }
    var isDirty: Bool { specs.contains { isDirty($0.table) } }

    func addRow(_ spec: KeyedTableSpec) {
        guard var t = tables[spec.table] else { return }
        var row = t.schema.blankRow
        if spec.filter == nil { row[t.schema.resolve(spec.key) ?? spec.key] = .integer(key) }
        for (c, v) in spec.prefill { row[t.schema.resolve(c) ?? c] = .integer(v) }
        t.rows.append(RelatedRow(values: row))
        tables[spec.table] = t
    }

    func remove(_ spec: KeyedTableSpec, _ id: UUID) { tables[spec.table]?.rows.removeAll { $0.id == id } }

    func binding(_ spec: KeyedTableSpec, _ row: UUID, _ column: String) -> Binding<SQLValue> {
        Binding(get: { [weak self] in
            self?.tables[spec.table]?.rows.first { $0.id == row }?.values[column] ?? .null
        }, set: { [weak self] v in
            guard let self, let i = self.tables[spec.table]?.rows.firstIndex(where: { $0.id == row }) else { return }
            self.tables[spec.table]!.rows[i].values[column] = v
        })
    }

    func revert() {
        for (k, var t) in tables { t.rows = t.original.map { RelatedRow(values: $0) }; tables[k] = t }
    }

    func statements() -> [String] {
        var out: [String] = []
        for spec in specs where isDirty(spec.table) {
            guard let t = tables[spec.table] else { continue }
            let k = t.schema.resolve(spec.key) ?? spec.key
            if let f = spec.filter {
                out.append("DELETE FROM \(SQL.ident(spec.table)) WHERE \(f);")
            } else {
                out.append(SQLBuilder.delete(spec.table, key: [k: .integer(key)]))
            }
            let rows = t.rows.map { r -> [String: SQLValue] in var v = r.values; if spec.filter == nil { v[k] = .integer(key) }; return v }
            if let s = SQLBuilder.insert(spec.table, schema: t.schema, rows: rows) { out.append(s) }
        }
        return out
    }

    func save(app: AppModel) async {
        guard let db = app.db else { return }
        let sql = statements()
        guard !sql.isEmpty else { return }
        saving = true
        defer { saving = false }
        do {
            try await db.transaction(sql)
            let reloads = specs.filter { isDirty($0.table) }.compactMap(\.reload)
            let needsRestart = specs.contains { isDirty($0.table) && $0.reload == nil }
            app.journal.add(ChangeEntry(title: "Updated server data for \(label)", kind: nil, entityID: key,
                                        sql: sql.joined(separator: "\n"), database: db.worldName))
            for (k, var t) in tables { t.original = t.rows.map(\.values); tables[k] = t }
            if app.soap != nil && Prefs.autoReload && !reloads.isEmpty {
                await app.runReloads(reloads)
            } else {
                app.show(.success, "Saved \(label)" + (needsRestart ? " — some changes apply after a server restart" : ""))
            }
        } catch {
            app.show(.error, error.localizedDescription)
        }
    }
}

/// Editable grids for the tables of a KeyedTablesModel: tables with rows are shown, empty ones can be added.
struct KeyedTablesEditor: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: KeyedTablesModel
    @State private var opened: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("SERVER DATA").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                if model.isDirty { Badge(text: "UNSAVED", color: .orange) }
                Spacer()
                let empty = model.specs.filter { model.tables[$0.table] != nil && model.tables[$0.table]!.rows.isEmpty && !opened.contains($0.table) }
                if !empty.isEmpty {
                    Menu {
                        ForEach(empty) { spec in
                            Button(spec.title) { opened.insert(spec.table); model.addRow(spec) }
                        }
                    } label: { Label("Add", systemImage: "plus") }
                    .fixedSize()
                    .help("Add server data from another table")
                }
                if model.isDirty {
                    Button("Revert") { model.revert() }
                    Button { Task { await model.save(app: app) } } label: { Label("Save", systemImage: "square.and.arrow.down") }
                        .buttonStyle(WowButtonStyle())
                        .disabled(model.saving)
                }
            }
            .buttonStyle(WowSecondaryButtonStyle())
            .controlSize(.small)
            if model.loading {
                ProgressView().controlSize(.small)
            } else {
                let shown = model.specs.filter { (model.tables[$0.table]?.rows.isEmpty == false) || opened.contains($0.table) }
                if shown.isEmpty {
                    Text("No server-side overrides for this one. The client data above is what the server uses.")
                        .font(.callout).foregroundStyle(Wow.muted)
                }
                ForEach(shown) { spec in table(spec) }
            }
        }
    }

    @ViewBuilder
    private func table(_ spec: KeyedTableSpec) -> some View {
        if let t = model.tables[spec.table] {
            let key = t.schema.resolve(spec.key) ?? spec.key
            let fixed = Set(spec.prefill.keys.map { $0.lowercased() })
            let cols = t.schema.columns.filter { ($0.name != key || spec.filter != nil) && $0.name != "VerifiedBuild" && !fixed.contains($0.name.lowercased()) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(spec.title).font(Wow.font(14)).foregroundStyle(Wow.gold)
                    Text(spec.table).font(.caption.monospaced()).foregroundStyle(Wow.muted)
                    Spacer()
                    Button { model.addRow(spec) } label: { Image(systemName: "plus") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                        .help("Add a row")
                }
                Text(spec.help).font(.caption).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                        GridRow {
                            ForEach(cols, id: \.name) { c in
                                Text(c.name).font(.caption.weight(.semibold)).foregroundStyle(Wow.cream.opacity(0.8))
                            }
                            Color.clear.frame(width: 1, height: 1)
                        }
                        ForEach(t.rows) { row in
                            GridRow {
                                ForEach(cols, id: \.name) { c in
                                    FieldControl(spec: FieldSpec(c.name, c.name, spec.kinds[c.name.lowercased()] ?? .auto), column: c,
                                                 value: model.binding(spec, row.id, c.name), compact: true)
                                        .frame(minWidth: minWidth(c, spec), alignment: .leading)
                                }
                                Button(role: .destructive) { model.remove(spec, row.id) } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless)
                                    .help("Remove this row")
                            }
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.25)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Wow.goldDark.opacity(0.6)))
        }
    }

    private func minWidth(_ c: ColumnInfo, _ spec: KeyedTableSpec) -> CGFloat {
        if case .dbc = spec.kinds[c.name.lowercased()] ?? .auto { return 240 }
        if case .reference = spec.kinds[c.name.lowercased()] ?? .auto { return 240 }
        if case .flags = spec.kinds[c.name.lowercased()] ?? .auto { return 180 }
        if ["varchar", "char", "text", "mediumtext"].contains(c.dataType) { return 200 }
        return 80
    }
}
