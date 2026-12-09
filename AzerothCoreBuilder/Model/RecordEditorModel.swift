import SwiftUI

struct RelatedRow: Identifiable, Hashable {
    var id = UUID()
    var values: [String: SQLValue]
}

struct ExtensionState {
    var schema: TableSchema
    var values: [String: SQLValue]
    var original: [String: SQLValue]
    var existed: Bool
}

struct RelatedState {
    var schema: TableSchema
    var rows: [RelatedRow]
    var original: [[String: SQLValue]]
    /// The foreign-key value the rows were loaded for.
    var keyValue: Int64
}

@MainActor
@Observable
final class RecordEditorModel: Identifiable {
    let def: EntityDefinition
    @ObservationIgnored let app: AppModel
    let id = UUID()

    private(set) var recordID: Int64
    private(set) var isNew: Bool
    var schema: TableSchema?
    var values: [String: SQLValue] = [:]
    private(set) var original: [String: SQLValue] = [:]
    var extensions: [String: ExtensionState] = [:]
    var related: [String: RelatedState] = [:]
    /// SmartAI script (creatures and game objects only).
    var smart: SmartScriptModel?
    /// Gossip dialog tree and trainer (creatures only).
    var gossip: GossipModel?
    var trainer: TrainerModel?
    /// Set when the model was built by `duplicate`, so `load()` keeps the copied values.
    private var prepared = false

    var undoStack: [EditorSnapshot] = []
    var redoStack: [EditorSnapshot] = []
    @ObservationIgnored var undoKey: String?
    @ObservationIgnored var undoTime = Date.distantPast

    /// Increases after every successful save (views that show database state refresh on it).
    var saveCount = 0

    /// Spawn table entry column, resolved from the schema on load (id or legacy id1).
    var spawnEntryColumn: String?

    /// The record as it is in the stock reference (nil = not loaded / not a stock record).
    var stock: StockSnapshot?

    var subEditors: [SubEditor] { [gossip as SubEditor?, trainer as SubEditor?].compactMap { $0 } }

    var isLoading = false
    var isSaving = false
    var loadError: String?

    init(def: EntityDefinition, app: AppModel, recordID: Int64, isNew: Bool = false) {
        self.def = def
        self.app = app
        self.recordID = recordID
        self.isNew = isNew
    }

    private var db: WorldDatabase? { app.db }

    // MARK: - Accessors

    func column(_ name: String) -> String? { schema?.resolve(name) }

    func value(_ name: String) -> SQLValue {
        guard let c = column(name) else { return .null }
        return values[c] ?? .null
    }

    func binding(_ name: String) -> Binding<SQLValue> {
        Binding(get: { self.value(name) }, set: { newValue in
            guard let c = self.column(name), self.values[c] != newValue else { return }
            self.checkpoint("v:\(c)")
            self.values[c] = newValue
        })
    }

    func extBinding(_ table: String, _ name: String) -> Binding<SQLValue> {
        Binding(get: {
            guard let e = self.extensions[table], let c = e.schema.resolve(name) else { return .null }
            return e.values[c] ?? .null
        }, set: { newValue in
            guard let c = self.extensions[table]?.schema.resolve(name), self.extensions[table]?.values[c] != newValue else { return }
            self.checkpoint("e:\(table).\(c)")
            self.extensions[table]?.values[c] = newValue
        })
    }

    var displayName: String {
        let n = value(def.nameColumn).string
        return n.isEmpty ? "Unnamed \(def.kind.singular)" : n
    }

    var subtitle: String? {
        guard let s = def.subtitleColumn else { return nil }
        let v = value(s).string
        return v.isEmpty ? nil : v
    }

    var isCustom: Bool { Prefs.isCustom(def.kind, recordID) }

    var smartSourceType: Int64? {
        switch def.kind {
        case .creature: return 0
        case .gameObject: return 1
        default: return nil
        }
    }

