import SwiftUI

/// The two path tables used by AzerothCore.
enum PathTable: String, CaseIterable, Identifiable, Sendable {
    /// `waypoint_data` — creature movement (MovementType 2 via creature_addon.path_id) and SmartAI action 232 (source 0).
    case waypointData
    /// `waypoints` — SmartAI escort paths (action 53, and 232 with source 1).
    case smart

    var id: String { rawValue }
    var table: String { self == .waypointData ? "waypoint_data" : "waypoints" }
    var idColumn: String { self == .waypointData ? "id" : "entry" }
    var pointColumn: String { self == .waypointData ? "point" : "pointid" }
    var title: String { self == .waypointData ? "Movement Path" : "SmartAI Escort Path" }
    var reloadCommand: String? { self == .waypointData ? "reload waypoint_data" : nil }
    var help: String {
        switch self {
        case .waypointData: return "waypoint_data — used by spawns with Movement = Waypoint (creature_addon.path_id) and SmartAI “Start Waypoint Path” (232, source 0)."
        case .smart: return "waypoints — used by SmartAI “Start Waypoint Path” (53) escorts. Point IDs must start at 1 and be consecutive."
        }
    }
    static let moveType = EnumDef([(0, "Walk"), (1, "Run"), (2, "Land"), (3, "Take off")])
}

@MainActor
@Observable
final class WaypointPathModel: Identifiable {
    let id = UUID()
    let table: PathTable
    private(set) var pathID: Int64
    var schema: TableSchema?
    var points: [RelatedRow] = []
    private var original: [[String: SQLValue]] = []
    var isLoaded = false
    /// Whether the path existed when opened (otherwise it's new).
    private(set) var existed = false

    init(table: PathTable, pathID: Int64) {
        self.table = table
        self.pathID = pathID
    }

    func load(_ db: WorldDatabase) async throws {
        schema = try await db.schema(table.table)
        let rows = try await db.fetchRows(table.table, where: "\(SQL.ident(table.idColumn)) = \(pathID)", orderBy: SQL.ident(table.pointColumn))
        points = rows.map { RelatedRow(values: $0) }
        original = rows
        existed = !rows.isEmpty
        isLoaded = true
    }

    // MARK: Accessors

    func d(_ r: RelatedRow, _ c: String) -> Double { r.values[c]?.double ?? 0 }
    func position(_ r: RelatedRow) -> (x: Double, y: Double, z: Double) { (d(r, "position_x"), d(r, "position_y"), d(r, "position_z")) }

    func binding(_ id: UUID, _ c: String) -> Binding<SQLValue> {
        Binding(get: { self.points.first { $0.id == id }?.values[c] ?? .null },
                set: { v in if let i = self.points.firstIndex(where: { $0.id == id }) { self.points[i].values[c] = v } })
    }

    func move(_ id: UUID, toX x: Double, y: Double) {
        guard let i = points.firstIndex(where: { $0.id == id }) else { return }
        points[i].values["position_x"] = .double((x * 100).rounded() / 100)
        points[i].values["position_y"] = .double((y * 100).rounded() / 100)
    }

