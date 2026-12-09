import SwiftUI

/// Identifies one script: the creature/object script itself, or one of its timed action lists.
struct ScriptKey: Hashable, Comparable {
    let entry: Int64
    let source: Int64
    static func < (a: ScriptKey, b: ScriptKey) -> Bool { (a.source, a.entry) < (b.source, b.entry) }
    var isActionList: Bool { source == 9 }
}

struct SmartIssue: Identifiable, Hashable {
    enum Severity { case warning, error }
    let id = UUID()
    let severity: Severity
    let message: String
    var row: UUID?
    var fix: Fix?
    enum Fix: Hashable { case enableAI, createText(Int64), linkToEvent61(UUID) }
}

@MainActor
@Observable
final class SmartScriptModel {
    let sourceType: Int64          // 0 = creature, 1 = game object
    private(set) var entry: Int64
    var schema: TableSchema?
    var rows: [RelatedRow] = []
    private(set) var original: [[String: SQLValue]] = []
    var isLoaded = false

    init(sourceType: Int64, entry: Int64) {
        self.sourceType = sourceType
        self.entry = entry
    }

    var mainKey: ScriptKey { ScriptKey(entry: entry, source: sourceType) }
    var listRange: ClosedRange<Int64> { (entry * 100)...(entry * 100 + 99) }

    private var whereClause: String {
        "(`entryorguid` = \(entry) AND `source_type` = \(sourceType)) OR (`source_type` = 9 AND `entryorguid` BETWEEN \(listRange.lowerBound) AND \(listRange.upperBound))"
    }

    // MARK: Load

    func load(_ db: WorldDatabase) async throws {
        guard let s = try await db.schema("smart_scripts") else { return }
        schema = s
        let r = try await db.fetchRows("smart_scripts", where: whereClause, orderBy: "`source_type`, `entryorguid`, `id`")
        rows = r.map { RelatedRow(values: $0) }
        original = r
        isLoaded = true
    }

    func resetForNewEntry(_ e: Int64) {
        if !rows.isEmpty { rows = remapped(to: e).map { RelatedRow(values: $0) } }
        entry = e
    }

    /// Takes over rows from another script (used when duplicating). Everything counts as new.
    func adopt(schema: TableSchema?, rows newRows: [[String: SQLValue]]) {
        self.schema = schema
        rows = newRows.map { RelatedRow(values: $0) }
        original = []
        isLoaded = true
    }

    // MARK: Accessors

    func int(_ row: RelatedRow, _ c: String) -> Int64 { row.values[c]?.int ?? 0 }
    func key(_ row: RelatedRow) -> ScriptKey { ScriptKey(entry: int(row, "entryorguid"), source: int(row, "source_type")) }

    var scripts: [ScriptKey] {
        var keys = Set(rows.map(key))
        keys.insert(mainKey)
        return keys.sorted()
    }

    func rows(for k: ScriptKey) -> [RelatedRow] {
        rows.filter { key($0) == k }.sorted { int($0, "id") < int($1, "id") }
    }

    func binding(_ id: UUID, _ column: String) -> Binding<SQLValue> {
        Binding(get: {
            self.rows.first { $0.id == id }?.values[column] ?? .null
        }, set: { v in
            guard let i = self.rows.firstIndex(where: { $0.id == id }) else { return }
            self.rows[i].values[column] = v
        })
    }