    /// creature_text grouped by GroupID (live, including unsaved edits) — used by the SmartAI editor.
    var textGroups: [Int64: [String]]? {
        guard let t = related["texts"] else { return nil }
        var out: [Int64: [String]] = [:]
        for r in t.rows {
            let g = r.values[t.schema.resolve("GroupID") ?? "GroupID"]?.int ?? 0
            out[g, default: []].append(r.values[t.schema.resolve("Text") ?? "Text"]?.string ?? "")
        }
        return out
    }

    // MARK: - Dirty tracking

    private func normalized(_ row: [String: SQLValue], _ schema: TableSchema) -> [String: SQLValue] {
        var out: [String: SQLValue] = [:]
        for c in schema.columns { out[c.name] = c.coerce(row[c.name] ?? c.initialValue) }
        return out
    }

    var changedColumns: [String: SQLValue] {
        guard let schema else { return [:] }
        let a = normalized(values, schema), b = normalized(original, schema)
        return a.filter { b[$0.key] != $0.value }
    }

    func isExtensionDirty(_ table: String) -> Bool {
        guard let e = extensions[table] else { return false }
        return normalized(e.values, e.schema) != normalized(e.original, e.schema)
    }

    func isRelatedDirty(_ id: String) -> Bool {
        guard let r = related[id] else { return false }
        return r.rows.map { normalized($0.values, r.schema) } != r.original.map { normalized($0, r.schema) }
    }

    var isDirty: Bool {
        if isNew { return true }
        if !changedColumns.isEmpty { return true }
        if extensions.keys.contains(where: isExtensionDirty) { return true }
        if smart?.isDirty == true { return true }
        if subEditors.contains(where: { $0.isDirty }) { return true }
        return related.keys.contains(where: isRelatedDirty)
    }

    func relatedKey(for spec: RelatedSpec) -> Int64 {
        switch spec.keySource {
        case .primaryKey: return recordID
        case .column(let c): return value(c).int ?? 0
        }
    }

    /// True when the related key column has unsaved edits (editing that tab is then blocked).
    func relatedKeyIsPending(_ spec: RelatedSpec) -> Bool {
        guard case .column(let c) = spec.keySource, let col = column(c), !isNew else { return false }
        return changedColumns[col] != nil
    }

    // MARK: - Load

