import SwiftUI

/// Changes one field on every record that matches the list's current search and filters.
struct BulkEditSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let list: EntityListModel

    enum Operation: String, CaseIterable, Identifiable {
        case set = "Set to", add = "Add", percent = "Change by %", setFlags = "Turn on flags", clearFlags = "Turn off flags"
        var id: String { rawValue }
    }

    @State private var schema: TableSchema?
    @State private var column = ""
    @State private var op: Operation = .set
    @State private var value: SQLValue = .null
    @State private var amount = 0.0
    @State private var includeStock = false
    @State private var matching: Int64 = 0
    @State private var stockMatching: Int64 = 0
    @State private var preview: [(id: Int64, name: String, old: String, new: String)] = []
    @State private var busy = false
    @State private var error: String?

    private var def: EntityDefinition { list.def }
    private var fields: [FieldSpec] {
        guard let schema else { return [] }
        let specs = (def.sections.flatMap(\.fields)).filter { schema.has($0.column) && $0.column.lowercased() != def.primaryKey.lowercased() }
        let known = Set(specs.map { $0.column.lowercased() })
        let others = schema.columns.filter { !known.contains($0.name.lowercased()) && $0.name.lowercased() != def.primaryKey.lowercased() }.map { FieldSpec($0.name, $0.name) }
        return specs + others
    }
    private var spec: FieldSpec? { fields.first { $0.column == column } }
    private var columnInfo: ColumnInfo? { schema?.column(column) }
    private var isFlags: Bool { if case .flags = spec?.kind { return true }; return false }
    private var isNumeric: Bool { columnInfo.map { $0.isInteger || $0.isDecimal } ?? false }
    private var operations: [Operation] {
        if isFlags { return [.set, .setFlags, .clearFlags] }
        return isNumeric ? [.set, .add, .percent] : [.set]
    }
    private var scope: String {
        let base = list.whereClause
        return includeStock ? base : "(\(base)) AND \(Prefs.customCondition(def.kind, column: SQL.ident(def.primaryKey)))"
    }

    /// SQL expression for the new value.
    private var expression: String? {
        guard let c = schema?.resolve(column) else { return nil }
        let col = SQL.ident(c)
        switch op {
        case .set: return value.sqlLiteral
        case .add: return "\(col) + \(amount)"
        case .percent:
            let e = "\(col) * \(1 + amount / 100)"
            return columnInfo?.isInteger == true ? "ROUND(\(e))" : e
        case .setFlags: return "\(col) | \(value.int ?? 0)"
        case .clearFlags: return "\(col) & ~\(value.int ?? 0)"
        }
    }

    private var sql: String? {
        guard let c = schema?.resolve(column), let e = expression else { return nil }
        return "UPDATE \(SQL.ident(def.table)) SET \(SQL.ident(c)) = \(e) WHERE \(scope);"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                IconTile(symbol: "slider.horizontal.below.square.and.square.filled", color: .orange, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bulk Edit \(def.kind.title)").font(Wow.font(18)).foregroundStyle(Wow.gold)
                    Text("Changes every \(def.kind.singular.lowercased()) that matches the list's current search and filters.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Field").foregroundStyle(Wow.muted)
                    Picker("", selection: $column) {
                        Text("Choose…").tag("")
                        ForEach(fields) { f in Text(f.label == f.column ? f.column : "\(f.label)  (\(f.column))").tag(f.column) }
                    }
                    .labelsHidden().frame(width: 360)
                }
                if !column.isEmpty {
                    GridRow {
                        Text("Change").foregroundStyle(Wow.muted)
                        Picker("", selection: $op) { ForEach(operations) { Text($0.rawValue).tag($0) } }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    GridRow {
                        Text(op == .add ? "Amount" : (op == .percent ? "Percent" : "Value")).foregroundStyle(Wow.muted)
                        Group {
                            switch op {
                            case .add, .percent:
                                HStack {
                                    TextField("", value: $amount, format: .number).textFieldStyle(.roundedBorder).frame(width: 100)
                                    Text(op == .percent ? "% (e.g. 10 or −25)" : "(negative to subtract)").font(.caption).foregroundStyle(.secondary)
                                }
                            default:
                                if let spec { FieldControl(spec: spec, column: columnInfo, value: $value).frame(width: 360, alignment: .leading) }
                            }
                        }
                    }
                }
                GridRow {
                    Text("Records").foregroundStyle(Wow.muted)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(matching) will change").font(.callout.weight(.semibold))
                        if stockMatching > 0 {
                            Toggle("Also change \(stockMatching) stock record\(stockMatching == 1 ? "" : "s")", isOn: $includeStock)
                                .toggleStyle(.checkbox)
                                .help("Stock AzerothCore data — changing it is fine for your server, but keep it in mind for updates")
                        }
                    }
                }
            }
            if !preview.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("PREVIEW").font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    ForEach(preview, id: \.id) { p in
                        HStack {
                            Text(verbatim: "\(p.id)").monospacedDigit().foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                            Text(p.name).lineLimit(1).frame(width: 220, alignment: .leading)
                            Text(p.old).foregroundStyle(.secondary).lineLimit(1)
                            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                            Text(p.new).foregroundStyle(Wow.gold).lineLimit(1)
                        }
                        .font(.callout)
                    }
                    if matching > Int64(preview.count) { Text("… and \(matching - Int64(preview.count)) more").font(.caption).foregroundStyle(.secondary) }
                }
                .card(padding: 10)
            }
            if let sql {
                Text(sql).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(busy ? "Applying…" : "Change \(matching) Record\(matching == 1 ? "" : "s")") { Task { await apply() } }
                    .buttonStyle(WowButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(sql == nil || matching == 0 || busy)
            }
        }
        .padding(20)
        .frame(width: 720)
        .background(WowBackground())
        .task {
            schema = try? await app.db?.schema(def.table)
            await refresh()
        }
        .task(id: "\(column)|\(op)|\(value)|\(amount)|\(includeStock)") { await refresh() }
        .onChange(of: column) {
            op = .set
            value = columnInfo.map { $0.initialValue } ?? .null
            amount = 0
        }
    }

    private func refresh() async {
        guard let db = app.db else { return }
        let custom = Prefs.customCondition(def.kind, column: SQL.ident(def.primaryKey))
        matching = (try? await db.count(def.table, where: scope)) ?? 0
        stockMatching = (try? await db.count(def.table, where: "(\(list.whereClause)) AND NOT (\(custom))")) ?? 0
        guard let c = schema?.resolve(column), let e = expression else { preview = []; return }
        let pk = SQL.ident(def.primaryKey), name = SQL.ident(def.nameColumn), col = SQL.ident(c)
        if let r = try? await db.query("SELECT \(pk), \(name), \(col), \(e) FROM \(SQL.ident(def.table)) WHERE \(scope) ORDER BY \(pk) LIMIT 8") {
            preview = r.rows.map { ($0[0].int ?? 0, $0[1].string, $0[2].description, $0[3].description) }
            error = nil
        } else {
            preview = []
        }
    }

    private func apply() async {
        guard let db = app.db, let sql else { return }
        busy = true
        defer { busy = false }
        do {
            try await db.transaction([sql])
            app.journal.add(ChangeEntry(title: "Bulk edit: \(spec?.label ?? column) on \(matching) \(def.kind.title.lowercased())", sql: sql, database: db.worldName))
            app.names.clear()
            app.listRevision += 1
            app.show(.success, "Changed \(matching) \(def.kind.title.lowercased())")
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