    /// Changing the event/action/target type clears the old parameters.
    func setType(_ id: UUID, _ category: SmartDef.Category, _ type: Int64) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        let typeCol: String
        switch category {
        case .event: typeCol = "event_type"
        case .action: typeCol = "action_type"
        case .target: typeCol = "target_type"
        }
        guard rows[i].values[typeCol]?.int != type else { return }
        rows[i].values[typeCol] = .integer(type)
        for p in 0..<SmartMeta.paramCount(category) { rows[i].values[SmartMeta.column(category, p)] = .integer(0) }
        if category == .target { for c in ["target_x", "target_y", "target_z", "target_o"] { rows[i].values[c] = .double(0) } }
    }

    // MARK: Editing

    func nextID(for k: ScriptKey) -> Int64 { (rows(for: k).map { int($0, "id") }.max() ?? -1) + 1 }

    @discardableResult
    func addRow(to k: ScriptKey, values: [String: SQLValue] = [:], after: UUID? = nil) -> UUID? {
        guard let schema else { return nil }
        var v = schema.blankRow
        v["entryorguid"] = .integer(k.entry)
        v["source_type"] = .integer(k.source)
        v["id"] = .integer(nextID(for: k))
        v["event_chance"] = .integer(100)
        v["target_type"] = .integer(1)
        if k.isActionList { v["event_type"] = .integer(0) }
        for (c, val) in values { if let col = schema.resolve(c) { v[col] = val } }
        let row = RelatedRow(values: v)
        if let after, let i = rows.firstIndex(where: { $0.id == after }) { rows.insert(row, at: i + 1) } else { rows.append(row) }
        return row.id
    }

    /// Adds a row that runs together with `parent` (event 61 + link).
    @discardableResult
    func addLinked(to parent: UUID) -> UUID? {
        guard let p = rows.first(where: { $0.id == parent }) else { return nil }
        let k = key(p)
        let newID = nextID(for: k)
        // If the parent already links somewhere, insert into the chain.
        let oldLink = int(p, "link")
        guard let id = addRow(to: k, values: ["event_type": .integer(61), "link": .integer(oldLink)], after: parent) else { return nil }
        if let i = rows.firstIndex(where: { $0.id == parent }) { rows[i].values["link"] = .integer(newID) }
        return id
    }

    func duplicate(_ id: UUID) -> UUID? {
        guard let r = rows.first(where: { $0.id == id }) else { return nil }
        var v = r.values
        v["link"] = .integer(0)
        let k = key(r)
        v["id"] = .integer(nextID(for: k))
        let copy = RelatedRow(values: v)
        if let i = rows.firstIndex(where: { $0.id == id }) { rows.insert(copy, at: i + 1) }
        return copy.id
    }

    func remove(_ id: UUID) {
        guard let r = rows.first(where: { $0.id == id }) else { return }
        let k = key(r), rid = int(r, "id"), next = int(r, "link")
        // Keep the chain intact: whoever linked to this row now links to its successor.
        for i in rows.indices where key(rows[i]) == k && int(rows[i], "link") == rid {
            rows[i].values["link"] = .integer(next)
        }
        rows.removeAll { $0.id == id }
    }

    /// Renumbers ids 0…n in display order and fixes links accordingly.
    func renumber(_ k: ScriptKey) {
        let ordered = rows(for: k)
        var map: [Int64: Int64] = [:]
        for (n, r) in ordered.enumerated() { map[int(r, "id")] = Int64(n) }
        for i in rows.indices where key(rows[i]) == k {
            rows[i].values["id"] = .integer(map[int(rows[i], "id")] ?? 0)
            let l = int(rows[i], "link")
            if l != 0 { rows[i].values["link"] = .integer(map[l] ?? 0) }
        }
    }

    func addActionList() -> ScriptKey {
        let used = Set(scripts.filter(\.isActionList).map(\.entry))
        let e = listRange.first { !used.contains($0) } ?? listRange.lowerBound
        let k = ScriptKey(entry: e, source: 9)
        addRow(to: k, values: ["event_type": .integer(0)])
        return k
    }

    func removeScript(_ k: ScriptKey) { rows.removeAll { key($0) == k } }

    // MARK: Dirty & SQL

    private func normalized(_ rows: [[String: SQLValue]]) -> [[String: SQLValue]] {
        guard let schema else { return rows }
        return rows.map { r in
            var o: [String: SQLValue] = [:]
            for c in schema.columns { o[c.name] = c.coerce(r[c.name] ?? c.initialValue) }
            return o
        }.sorted { a, b in
            let ka = (a["source_type"]?.int ?? 0, a["entryorguid"]?.int ?? 0, a["id"]?.int ?? 0)
            let kb = (b["source_type"]?.int ?? 0, b["entryorguid"]?.int ?? 0, b["id"]?.int ?? 0)
            return ka < kb
        }
    }

    var isDirty: Bool { isLoaded && normalized(rows.map(\.values)) != normalized(original) }

    func statements(fillComments name: String, app: AppModel) -> [String] {
        guard let schema, isDirty else { return [] }
        var out = ["DELETE FROM `smart_scripts` WHERE \(whereClause);"]
        let filled = rows.map { r -> [String: SQLValue] in
            var v = r.values
            if (v["comment"]?.string ?? "").isEmpty { v["comment"] = .text(autoComment(r, name: name, app: app)) }
            return v
        }
        if let ins = SQLBuilder.insert("smart_scripts", schema: schema, rows: normalized(filled)) { out.append(ins) }
        return out
    }

    func exportStatements(name: String, app: AppModel) -> [String] {
        guard let schema, !rows.isEmpty else { return [] }
        var out = ["DELETE FROM `smart_scripts` WHERE \(whereClause);"]
        if let ins = SQLBuilder.insert("smart_scripts", schema: schema, rows: normalized(rows.map(\.values))) { out.append(ins) }
        return out
    }

    func deleteStatement() -> String { "DELETE FROM `smart_scripts` WHERE \(whereClause);" }

    func commitSaved() { original = rows.map(\.values) }

    func revert() { rows = original.map { RelatedRow(values: $0) } }

    /// Copy of all rows re-keyed to a new entry (for duplicating a creature).
    func remapped(to newEntry: Int64) -> [[String: SQLValue]] {
        rows.map { r in
            var v = r.values
            let e = int(r, "entryorguid")
            if int(r, "source_type") == 9 && listRange.contains(e) {
                v["entryorguid"] = .integer(newEntry * 100 + (e - entry * 100))
            } else {
                v["entryorguid"] = .integer(newEntry)
            }
            // Timed action list references
            for a in [80, 87, 88] where int(r, "action_type") == Int64(a) {
                for p in 1...6 {
                    let c = "action_param\(p)"
                    if let x = v[c]?.int, listRange.contains(x) { v[c] = .integer(newEntry * 100 + (x - entry * 100)) }
                }
            }
            v["comment"] = .text("")
            return v
        }
    }

    // MARK: Validation

    func issues(aiName: String, texts: [Int64: [String]]?, isCreature: Bool) -> [SmartIssue] {
        var out: [SmartIssue] = []
        let wantAI = isCreature ? "SmartAI" : "SmartGameObjectAI"
        if !rows(for: mainKey).isEmpty && aiName != wantAI {
            out.append(SmartIssue(severity: .error, message: "AIName is \"\(aiName.isEmpty ? "empty" : aiName)\" — the script will not run unless it is \(wantAI).", fix: .enableAI))
        }
        for k in scripts {
            let rs = rows(for: k)
            let ids = rs.map { int($0, "id") }
            var seen = Set<Int64>()
            for (r, id) in zip(rs, ids) {
                if !seen.insert(id).inserted { out.append(SmartIssue(severity: .error, message: "Duplicate id \(id) in this script.", row: r.id)) }
            }
            let idSet = Set(ids)
            let linkedTargets = Set(rs.map { int($0, "link") }.filter { $0 != 0 })
            for r in rs {
                let id = int(r, "id"), link = int(r, "link")
                if link != 0 {
                    if !idSet.contains(link) {
                        out.append(SmartIssue(severity: .error, message: "Rule \(id) links to id \(link), which does not exist.", row: r.id))
                    } else if let t = rs.first(where: { int($0, "id") == link }), int(t, "event_type") != 61 {
                        out.append(SmartIssue(severity: .warning, message: "Rule \(id) links to rule \(link), whose event is not \"Linked\" (61).", row: r.id, fix: .linkToEvent61(t.id)))
                    }
                }
                if int(r, "event_type") == 61 && !linkedTargets.contains(id) && !k.isActionList {
                    out.append(SmartIssue(severity: .warning, message: "Rule \(id) is a linked event but nothing links to it, so it never runs.", row: r.id))
                }
                let action = int(r, "action_type")
                if [11, 75, 85, 134].contains(action) && int(r, "action_param1") == 0 {
                    out.append(SmartIssue(severity: .warning, message: "Rule \(id) casts spell 0.", row: r.id))
                }
                if action == 1 && isCreature && !k.isActionList, let texts, texts[int(r, "action_param1")] == nil, int(r, "target_type") != 0 {
                    let g = int(r, "action_param1")
                    out.append(SmartIssue(severity: .warning, message: "Rule \(id) says text group \(g), but this creature has no creature_text for it.", row: r.id, fix: .createText(g)))
                }
                if action == 80 {
                    let list = int(r, "action_param1")
                    if listRange.contains(list) && !scripts.contains(ScriptKey(entry: list, source: 9)) {
                        out.append(SmartIssue(severity: .warning, message: "Rule \(id) runs action list \(list), which has no rows.", row: r.id))
                    }
                }
                let chance = int(r, "event_chance")
                if chance == 0 { out.append(SmartIssue(severity: .warning, message: "Rule \(id) has 0% chance and never fires.", row: r.id)) }
            }
        }
        return out
    }

    // MARK: Descriptions

    func autoComment(_ r: RelatedRow, name: String, app: AppModel) -> String {
        let k = key(r)
        let ev = k.isActionList ? "Actionlist" : SmartDescribe.clean(SmartMeta.def(.event, int(r, "event_type"))?.name ?? "Event")
        let ac = SmartDescribe.clean(SmartMeta.def(.action, int(r, "action_type"))?.name ?? "Action")
        var s = "\(name) - \(ev) - \(ac)"
        if [11, 75, 85, 134].contains(int(r, "action_type")), let sp = app.dbc.spells[int(r, "action_param1")] {
            s = "\(name) - \(ev) - Cast '\(sp)'"
        }
        if int(r, "action_type") == 1 { s = "\(name) - \(ev) - Say Line \(int(r, "action_param1"))" }
        return s
    }
}