    func load() async {
        guard let db else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            if prepared {
                try await loadSubEditors(db)
                loadError = nil
                return
            }
            guard let schema = try await db.schema(def.table) else { throw MySQLError(code: 0, sqlState: "", message: "Table \(def.table) not found") }
            self.schema = schema
            let pk = schema.resolve(def.primaryKey) ?? def.primaryKey
            if isNew {
                var row = schema.blankRow
                for (k, v) in def.newRecordDefaults { if let c = schema.resolve(k) { row[c] = v } }
                row[pk] = .integer(recordID)
                values = row
                original = row
            } else {
                guard let row = try await db.fetchRows(def.table, where: "\(SQL.ident(pk)) = \(recordID)").first else {
                    loadError = "\(def.kind.singular) \(recordID) no longer exists."
                    return
                }
                values = row
                original = row
            }
            for ext in def.extensions {
                guard let s = try await db.schema(ext.table) else { continue }
                let fk = s.resolve(ext.foreignKey) ?? ext.foreignKey
                var row = isNew ? nil : try await db.fetchRows(ext.table, where: "\(SQL.ident(fk)) = \(recordID)").first
                let existed = row != nil
                if row == nil { row = s.blankRow; row![fk] = .integer(recordID) }
                extensions[ext.table] = ExtensionState(schema: s, values: row!, original: row!, existed: existed)
            }
            for spec in def.related {
                try await loadRelated(spec)
            }
            if let source = smartSourceType {
                let s = SmartScriptModel(sourceType: source, entry: recordID)
                try await s.load(db)
                smart = s.schema == nil ? nil : s
            }
            try await loadSubEditors(db)
            if let t = def.spawnTable { spawnEntryColumn = await db.spawnEntryColumn(t) }
            await loadStock()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func loadSubEditors(_ db: WorldDatabase) async throws {
        guard def.kind == .creature else { return }
        if gossip == nil {
            let g = GossipModel()
            try await g.load(root: value("gossip_menu_id").int ?? 0, db: db)
            gossip = g.menuSchema == nil ? nil : g
        }
        if trainer == nil {
            let t = TrainerModel(creatureID: recordID)
            try await t.load(db: db, isNew: isNew)
            trainer = t.available ? t : nil
        }
    }

    func loadRelated(_ spec: RelatedSpec) async throws {
        guard let db, let s = try await db.schema(spec.table) else { related[spec.id] = nil; return }
        let fk = s.resolve(spec.foreignKey) ?? spec.foreignKey
        let key = relatedKey(for: spec)
        var rows: [[String: SQLValue]] = []
        if !isNew && key != 0 {
            rows = try await db.fetchRows(spec.table, where: "\(SQL.ident(fk)) = \(key)", orderBy: spec.orderBy)
        }
        related[spec.id] = RelatedState(schema: s, rows: rows.map { RelatedRow(values: $0) }, original: rows, keyValue: key)
    }

    // MARK: - Related editing

    func addRelatedRow(_ spec: RelatedSpec, prefill: [String: SQLValue] = [:]) {
        guard var state = related[spec.id] else { return }
        checkpoint(nil)
        var row = state.schema.blankRow
        let fk = state.schema.resolve(spec.foreignKey) ?? spec.foreignKey
        row[fk] = .integer(relatedKey(for: spec))
        if let idx = spec.autoIndexColumn, let c = state.schema.resolve(idx) {
            let next = (state.rows.compactMap { $0.values[c]?.int }.max() ?? -1) + 1
            row[c] = .integer(next)
        }
        // Sensible loot defaults
        if let c = state.schema.resolve("Chance") { row[c] = .double(100) }
        if let c = state.schema.resolve("MinCount") { row[c] = .integer(1) }
        if let c = state.schema.resolve("MaxCount") { row[c] = .integer(1) }
        if let c = state.schema.resolve("LootMode") { row[c] = .integer(1) }
        if let c = state.schema.resolve("Probability"), spec.table == "creature_template_model" { row[c] = .double(1) }
        if let c = state.schema.resolve("DisplayScale") { row[c] = .double(1) }
        if spec.table == "creature_text" {
            if let c = state.schema.resolve("Probability") { row[c] = .double(100) }
            if let c = state.schema.resolve("Type") { row[c] = .integer(12) }
            // Next free ID within the last group
            if let g = state.schema.resolve("GroupID"), let idc = state.schema.resolve("ID") {
                let group = prefill["GroupID"]?.int ?? state.rows.last?.values[g]?.int ?? 0
                row[g] = .integer(group)
                row[idc] = .integer((state.rows.filter { $0.values[g]?.int == group }.compactMap { $0.values[idc]?.int }.max() ?? -1) + 1)
            }
        }
        for (k, v) in prefill { if let c = state.schema.resolve(k) { row[c] = v } }
        state.rows.append(RelatedRow(values: row))
        related[spec.id] = state
    }

    func removeRelatedRows(_ spec: RelatedSpec, ids: Set<UUID>) {
        checkpoint(nil)
        related[spec.id]?.rows.removeAll { ids.contains($0.id) }
    }

    func relatedBinding(_ spec: RelatedSpec, row: UUID, column: String) -> Binding<SQLValue> {
        Binding(get: {
            guard let s = self.related[spec.id], let c = s.schema.resolve(column),
                  let r = s.rows.first(where: { $0.id == row }) else { return .null }
            return r.values[c] ?? .null
        }, set: { newValue in
            guard let s = self.related[spec.id], let c = s.schema.resolve(column),
                  let i = s.rows.firstIndex(where: { $0.id == row }), s.rows[i].values[c] != newValue else { return }
            self.checkpoint("r:\(spec.id).\(row).\(c)")
            self.related[spec.id]!.rows[i].values[c] = newValue
        })
    }

    // MARK: - SQL generation

    func pendingStatements() -> [String] {
        guard let schema else { return [] }
        var out: [String] = []
        let pk = schema.resolve(def.primaryKey) ?? def.primaryKey
        let key: [String: SQLValue] = [pk: .integer(recordID)]

        if isNew {
            if let s = SQLBuilder.insert(def.table, schema: schema, rows: [values]) {
                out.append(SQLBuilder.delete(def.table, key: key))
                out.append(s)
            }
        } else if let s = SQLBuilder.update(def.table, schema: schema, changes: changedColumns, key: key) {
            out.append(s)
        }

        for ext in def.extensions {
            guard let e = extensions[ext.table] else { continue }
            let fk = e.schema.resolve(ext.foreignKey) ?? ext.foreignKey
            let ekey: [String: SQLValue] = [fk: .integer(recordID)]
            var row = e.values; row[fk] = .integer(recordID)
            if e.existed {
                let changes = normalized(row, e.schema).filter { normalized(e.original, e.schema)[$0.key] != $0.value }
                if let s = SQLBuilder.update(ext.table, schema: e.schema, changes: changes, key: ekey) { out.append(s) }
            } else if normalized(row, e.schema) != normalized(e.original, e.schema) {
                out.append(SQLBuilder.delete(ext.table, key: ekey))
                if let s = SQLBuilder.insert(ext.table, schema: e.schema, rows: [row]) { out.append(s) }
            }
        }

        for spec in def.related where isRelatedDirty(spec.id) {
            guard let r = related[spec.id] else { continue }
            let k = relatedKey(for: spec)
            guard k != 0 else { continue }
            let fk = r.schema.resolve(spec.foreignKey) ?? spec.foreignKey
            out.append(SQLBuilder.delete(spec.table, key: [fk: .integer(k)]))
            let rows = r.rows.map { row -> [String: SQLValue] in var v = row.values; v[fk] = .integer(k); return v }
            if let s = SQLBuilder.insert(spec.table, schema: r.schema, rows: rows) { out.append(s) }
        }
        if let smart { out += smart.statements(fillComments: displayName, app: app) }
        for e in subEditors { out += e.pendingStatements(owner: self) }
        return out
    }

    /// Full, idempotent SQL for this record (DELETE + INSERT), for sharing or modules.
    /// `forModule`: leave out shared stock data (loot tables keyed by another entry, stock menus/trainers),
    /// so the module never overwrites rows AzerothCore itself maintains.
    func exportStatements(forModule: Bool = false) -> [String] {
        guard let schema else { return [] }
        let pk = schema.resolve(def.primaryKey) ?? def.primaryKey
        var out = ["-- \(def.kind.singular): \(displayName) (\(recordID))",
                   SQLBuilder.delete(def.table, key: [pk: .integer(recordID)])]
        if let s = SQLBuilder.insert(def.table, schema: schema, rows: [values]) { out.append(s) }
        for ext in def.extensions {
            guard let e = extensions[ext.table] else { continue }
            let fk = e.schema.resolve(ext.foreignKey) ?? ext.foreignKey
            guard e.existed || isExtensionDirty(ext.table) else { continue }
            out.append(SQLBuilder.delete(ext.table, key: [fk: .integer(recordID)]))
            if let s = SQLBuilder.insert(ext.table, schema: e.schema, rows: [e.values]) { out.append(s) }
        }
        for spec in def.related where spec.ownedByParent {
            guard let r = related[spec.id], !r.rows.isEmpty else { continue }
            let k = relatedKey(for: spec)
            guard k != 0 else { continue }
            if forModule, case .column = spec.keySource, k != recordID, k < Prefs.customStart(def.kind) { continue }
            let fk = r.schema.resolve(spec.foreignKey) ?? spec.foreignKey
            out.append(SQLBuilder.delete(spec.table, key: [fk: .integer(k)]))
            if let s = SQLBuilder.insert(spec.table, schema: r.schema, rows: r.rows.map(\.values)) { out.append(s) }
        }
        if let smart { out += smart.exportStatements(name: displayName, app: app) }
        for e in subEditors { out += e.exportStatements(owner: self, customOnly: forModule) }
        return out
    }

    // MARK: - Save

    @discardableResult
    func save() async -> Bool {
        guard let db, schema != nil else { return false }
        let statements = pendingStatements()
        guard !statements.isEmpty else { return true }
        isSaving = true
        defer { isSaving = false }
        do {
            if isNew, try await db.exists(table: def.table, column: def.primaryKey, value: recordID) {
                app.show(.error, "\(def.kind.singular) \(recordID) already exists. Choose another ID.")
                return false
            }
            try await db.transaction(statements)
            let wasNew = isNew
            var reloads = def.reloadCommands.map { $0.replacingOccurrences(of: "{id}", with: String(recordID)) }
            for spec in def.related where isRelatedDirty(spec.id) { if let c = spec.reloadCommand { reloads.append(c) } }
            if smart?.isDirty == true { reloads.append("reload smart_scripts") }
            for e in subEditors { reloads += e.reloadCommands }

            saveCount += 1
            app.journal.add(ChangeEntry(title: "\(wasNew ? "Created" : "Updated") \(def.kind.singular.lowercased()) \(displayName) (\(recordID))",
                                        kind: def.kind, entityID: recordID, sql: statements.joined(separator: "\n"),
                                        database: db.worldName))
            // Commit local state
            original = values
            isNew = false
            for (k, var e) in extensions {
                if isExtensionDirty(k) { e.existed = true }
                e.original = e.values
                extensions[k] = e
            }
            for spec in def.related { try? await loadRelated(spec) }
            if let smart { try? await smart.load(db) }
            prepared = false
            for e in subEditors { await e.reload(owner: self) }
            await loadStock()
            app.names.set(def.kind, recordID, value(def.nameColumn).string)
            app.listRevision += 1

            if app.soap != nil && Prefs.autoReload && !reloads.isEmpty {
                await app.runReloads(reloads)
            } else {
                app.show(.success, wasNew ? "Created \(displayName)" : "Saved \(displayName)")
            }
            return true
        } catch {
            app.show(.error, error.localizedDescription)
            return false
        }
    }

    func revert() {
        checkpoint(nil)
        values = original
        for (k, var e) in extensions { e.values = e.original; extensions[k] = e }
        for (k, var r) in related { r.rows = r.original.map { RelatedRow(values: $0) }; related[k] = r }
        smart?.revert()
        for e in subEditors { e.revert() }
    }

    /// Change the ID of a not-yet-saved record.
    func setNewID(_ newID: Int64) {
        guard isNew, let pk = column(def.primaryKey) else { return }
        recordID = newID
        values[pk] = .integer(newID)
        smart?.resetForNewEntry(newID)
        trainer?.setCreatureID(newID)
    }

    // MARK: - Duplicate / Delete

    /// Builds an unsaved copy of this record under `newID`, including owned related rows.
    func duplicate(as newID: Int64) -> RecordEditorModel {
        let copy = RecordEditorModel(def: def, app: app, recordID: newID, isNew: true)
        copy.schema = schema
        var v = values
        if let pk = column(def.primaryKey) { v[pk] = .integer(newID) }
        // Remap keys that pointed at ourselves (e.g. lootid = entry)
        for spec in def.related {
            if case .column(let c) = spec.keySource, let col = column(c), v[col]?.int == recordID { v[col] = .integer(newID) }
        }
        if let n = column(def.nameColumn) { v[n] = .text(value(def.nameColumn).string + " (Copy)") }
        copy.values = v
        copy.original = v
        for (table, e) in extensions {
            let spec = def.extensions.first { $0.table == table }
            let fk = e.schema.resolve(spec?.foreignKey ?? "") ?? ""
            var ev = e.values; ev[fk] = .integer(newID)
            // Treat copied extension as dirty so it gets inserted
            var blank = e.schema.blankRow; blank[fk] = .integer(newID)
            copy.extensions[table] = ExtensionState(schema: e.schema, values: ev, original: blank, existed: false)
        }
        for spec in def.related {
            guard let r = related[spec.id] else { continue }
            let fk = r.schema.resolve(spec.foreignKey) ?? spec.foreignKey
            let key = copy.relatedKey(for: spec)
            let rows: [RelatedRow]
            if spec.ownedByParent && key != relatedKey(for: spec) {
                rows = r.rows.map { var v = $0.values; v[fk] = .integer(key); return RelatedRow(values: v) }
            } else {
                rows = []
            }
            copy.related[spec.id] = RelatedState(schema: r.schema, rows: rows, original: [], keyValue: key)
        }
        if let smart, let source = smartSourceType {
            let s = SmartScriptModel(sourceType: source, entry: newID)
            s.adopt(schema: smart.schema, rows: smart.remapped(to: newID))
            copy.smart = s
        }
        copy.trainer = trainer?.copy(for: newID)
        copy.prepared = true
        return copy
    }

    func deleteStatements(includeSpawns: Bool) -> [String] {
        guard let schema else { return [] }
        let pk = schema.resolve(def.primaryKey) ?? def.primaryKey
        var out = [SQLBuilder.delete(def.table, key: [pk: .integer(recordID)])]
        for ext in def.extensions {
            guard let e = extensions[ext.table] else { continue }
            out.append(SQLBuilder.delete(ext.table, key: [e.schema.resolve(ext.foreignKey) ?? ext.foreignKey: .integer(recordID)]))
        }
        for spec in def.related where spec.ownedByParent {
            guard let r = related[spec.id], case .primaryKey = spec.keySource else { continue }
            out.append(SQLBuilder.delete(spec.table, key: [r.schema.resolve(spec.foreignKey) ?? spec.foreignKey: .integer(recordID)]))
        }
        if includeSpawns, let t = def.spawnTable, let c = spawnEntryColumn ?? def.spawnEntryColumn {
            out.append(SQLBuilder.delete(t, key: [c: .integer(recordID)]))
        }
        if let smart { out.append(smart.deleteStatement()) }
        for e in subEditors { out += e.deleteStatements(owner: self) }
        return out
    }

    func delete(includeSpawns: Bool) async -> Bool {
        guard let db else { return false }
        let statements = deleteStatements(includeSpawns: includeSpawns)
        do {
            try await db.transaction(statements)
            app.journal.add(ChangeEntry(title: "Deleted \(def.kind.singular.lowercased()) \(displayName) (\(recordID))",
                                        kind: def.kind, entityID: recordID, sql: statements.joined(separator: "\n"), database: db.worldName))
            app.names.invalidate(def.kind, recordID)
            app.listRevision += 1
            app.show(.info, "Deleted \(displayName)")
            return true
        } catch {
            app.show(.error, error.localizedDescription)
            return false
        }
    }
}

extension RelatedSpec {
    /// Rows that "belong" to the parent (copied on duplicate, deleted with it).
    var ownedByParent: Bool {
        switch (table, foreignKey) {
        case ("creature_loot_template", "Item"), ("npc_vendor", "item"): return false
        default: return true
        }
    }
}


// MARK: - Stock diff

/// The stock (reference) version of a record and its tables.
struct StockSnapshot {
    var main: [String: SQLValue]?
    var extensions: [String: [String: SQLValue]] = [:]
    var related: [String: [[String: SQLValue]]] = [:]
    var revision: String
}

extension RecordEditorModel {
    func loadStock() async {
        let ref = app.stock
        guard ref.isReady, !isNew, let schema else { stock = nil; return }
        let pk = schema.resolve(def.primaryKey) ?? def.primaryKey
        guard let main = await ref.rows(def.table, where: "\(SQL.ident(pk)) = \(recordID)") else { stock = nil; return }
        var snap = StockSnapshot(main: main.first, revision: { if case .ready(let d) = ref.status { return d } else { return "" } }())
        guard snap.main != nil else { stock = snap; return }   // not a stock record
        for ext in def.extensions {
            guard let e = extensions[ext.table] else { continue }
            let fk = e.schema.resolve(ext.foreignKey) ?? ext.foreignKey
            if let r = await ref.rows(ext.table, where: "\(SQL.ident(fk)) = \(recordID)")?.first { snap.extensions[ext.table] = r }
        }
        for spec in def.related where spec.ownedByParent {
            guard let r = related[spec.id] else { continue }
            let fk = r.schema.resolve(spec.foreignKey) ?? spec.foreignKey
            // Key from the stock row (e.g. lootid) so a changed key still compares against stock data
            var key = recordID
            if case .column(let c) = spec.keySource, let col = schema.resolve(c) { key = snap.main?[col]?.int ?? 0 }
            guard key != 0 else { snap.related[spec.id] = []; continue }
            snap.related[spec.id] = await ref.rows(spec.table, where: "\(SQL.ident(fk)) = \(key)") ?? []
        }
        stock = snap
    }