    var totalLength: Double {
        guard points.count > 1 else { return 0 }
        return zip(points, points.dropFirst()).reduce(0) { acc, p in
            let a = position(p.0), b = position(p.1)
            return acc + ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y) + (b.z - a.z) * (b.z - a.z)).squareRoot()
        }
    }

    var totalDelay: Int64 { points.reduce(0) { $0 + ($1.values["delay"]?.int ?? 0) } }

    // MARK: Editing

    @discardableResult
    func add(x: Double, y: Double, z: Double, o: Double? = nil, after: UUID? = nil, comment: String? = nil) -> UUID? {
        guard let schema else { return nil }
        var v = schema.blankRow
        v[table.idColumn] = .integer(pathID)
        v["position_x"] = .double(x); v["position_y"] = .double(y); v["position_z"] = .double(z)
        if let o { v["orientation"] = .double(o) } else if schema.column("orientation")?.isNullable == true { v["orientation"] = .null }
        if table == .waypointData {
            if let c = schema.resolve("move_type") { v[c] = .integer(0) }
            if let c = schema.resolve("action_chance") { v[c] = .integer(100) }
        }
        if let comment, let c = schema.resolve("point_comment") { v[c] = .text(comment) }
        let row = RelatedRow(values: v)
        if let after, let i = points.firstIndex(where: { $0.id == after }) { points.insert(row, at: i + 1) } else { points.append(row) }
        renumber()
        return row.id
    }

    /// Adds a point a few yards past the last one (or next to `after`), for quick sketching.
    @discardableResult
    func addNear(_ after: UUID?) -> UUID? {
        let ref = after.flatMap { a in points.first { $0.id == a } } ?? points.last
        guard let ref else { return nil }
        let p = position(ref)
        var dx = 5.0, dy = 0.0
        if let i = points.firstIndex(where: { $0.id == ref.id }), i > 0 {
            let q = position(points[i - 1])
            let len = max(0.01, ((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y)).squareRoot())
            dx = (p.x - q.x) / len * 5; dy = (p.y - q.y) / len * 5
        }
        return add(x: p.x + dx, y: p.y + dy, z: p.z, after: ref.id)
    }

    func remove(_ id: UUID) { points.removeAll { $0.id == id }; renumber() }

    func moveUp(_ id: UUID) { shift(id, -1) }
    func moveDown(_ id: UUID) { shift(id, 1) }
    private func shift(_ id: UUID, _ by: Int) {
        guard let i = points.firstIndex(where: { $0.id == id }), i + by >= 0, i + by < points.count else { return }
        points.swapAt(i, i + by)
        renumber()
    }

    func reverse() { points.reverse(); renumber() }

    /// Point numbers always run 1…n (required by `waypoints`, conventional for `waypoint_data`).
    private func renumber() {
        for i in points.indices { points[i].values[table.pointColumn] = .integer(Int64(i + 1)) }
    }

    func changeID(_ newID: Int64) {
        pathID = newID
        for i in points.indices { points[i].values[table.idColumn] = .integer(newID) }
    }

    // MARK: Dirty / SQL

    private func norm(_ rows: [[String: SQLValue]]) -> [[String: SQLValue]] {
        guard let schema else { return rows }
        return rows.map { r in
            var o: [String: SQLValue] = [:]
            for c in schema.columns { o[c.name] = c.coerce(r[c.name] ?? c.initialValue) }
            return o
        }
    }

    var isDirty: Bool { isLoaded && norm(points.map(\.values)) != norm(original) }

    func statements() -> [String] {
        guard let schema else { return [] }
        var out = ["DELETE FROM \(SQL.ident(table.table)) WHERE \(SQL.ident(table.idColumn)) = \(pathID);"]
        let rows = points.map { r -> [String: SQLValue] in var v = r.values; v[table.idColumn] = .integer(pathID); return v }
        if let s = SQLBuilder.insert(table.table, schema: schema, rows: rows) { out.append(s) }
        return out
    }

    func revert() { points = original.map { RelatedRow(values: $0) } }

    /// Saves the path (and, for a spawn, assigns it via creature_addon.path_id + MovementType 2) in one transaction.
    @discardableResult
    func save(app: AppModel, spawnGUID: Int64?) async -> Bool {
        guard let db = app.db else { return false }
        do {
            if !existed, try await db.exists(table: table.table, column: table.idColumn, value: pathID) {
                app.show(.error, "Path \(pathID) already exists in \(table.table). Choose another ID.")
                return false
            }
            var st = statements()
            if let guid = spawnGUID, let addon = try await db.schema("creature_addon") {
                if try await db.exists(table: "creature_addon", column: "guid", value: guid) {
                    st.append("UPDATE `creature_addon` SET `path_id` = \(pathID) WHERE `guid` = \(guid);")
                } else {
                    var row = addon.blankRow
                    row["guid"] = .integer(guid); row["path_id"] = .integer(pathID)
                    if let s = SQLBuilder.insert("creature_addon", schema: addon, rows: [row]) { st.append(s) }
                }
                st.append("UPDATE `creature` SET `MovementType` = 2 WHERE `guid` = \(guid);")
            }
            try await db.transaction(st)
            markSaved()
            app.journal.add(ChangeEntry(title: "\(table.title) \(pathID) (\(points.count) points)" + (spawnGUID.map { " → spawn \($0)" } ?? ""),
                                        sql: st.joined(separator: "\n"), database: db.worldName))
            if let r = table.reloadCommand, app.soap != nil, Prefs.autoReload {
                await app.runReloads([r])
            } else {
                app.show(.success, table == .smart ? "Path saved — restart the worldserver to load SmartAI paths" : "Path saved")
            }
            return true
        } catch {
            app.show(.error, error.localizedDescription)
            return false
        }
    }

    func markSaved() { original = points.map(\.values); existed = !points.isEmpty }

    // MARK: Validation

    var issues: [String] {
        var out: [String] = []
        if points.count == 1 { out.append("A path needs at least two points to move.") }
        if points.contains(where: { position($0).x == 0 && position($0).y == 0 }) { out.append("A point sits at 0, 0 — set real coordinates.") }
        for (a, b) in zip(points, points.dropFirst()) {
            let p = position(a), q = position(b)
            let dist = ((q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)).squareRoot()
            if dist > 200 { out.append("Points \(a.values[table.pointColumn]?.int ?? 0)→\(b.values[table.pointColumn]?.int ?? 0) are \(Int(dist)) yards apart — creatures may path through walls or fail.") }
            if abs(q.z - p.z) > 30 && dist < 40 { out.append("Steep height change between points \(a.values[table.pointColumn]?.int ?? 0) and \(b.values[table.pointColumn]?.int ?? 0) — check Z with .gps.") }
        }
        return out
    }
}

/// Context shown around a path: the spawn that walks it, other spawns of the same creature, etc.
struct PathContext {
    struct Marker: Identifiable { let id = UUID(); let x: Double; let y: Double; let label: String; let isPrimary: Bool }
    var map: Int64 = 0
    var markers: [Marker] = []
    /// What gets updated when the path is saved (e.g. creature_addon.path_id for a spawn).
    var spawnGUID: Int64?
    var title: String = ""
}