/// Human-readable sentences for rules.
enum SmartDescribe {
    /// "Quest (0 = any)" → "Quest"
    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
    }
    @MainActor
    static func value(_ spec: FieldSpec, _ v: SQLValue, app: AppModel) -> String {
        let n = v.int ?? 0
        switch spec.kind {
        case .milliseconds: return seconds(n)
        case .seconds: return "\(n)s"
        case .bool: return n != 0 ? "yes" : "no"
        case .dbc(let l): return n == 0 ? "0" : (app.dbcName(l, n).map { "\($0)" } ?? "#\(n)")
        case .reference(let k): return n == 0 ? "any" : (app.names.name(k, n).map { $0.isEmpty ? "#\(n)" : $0 } ?? "#\(n)")
        case .enumeration(let e): return e.name(for: n) ?? "\(n)"
        case .flags(let f): return f.summary(for: n)
        default: return v.string
        }
    }

    static func seconds(_ ms: Int64) -> String {
        if ms == 0 { return "0s" }
        if ms % 1000 == 0 { return "\(ms / 1000)s" }
        return String(format: "%.1fs", Double(ms) / 1000)
    }

    static func range(_ a: Int64, _ b: Int64) -> String {
        a == b || b == 0 ? seconds(a) : "\(seconds(a))–\(seconds(b))"
    }

    @MainActor
    static func event(_ m: SmartScriptModel, _ r: RelatedRow, app: AppModel) -> String {
        let t = m.int(r, "event_type")
        if m.key(r).isActionList {
            let a = m.int(r, "event_param1"), b = m.int(r, "event_param2")
            return a == 0 && b == 0 ? "Immediately" : "After \(range(a, b))"
        }
        guard let d = SmartMeta.def(.event, t) else { return "Unknown event \(t)" }
        let p = (1...6).map { m.int(r, "event_param\($0)") }
        switch t {
        case 0, 1, 60:
            var s = d.name.replacingOccurrences(of: " (timer)", with: "")
            if p[2] > 0 { s += ", every \(range(p[2], p[3]))" }
            s += p[2] > 0 ? " (first after \(range(p[0], p[1])))" : ", once after \(range(p[0], p[1]))"
            return s
        case 2, 12:
            return "\(t == 2 ? "Health" : "Target health") between \(p[0])% and \(p[1])%" + (p[2] > 0 ? ", repeat every \(range(p[2], p[3]))" : "")
        default:
            let parts = d.params.enumerated().compactMap { i, spec -> String? in
                guard let spec, p[i] != 0 else { return nil }
                return "\(clean(spec.label).lowercased()) \(value(spec, .integer(p[i]), app: app))"
            }
            return parts.isEmpty ? d.name : "\(d.name) (\(parts.joined(separator: ", ")))"
        }
    }

    @MainActor
    static func action(_ m: SmartScriptModel, _ r: RelatedRow, texts: [Int64: [String]]?, app: AppModel) -> String {
        let t = m.int(r, "action_type")
        guard let d = SmartMeta.def(.action, t) else { return "Unknown action \(t)" }
        let p = (1...6).map { m.int(r, "action_param\($0)") }
        switch t {
        case 1, 84:
            if let line = texts?[p[0]]?.first { return "Say “\(line)”" + ((texts?[p[0]]?.count ?? 0) > 1 ? " (+\(texts![p[0]]!.count - 1) variants)" : "") }
            return "Say text group \(p[0])"
        case 11, 85, 134, 75:
            let sp = p[0] == 0 ? "spell 0" : (app.dbc.spells[p[0]] ?? "spell \(p[0])")
            return (t == 75 ? "Apply aura " : "Cast ") + sp
        case 12:
            return "Summon \(value(d.params[0]!, .integer(p[0]), app: app))" + (p[2] > 0 ? " for \(seconds(p[2]))" : "")
        default:
            let parts = d.params.enumerated().compactMap { i, spec -> String? in
                guard let spec, p[i] != 0 else { return nil }
                return "\(clean(spec.label).lowercased()) \(value(spec, .integer(p[i]), app: app))"
            }
            return parts.isEmpty ? d.name : "\(d.name): \(parts.joined(separator: ", "))"
        }
    }

    @MainActor
    static func target(_ m: SmartScriptModel, _ r: RelatedRow, app: AppModel) -> String {
        let t = m.int(r, "target_type")
        guard let d = SmartMeta.def(.target, t) else { return "target \(t)" }
        if t == 8 {
            let x = r.values["target_x"]?.double ?? 0, y = r.values["target_y"]?.double ?? 0, z = r.values["target_z"]?.double ?? 0
            let o = r.values["target_o"]?.double ?? 0
            if x == 0 && y == 0 && z == 0 { return String(format: "orientation %.2f", o) }
            return String(format: "position %.1f, %.1f, %.1f", x, y, z)
        }
        let p = (1...4).map { m.int(r, "target_param\($0)") }
        let parts = d.params.enumerated().compactMap { i, spec -> String? in
            guard let spec, i < 4, p[i] != 0 else { return nil }
            return "\(clean(spec.label).lowercased()) \(value(spec, .integer(p[i]), app: app))"
        }
        return parts.isEmpty ? d.name.lowercased() : "\(d.name.lowercased()) (\(parts.joined(separator: ", ")))"
    }
}