    var isStockRecord: Bool { stock?.main != nil }

    private func same(_ a: SQLValue?, _ b: SQLValue?, _ c: ColumnInfo) -> Bool { c.coerce(a ?? .null) == c.coerce(b ?? .null) }

    /// Columns of the main record that differ from stock → stock value.
    var stockChanges: [(column: String, stock: SQLValue, current: SQLValue)] {
        guard let s = stock?.main, let schema else { return [] }
        return schema.columns.compactMap { c in
            guard s[c.name] != nil, !same(values[c.name], s[c.name], c) else { return nil }
            return (c.name, c.coerce(s[c.name]!), c.coerce(values[c.name] ?? .null))
        }
    }

    func stockValue(_ column: String) -> SQLValue? {
        guard let s = stock?.main, let schema, let c = schema.column(column), let sv = s[c.name], !same(values[c.name], sv, c) else { return nil }
        return c.coerce(sv)
    }

    func extensionStockChanges(_ table: String) -> [(column: String, stock: SQLValue, current: SQLValue)] {
        guard isStockRecord, let e = extensions[table] else { return [] }
        let s = stock?.extensions[table]
        return e.schema.columns.compactMap { c in
            let sv = s?[c.name] ?? c.initialValue
            if let spec = def.extensions.first(where: { $0.table == table }), c.name.caseInsensitiveCompare(spec.foreignKey) == .orderedSame { return nil }
            guard !same(e.values[c.name], sv, c) else { return nil }
            return (c.name, c.coerce(sv), c.coerce(e.values[c.name] ?? .null))
        }
    }

