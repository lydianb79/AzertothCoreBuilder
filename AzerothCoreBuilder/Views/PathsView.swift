import SwiftUI

struct PathsView: View {
    @Environment(AppModel.self) private var app
    @State private var table: PathTable = .waypointData
    @State private var query = ""
    @State private var rows: [Row] = []
    @State private var usage: [Int64: String] = [:]
    /// Map of the spawn/creature using each path (paths themselves don't store a map).
    @State private var mapOf: [Int64: Int64] = [:]
    @State private var selection: Int64?
    @State private var request: Request?
    @State private var loading = false

    struct Row: Identifiable { let id: Int64; let points: Int64; let x: Double; let y: Double; let z: Double }
    struct Request: Identifiable { let id = UUID(); let table: PathTable; let pathID: Int64; var map: Int64 = 0; var title = "" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $table) {
                    Text("Movement (waypoint_data)").tag(PathTable.waypointData)
                    Text("SmartAI Escort (waypoints)").tag(PathTable.smart)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Path ID", text: $query).textFieldStyle(.plain)
                }
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.7)))
                if loading { ProgressView().controlSize(.small) }
            }
            .padding(10)
            Text(table.help).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 8)
            Divider()
            Table(rows, selection: $selection) {
                TableColumn("Path") { (r: Row) in Text(verbatim: "\(r.id)").monospacedDigit() }.width(min: 70, ideal: 90)
                TableColumn("Points") { (r: Row) in Text(verbatim: "\(r.points)").monospacedDigit() }.width(50)
                TableColumn("Starts At") { (r: Row) in
                    Text(String(format: "%.1f, %.1f, %.1f", r.x, r.y, r.z)).monospacedDigit().foregroundStyle(.secondary)
                }.width(min: 140, ideal: 180)
                TableColumn("Used By") { (r: Row) in Text(usage[r.id] ?? "—").lineLimit(1).foregroundStyle(usage[r.id] == nil ? .tertiary : .primary) }
            }
            .contextMenu(forSelectionType: Int64.self) { ids in
                if let id = ids.first { Button("Edit Path…") { open(id) } }
            } primaryAction: { ids in
                if let id = ids.first { open(id) }
            }
        }
        .navigationTitle("Paths")
        .navigationSubtitle("\(rows.count) shown — double-click to edit")
        .toolbar {
            ToolbarItem {
                Button { Task { await newPath() } } label: { Label("New Path", systemImage: "plus") }
            }
        }
        .sheet(item: $request) { req in
            WaypointEditorSheet(table: req.table, initialID: req.pathID, context: PathContext(map: req.map, title: req.title)) { _ in Task { await load() } }
        }
        .task(id: table) { await load() }
        .onChange(of: query) { Task { await load() } }
    }

    private func load() async {
        guard let db = app.db else { return }
        loading = true; defer { loading = false }
        let t = table, idc = SQL.ident(t.idColumn), pc = SQL.ident(t.pointColumn)
        var sql = """
            SELECT p.\(idc), COUNT(*), f.position_x, f.position_y, f.position_z
            FROM \(SQL.ident(t.table)) p
            JOIN \(SQL.ident(t.table)) f ON f.\(idc) = p.\(idc) AND f.\(pc) = (SELECT MIN(\(pc)) FROM \(SQL.ident(t.table)) m WHERE m.\(idc) = p.\(idc))
            """
        let q = query.trimmingCharacters(in: .whitespaces)
        if let n = Int64(q) { sql += " WHERE p.\(idc) = \(n) OR p.\(idc) LIKE \(SQL.quote("\(n)%"))" }
        sql += " GROUP BY p.\(idc), f.position_x, f.position_y, f.position_z ORDER BY p.\(idc) DESC LIMIT 300"
        guard let r = try? await db.query(sql) else { rows = []; return }
        rows = r.rows.map { Row(id: $0[0].int ?? 0, points: $0[1].int ?? 0, x: $0[2].double ?? 0, y: $0[3].double ?? 0, z: $0[4].double ?? 0) }
        await loadUsage(db)
    }

    private func open(_ id: Int64) {
        request = Request(table: table, pathID: id, map: mapOf[id] ?? 0, title: usage[id].map { "Path \(id) — \($0)" } ?? "")
    }

    private func loadUsage(_ db: WorldDatabase) async {
        usage = [:]
        mapOf = [:]
        guard !rows.isEmpty else { return }
        let ids = rows.map { String($0.id) }.joined(separator: ",")
        let ce = SQL.ident(await db.spawnEntryColumn("creature"))
        if table == .waypointData {
            if let r = try? await db.query("""
                SELECT ca.path_id, ct.name, c.guid, c.map FROM creature_addon ca
                JOIN creature c ON c.guid = ca.guid JOIN creature_template ct ON ct.entry = c.\(ce)
                WHERE ca.path_id IN (\(ids))
                """) {
                for row in r.rows { if let p = row[0].int { usage[p] = "\(row[1].string) (spawn \(row[2].string))"; mapOf[p] = row[3].int ?? 0 } }
            }
            if let r = try? await db.query("""
                SELECT cta.path_id, ct.name FROM creature_template_addon cta JOIN creature_template ct ON ct.entry = cta.entry
                WHERE cta.path_id IN (\(ids))
                """) {
                for row in r.rows { if let p = row[0].int, usage[p] == nil { usage[p] = "\(row[1].string) (all spawns)" } }
            }
        }
        // SmartAI references: action 53 (param2) and 232 (param1)
        if let r = try? await db.query("""
            SELECT IF(s.action_type = 53, s.action_param2, s.action_param1), ct.name,
                   (SELECT c.map FROM creature c WHERE c.\(ce) = ct.entry LIMIT 1) FROM smart_scripts s
            JOIN creature_template ct ON ct.entry = s.entryorguid
            WHERE s.source_type = 0 AND ((s.action_type = 53 AND s.action_param2 IN (\(ids))) OR (s.action_type = 232 AND s.action_param1 IN (\(ids))))
            """) {
            for row in r.rows { if let p = row[0].int, usage[p] == nil { usage[p] = "\(row[1].string) (SmartAI)"; mapOf[p] = row[2].int ?? 0 } }
        }
    }

    private func newPath() async {
        guard let db = app.db else { return }
        let start: Int64 = table == .waypointData ? CustomRanges.movementPath : CustomRanges.escortPath
        let id = (try? await db.nextFreeID(table: table.table, column: table.idColumn, minimum: start)) ?? start
        request = Request(table: table, pathID: id)
    }
}