    func extensionStockValue(_ table: String, _ column: String) -> SQLValue? {
        extensionStockChanges(table).first { $0.column.caseInsensitiveCompare(column) == .orderedSame }?.stock
    }

    /// Rows added / removed compared to stock for a related table.
    func relatedStockDiff(_ spec: RelatedSpec) -> (added: Int, removed: Int)? {
        guard isStockRecord, let r = related[spec.id], let s = stock?.related[spec.id] else { return nil }
        func key(_ row: [String: SQLValue]) -> String {
            r.schema.columns.map { $0.coerce(row[$0.name] ?? $0.initialValue).description }.joined(separator: "|")
        }
        var stockKeys = s.map(key), current = r.rows.map { key($0.values) }
        var removed = 0
        for k in stockKeys {
            if let i = current.firstIndex(of: k) { current.remove(at: i) } else { removed += 1 }
        }
        return (current.count, removed)
    }

    var stockDifferenceCount: Int {
        guard isStockRecord else { return 0 }
        return stockChanges.count
            + def.extensions.reduce(0) { $0 + extensionStockChanges($1.table).count }
            + def.related.reduce(0) { acc, spec in
                guard let d = relatedStockDiff(spec) else { return acc }
                return acc + d.added + d.removed
            }
    }

    // MARK: Revert (in the editor — saving applies it)

    func revertToStock(column: String) {
        guard let c = schema?.column(column), let sv = stock?.main?[c.name] else { return }
        values[c.name] = c.coerce(sv)
    }

    func revertExtensionToStock(_ table: String, column: String) {
        guard let e = extensions[table], let c = e.schema.column(column) else { return }
        extensions[table]?.values[c.name] = c.coerce(stock?.extensions[table]?[c.name] ?? c.initialValue)
    }

    func revertRelatedToStock(_ spec: RelatedSpec) {
        guard let s = stock?.related[spec.id] else { return }
        related[spec.id]?.rows = s.map { RelatedRow(values: $0) }
    }

    func revertAllToStock() {
        checkpoint(nil)
        for ch in stockChanges { revertToStock(column: ch.column) }
        for ext in def.extensions { for ch in extensionStockChanges(ext.table) { revertExtensionToStock(ext.table, column: ch.column) } }
        for spec in def.related where stock?.related[spec.id] != nil { revertRelatedToStock(spec) }
    }

    /// SQL that restores the stock state of this record, independent of the editor.
    func stockRestoreStatements() -> [String] {
        guard let schema, let main = stock?.main else { return [] }
        let pk = schema.resolve(def.primaryKey) ?? def.primaryKey
        var out = ["-- Restore \(def.kind.singular.lowercased()) \(displayName) (\(recordID)) to stock",
                   SQLBuilder.delete(def.table, key: [pk: .integer(recordID)])]
        if let s = SQLBuilder.insert(def.table, schema: schema, rows: [main]) { out.append(s) }
        for ext in def.extensions {
            guard let e = extensions[ext.table] else { continue }
            let fk = e.schema.resolve(ext.foreignKey) ?? ext.foreignKey
            out.append(SQLBuilder.delete(ext.table, key: [fk: .integer(recordID)]))
            if let row = stock?.extensions[ext.table], let s = SQLBuilder.insert(ext.table, schema: e.schema, rows: [row]) { out.append(s) }
        }
        for spec in def.related where spec.ownedByParent {
            guard let r = related[spec.id], let rows = stock?.related[spec.id] else { continue }
            let fk = r.schema.resolve(spec.foreignKey) ?? spec.foreignKey
            var key = recordID
            if case .column(let c) = spec.keySource, let col = schema.resolve(c) { key = main[col]?.int ?? 0 }
            guard key != 0 else { continue }
            out.append(SQLBuilder.delete(spec.table, key: [fk: .integer(key)]))
            if let s = SQLBuilder.insert(spec.table, schema: r.schema, rows: rows) { out.append(s) }
        }
        return out
    }
}

extension RecordEditorModel {
    /// First creature display (creature_template_model, or the legacy modelid1…4 columns).
    var firstCreatureDisplay: Int64 {
        if let d = related["models"]?.rows.compactMap({ $0.values["CreatureDisplayID"]?.int }).first(where: { $0 > 0 }) { return d }
        return (1...4).compactMap { value("modelid\($0)").int }.first { $0 > 0 } ?? 0
    }
}


// MARK: - Undo / redo

/// Everything the user can change in the editor (sub-editors like SmartAI keep their own state).
struct EditorSnapshot {
    var values: [String: SQLValue]
    var extensions: [String: [String: SQLValue]]
    var related: [String: [RelatedRow]]
}

extension RecordEditorModel {
    func snapshot() -> EditorSnapshot {
        EditorSnapshot(values: values, extensions: extensions.mapValues(\.values), related: related.mapValues(\.rows))
    }

    func restore(_ s: EditorSnapshot) {
        values = s.values
        for (t, v) in s.extensions { extensions[t]?.values = v }
        for (id, rows) in s.related { related[id]?.rows = rows }
    }

    /// Records the state before a change. Changes to the same field in quick succession (typing) form one step.
    func checkpoint(_ key: String?) {
        let now = Date()
        if let key, key == undoKey, now.timeIntervalSince(undoTime) < 1.5 { undoTime = now; return }
        undoStack.append(snapshot())
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
        undoKey = key
        undoTime = now
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(snapshot())
        restore(s)
        undoKey = nil
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(snapshot())
        restore(s)
        undoKey = nil
    }
}
