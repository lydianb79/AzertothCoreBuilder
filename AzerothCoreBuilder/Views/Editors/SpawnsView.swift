import SwiftUI
import AppKit

struct WorldLocation: Equatable {
    var map: Int64 = 0
    var zone: Int64 = 0
    var area: Int64 = 0
    var x: Double = 0
    var y: Double = 0
    var z: Double = 0
    var o: Double = 0
    var label = ""

    /// Parses the output of the in-game `.gps` command (paste from chat or the server console).
    static func parseGPS(_ text: String) -> WorldLocation? {
        func num(_ pattern: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
            let ns = text as NSString
            guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return nil }
            return ns.substring(with: m.range(at: 1))
        }
        guard let re = try? NSRegularExpression(pattern: #"\bX:\s*(-?[\d.]+)\s*,?\s*Y:\s*(-?[\d.]+)\s*,?\s*Z:\s*(-?[\d.]+)"#) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var loc = WorldLocation()
        loc.x = Double(ns.substring(with: m.range(at: 1))) ?? 0
        loc.y = Double(ns.substring(with: m.range(at: 2))) ?? 0
        loc.z = Double(ns.substring(with: m.range(at: 3))) ?? 0
        loc.map = Int64(num(#"\bMap:\s*(\d+)"#) ?? "0") ?? 0
        loc.zone = Int64(num(#"\bZone:\s*(\d+)"#) ?? "0") ?? 0
        loc.area = Int64(num(#"\bArea:\s*(\d+)"#) ?? "0") ?? 0
        loc.o = Double(num(#"\bOrientation:\s*(-?[\d.]+)"#) ?? "0") ?? 0
        loc.label = ".gps"
        return loc
    }
}

@MainActor
@Observable
final class SpawnListModel {
    let def: EntityDefinition
    let entry: Int64
    @ObservationIgnored let app: AppModel
    var schema: TableSchema?
    var rows: [RelatedRow] = []
    var original: [UUID: [String: SQLValue]] = [:]
    var deleted: [[String: SQLValue]] = []
    /// creature_addon.path_id per spawn guid (creatures only).
    var pathIDs: [Int64: Int64] = [:]
    var isLoading = false
    var error: String?

    init(def: EntityDefinition, entry: Int64, app: AppModel) {
        self.def = def
        self.entry = entry
        self.app = app
    }

    var table: String { def.spawnTable ?? "creature" }
    /// Resolved entry column (id or legacy id1).
    private(set) var entryColumn = "id"
    var guidColumn: String { schema?.resolve("guid") ?? "guid" }

    func load() async {
        guard let db = app.db, def.spawnTable != nil else { return }
        let entryCol = await db.spawnEntryColumn(table)
        entryColumn = entryCol
        isLoading = true
        defer { isLoading = false }
        do {
            schema = try await db.schema(table)
            let r = try await db.fetchRows(table, where: "\(SQL.ident(entryCol)) = \(entry)", orderBy: "guid", limit: 2000)
            rows = r.map { RelatedRow(values: $0) }
            original = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.values) })
            deleted = []
            await loadPaths()
        } catch { self.error = error.localizedDescription }
    }

    func loadPaths() async {
        guard table == "creature", let db = app.db, !rows.isEmpty else { return }
        let guids = rows.compactMap { $0.values[guidColumn]?.int }.map(String.init).joined(separator: ",")
        if let r = try? await db.query("SELECT `guid`, `path_id` FROM `creature_addon` WHERE `guid` IN (\(guids)) AND `path_id` <> 0") {
            pathIDs = Dictionary(r.rows.compactMap { row in row[0].int.flatMap { g in row[1].int.map { (g, $0) } } }, uniquingKeysWith: { a, _ in a })
        }
    }

    func isSaved(_ id: UUID) -> Bool { original[id] != nil }

    /// After a path was assigned in the DB, reflect MovementType = 2 without marking the row dirty.
    func markWaypointMovement(_ id: UUID, guid: Int64, path: Int64) {
        pathIDs[guid] = path
        guard let i = rows.firstIndex(where: { $0.id == id }), let c = schema?.resolve("MovementType") else { return }
        rows[i].values[c] = .integer(2)
        original[id]?[c] = .integer(2)
    }

    func isRowDirty(_ row: RelatedRow) -> Bool {
        guard let schema else { return false }
        guard let o = original[row.id] else { return true }
        return schema.columns.contains { c in c.coerce(row.values[c.name] ?? .null) != c.coerce(o[c.name] ?? .null) }
    }

    var isDirty: Bool { !deleted.isEmpty || rows.contains(where: isRowDirty) }

    func binding(_ id: UUID, _ column: String) -> Binding<SQLValue> {
        Binding(get: {
            guard let c = self.schema?.resolve(column), let r = self.rows.first(where: { $0.id == id }) else { return .null }
            return r.values[c] ?? .null
        }, set: { v in
            guard let c = self.schema?.resolve(column), let i = self.rows.firstIndex(where: { $0.id == id }) else { return }
            self.rows[i].values[c] = v
            if c.lowercased() == "orientation", self.table == "gameobject" { self.applyRotation(i) }
        })
    }

    private func applyRotation(_ i: Int) {
        guard let schema, let r2 = schema.resolve("rotation2"), let r3 = schema.resolve("rotation3") else { return }
        let o = rows[i].values[schema.resolve("orientation") ?? "orientation"]?.double ?? 0
        rows[i].values[r2] = .double(sin(o / 2))
        rows[i].values[r3] = .double(cos(o / 2))
        if let r0 = schema.resolve("rotation0") { rows[i].values[r0] = .double(0) }
        if let r1 = schema.resolve("rotation1") { rows[i].values[r1] = .double(0) }
    }

    func add(at loc: WorldLocation) async -> UUID? {
        guard let db = app.db, let schema else { return nil }
        let entryCol = entryColumn
        let maxLocal = rows.compactMap { $0.values[guidColumn]?.int }.max() ?? 0
        let dbNext = (try? await db.nextFreeID(table: table, column: "guid", minimum: CustomRanges.spawnGUID)) ?? CustomRanges.spawnGUID
        let guid = max(maxLocal + 1, dbNext)
        var row = schema.blankRow
        func set(_ c: String, _ v: SQLValue) { if let col = schema.resolve(c) { row[col] = v } }
        set("guid", .integer(guid))
        set(entryCol, .integer(entry))
        set("map", .integer(loc.map)); set("zoneId", .integer(loc.zone)); set("areaId", .integer(loc.area))
        set("position_x", .double(loc.x)); set("position_y", .double(loc.y)); set("position_z", .double(loc.z))
        set("orientation", .double(loc.o))
        set("spawnMask", .integer(1)); set("phaseMask", .integer(1))
        set("spawntimesecs", .integer(300))
        set("Comment", .text("Placed with AzerothCore Builder"))
        if table == "gameobject" {
            set("animprogress", .integer(100)); set("state", .integer(1))
            set("rotation2", .double(sin(loc.o / 2))); set("rotation3", .double(cos(loc.o / 2)))
        } else {
            set("equipment_id", .integer(1))
        }
        let r = RelatedRow(values: row)
        rows.append(r)
        return r.id
    }

    func duplicate(_ id: UUID) async -> UUID? {
        guard let src = rows.first(where: { $0.id == id }) else { return nil }
        func d(_ c: String) -> Double { src.values[schema?.resolve(c) ?? c]?.double ?? 0 }
        func i(_ c: String) -> Int64 { src.values[schema?.resolve(c) ?? c]?.int ?? 0 }
        let loc = WorldLocation(map: i("map"), zone: i("zoneId"), area: i("areaId"), x: d("position_x") + 2, y: d("position_y"), z: d("position_z"), o: d("orientation"))
        return await add(at: loc)
    }

    func remove(_ id: UUID) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        if original[id] != nil { deleted.append(rows[i].values) }
        rows.remove(at: i)
    }

    func save() async {
        guard let db = app.db, let schema else { return }
        var statements: [String] = []
        let g = guidColumn
        for d in deleted { statements.append(SQLBuilder.delete(table, key: [g: d[g] ?? .null])) }
        for row in rows where isRowDirty(row) {
            if let o = original[row.id] {
                let changes = row.values.filter { k, v in
                    guard let c = schema.column(k) else { return false }
                    return c.coerce(v) != c.coerce(o[k] ?? .null)
                }
                if let s = SQLBuilder.update(table, schema: schema, changes: changes, key: [g: o[g] ?? .null]) { statements.append(s) }
            } else if let s = SQLBuilder.insert(table, schema: schema, rows: [row.values]) {
                statements.append(s)
            }
        }
        guard !statements.isEmpty else { return }
        do {
            try await db.transaction(statements)
            app.journal.add(ChangeEntry(title: "Spawns of \(def.kind.singular.lowercased()) \(entry)", kind: def.kind, entityID: entry,
                                        sql: statements.joined(separator: "\n"), database: db.worldName))
            original = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.values) })
            deleted = []
            app.show(.success, "Spawns saved. New spawns appear after a worldserver restart (or use .npc add / .gobject add in game).")
        } catch {
            app.show(.error, error.localizedDescription)
        }
    }

    static func fields(for table: String) -> [SectionSpec] {
        let position = SectionSpec(title: "Position", icon: "location.fill", fields: [
            FieldSpec("map", "Map", .dbc(.map)),
            FieldSpec("zoneId", "Zone", .dbc(.area)),
            FieldSpec("areaId", "Area", .dbc(.area)),
            FieldSpec("position_x", "X", .decimal),
            FieldSpec("position_y", "Y", .decimal),
            FieldSpec("position_z", "Z", .decimal),
            FieldSpec("orientation", "Orientation", .decimal, help: "Radians, 0 = north, increases counter-clockwise"),
        ], columns: 1)
        if table == "gameobject" {
            return [position, SectionSpec(title: "Spawn", icon: "gearshape.fill", fields: [
                FieldSpec("spawntimesecs", "Respawn", .seconds, help: "Negative = despawned until triggered"),
                FieldSpec("spawnMask", "Difficulties", .flags(GameEnums.spawnMask)),
                FieldSpec("phaseMask", "Phase Mask", .integer),
                FieldSpec("state", "State", .enumeration(GameEnums.gameObjectState)),
                FieldSpec("animprogress", "Anim Progress", .integer),
                FieldSpec("rotation0", "Rotation 0", .decimal), FieldSpec("rotation1", "Rotation 1", .decimal),
                FieldSpec("rotation2", "Rotation 2", .decimal), FieldSpec("rotation3", "Rotation 3", .decimal),
                FieldSpec("ScriptName", "Script", .text), FieldSpec("Comment", "Comment", .text),
            ], columns: 1)]
        }
        return [position, SectionSpec(title: "Spawn", icon: "gearshape.fill", fields: [
            FieldSpec("spawntimesecs", "Respawn", .seconds),
            FieldSpec("MovementType", "Movement", .enumeration(GameEnums.movementType)),
            FieldSpec("wander_distance", "Wander Radius", .decimal),
            FieldSpec("spawnMask", "Difficulties", .flags(GameEnums.spawnMask)),
            FieldSpec("phaseMask", "Phase Mask", .integer),
            FieldSpec("equipment_id", "Equipment Set", .integer, help: "creature_equip_template ID (0 = none, -1 = random)"),
            FieldSpec("id2", "Alt. Entry 2", .reference(.creature)),
            FieldSpec("id3", "Alt. Entry 3", .reference(.creature)),
            FieldSpec("curhealth", "Health", .integer), FieldSpec("curmana", "Mana", .integer),
            FieldSpec("currentwaypoint", "Waypoint", .integer),
            FieldSpec("ScriptName", "Script", .text), FieldSpec("Comment", "Comment", .text),
        ], columns: 1)]
    }
}

struct SpawnsView: View {
    @Environment(AppModel.self) private var app
    let def: EntityDefinition
    let entry: Int64
    let entryName: String
    let isSaved: Bool

    @State private var model: SpawnListModel?
    @State private var selection: UUID?
    @State private var showPlacement = false
    @State private var collapsed: Set<String> = []
    @State private var pathRequest: PathRequest?
    @State private var placement: PlacementRequest?

    struct PathRequest: Identifiable {
        let id = UUID()
        let table: PathTable
        let pathID: Int64
        let context: PathContext
        let row: UUID
    }

    var body: some View {
        Group {
            if !isSaved {
                EmptyStateView(symbol: "mappin.slash", title: "Save first", message: "Save this \(def.kind.singular.lowercased()) before placing it in the world.")
            } else if let model {
                SplitPane(.trailing, key: "spawns.detail", defaultWidth: 380, minWidth: 330, maxWidth: 560, mainMinWidth: 340) {
                    list(model).frame(maxHeight: .infinity, alignment: .top)
                } side: {
                    detail(model).frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard isSaved, model == nil else { return }
            let m = SpawnListModel(def: def, entry: entry, app: app)
            model = m
            await m.load()
            selection = m.rows.first?.id
        }
        .sheet(item: $placement) { req in
            PlacementView(request: req, fit: Self.sheetSize()) { spots in
                guard let m = model else { return }
                if req.mode == .move, let id = req.row, let p = spots.first {
                    m.binding(id, "position_x").wrappedValue = .double(p.x)
                    m.binding(id, "position_y").wrappedValue = .double(p.y)
                    m.binding(id, "position_z").wrappedValue = .double(p.z)
                    m.binding(id, "orientation").wrappedValue = .double(p.o)
                    app.show(.info, "Position set — save the spawns to apply it")
                } else {
                    Task {
                        var last: UUID?
                        for p in spots {
                            last = await m.add(at: WorldLocation(map: req.map, x: p.x, y: p.y, z: p.z, o: p.o))
                        }
                        if let last { selection = last }
                        app.show(.info, "\(spots.count) spawn\(spots.count == 1 ? "" : "s") added — save the spawns to apply")
                    }
                }
            }
        }
        .sheet(item: $pathRequest) { req in
            WaypointEditorSheet(table: req.table, initialID: req.pathID, context: req.context) { saved in
                if let guid = req.context.spawnGUID { model?.markWaypointMovement(req.row, guid: guid, path: saved) }
            }
        }
        .sheet(isPresented: $showPlacement) {
            PlacementSheet(title: "Place \(entryName)") { loc in
                Task {
                    if let id = await model?.add(at: loc) { selection = id }
                }
            }
        }
    }

    private func list(_ m: SpawnListModel) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(m.rows.count) spawn\(m.rows.count == 1 ? "" : "s")").wowHeadline()
                if m.isDirty { Badge(text: "UNSAVED", color: .orange) }
                Spacer()
                Button { showPlacement = true } label: { Label("Place…", systemImage: "plus") }
                Button { add3D(m) } label: { Label("Add on Map / 3D…", systemImage: "mappin.and.ellipse") }
                    .disabled(app.models == nil || m.rows.isEmpty)
                    .help(app.models == nil ? "Add your WoW client in Settings → Client Data" : (m.rows.isEmpty ? "Place the first spawn with Place…, then add more in 3D" : "Click in the 3D world to add several spawns"))
                Button {
                    Task { await m.save() }
                } label: { Label("Save Spawns", systemImage: "square.and.arrow.down") }
                .buttonStyle(WowButtonStyle())
                .disabled(!m.isDirty)
            }
            .padding(12)
            Divider()
            if m.rows.isEmpty {
                VStack(spacing: 12) {
                    EmptyStateView(symbol: "mappin.and.ellipse", title: "Not placed yet",
                                   message: "Place it using a .gps paste, a teleport location, your character's current position, or coordinates.")
                    Button { showPlacement = true } label: { Label("Place in World…", systemImage: "mappin.and.ellipse") }
                        .controlSize(.large).buttonStyle(WowButtonStyle())
                }.frame(maxHeight: .infinity)
            } else {
                Table(m.rows, selection: $selection) {
                    TableColumn("GUID") { r in
                        HStack(spacing: 4) {
                            if m.isRowDirty(r) { Circle().fill(.orange).frame(width: 6, height: 6) }
                            Text(r.values[m.guidColumn]?.string ?? "").monospacedDigit()
                        }
                    }.width(80)
                    TableColumn("Map") { r in
                        let id = r.values["map"]?.int ?? 0
                        Text(app.dbcName(.map, id) ?? "\(id)").lineLimit(1)
                    }.width(min: 80, ideal: 120)
                    TableColumn("Zone") { r in
                        let id = r.values["zoneId"]?.int ?? 0
                        Text(id == 0 ? "—" : (app.dbcName(.area, id) ?? "\(id)")).lineLimit(1).foregroundStyle(.secondary)
                    }.width(min: 60, ideal: 110)
                    TableColumn("Position") { r in
                        Text(String(format: "%.1f, %.1f, %.1f", r.values["position_x"]?.double ?? 0, r.values["position_y"]?.double ?? 0, r.values["position_z"]?.double ?? 0))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }.width(min: 140, ideal: 170)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first {
                        Button("Duplicate Nearby") { Task { if let n = await m.duplicate(id) { selection = n } } }
                        Button("Copy Teleport Command") { copyGo(m, id) }
                        Divider()
                        Button("Remove", role: .destructive) { m.remove(id) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func detail(_ m: SpawnListModel) -> some View {
        if let id = selection, m.rows.contains(where: { $0.id == id }), let schema = m.schema {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Button { open3D(m, id) } label: { Label("Move on Map / 3D…", systemImage: "mappin.and.ellipse") }
                            .buttonStyle(WowButtonStyle())
                            .fixedSize()
                            .disabled(app.models == nil || app.minimap == nil)
                            .help(app.models == nil ? "Add your WoW client in Settings → Client Data to place visually" : "Step 1: pick the rough spot on the zone map. Step 2: the exact spot in 3D, with terrain, buildings and nearby spawns")
                        Spacer()
                        Button(role: .destructive) { m.remove(id); selection = m.rows.first?.id } label: { Image(systemName: "trash") }
                            .help("Remove this spawn (applied when you save the spawns)")
                    }
                    // Secondary actions wrap onto more lines instead of being cut off in a narrow pane
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        if let r = m.rows.first(where: { $0.id == id }) {
                            TeleportButton(map: r.values["map"]?.int ?? 0, x: r.values["position_x"]?.double ?? 0, y: r.values["position_y"]?.double ?? 0,
                                           z: r.values["position_z"]?.double ?? 0, o: r.values["orientation"]?.double ?? 0)
                                .fixedSize()
                        }
                        Button { copyGo(m, id) } label: { Label("Copy .go", systemImage: "location.north.line") }
                            .help("Copy a .go xyz command to teleport to this spawn in game")
                            .fixedSize()
                        Button { Task { if let n = await m.duplicate(id) { selection = n } } } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                            .fixedSize()
                    }
                    .controlSize(.small)
                    spawnMap(m, id)
                    if m.table == "creature" { pathCard(m, id) }
                    ForEach(SpawnListModel.fields(for: m.table)) { section in
                        SectionCard(section: section, schema: schema, collapsed: $collapsed,
                                    binding: { m.binding(id, $0) }, sibling: { _ in .null })
                    }
                }
                .padding(16)
            }
        } else {
            EmptyStateView(symbol: "cursorarrow.click", title: "No spawn selected", message: "Select a spawn to edit its position and respawn settings.")
        }
    }

    /// Sheets can't be larger than the window they belong to (they get cut off): size the placement sheet to fit.
    static func sheetSize() -> CGSize {
        let win = (NSApp.keyWindow ?? NSApp.mainWindow)?.frame.size ?? CGSize(width: 1400, height: 900)
        return CGSize(width: max(720, min(1400, win.width - 40)), height: max(520, min(940, win.height - 70)))
    }

    /// Add several new spawns by clicking in 3D, starting where the selected (or first) spawn is.
    private func add3D(_ m: SpawnListModel) {
        guard let r = m.rows.first(where: { $0.id == selection }) ?? m.rows.first else { return }
        func d(_ c: String) -> Double { r.values[m.schema?.resolve(c) ?? c]?.double ?? 0 }
        placement = PlacementRequest(kind: m.table == "gameobject" ? .gameObject : .creature, mode: .add, entry: entry, title: entryName,
                                     map: r.values["map"]?.int ?? 0, x: d("position_x"), y: d("position_y"), z: d("position_z"), o: d("orientation"))
    }

    private func open3D(_ m: SpawnListModel, _ id: UUID, in3D: Bool = false) {
        guard let r = m.rows.first(where: { $0.id == id }) else { return }
        func d(_ c: String) -> Double { r.values[m.schema?.resolve(c) ?? c]?.double ?? 0 }
        func i(_ c: String) -> Int64 { r.values[m.schema?.resolve(c) ?? c]?.int ?? 0 }
        placement = PlacementRequest(kind: m.table == "gameobject" ? .gameObject : .creature, entry: entry, title: entryName,
                                     map: i("map"), x: d("position_x"), y: d("position_y"), z: d("position_z"), o: d("orientation"),
                                     guid: i("guid"), row: id, startIn3D: in3D)
    }

    /// Live map of this spawn and its neighbours on the same map. Drag a marker to move it.
    private func spawnMap(_ m: SpawnListModel, _ id: UUID) -> some View {
        let map = m.rows.first { $0.id == id }?.values["map"]?.int ?? 0
        let markers = m.rows.filter { ($0.values["map"]?.int ?? -1) == map }.map { r in
            SpawnMapView.Marker(id: r.id, x: r.values["position_x"]?.double ?? 0, y: r.values["position_y"]?.double ?? 0,
                                label: r.values[m.guidColumn]?.string ?? "")
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(app.dbcName(.map, map) ?? "Map \(map)", systemImage: "map.fill").wowHeadline()
                if let z = m.rows.first(where: { $0.id == id })?.values["zoneId"]?.int, z > 0, let n = app.dbcName(.area, z) {
                    Text("· \(n)").foregroundStyle(.secondary)
                }
                Spacer()
                Button { open3D(m, id, in3D: true) } label: { Label("Open in 3D…", systemImage: "cube.transparent") }
                    .controlSize(.small)
                    .disabled(app.models == nil || app.minimap == nil)
                    .help("Open this spot in 3D")
            }
            SpawnMapView(map: map, markers: markers, selection: $selection) { rid, x, y in
                let rx = (x * 100).rounded() / 100, ry = (y * 100).rounded() / 100
                m.binding(rid, "position_x").wrappedValue = .double(rx)
                m.binding(rid, "position_y").wrappedValue = .double(ry)
                let z = m.binding(rid, "position_z").wrappedValue.double ?? 0
                m.binding(rid, "position_z").wrappedValue = .double(PathCanvas.snappedZ(app: app, map: map, x: rx, y: ry, near: z))
            }
            .frame(height: 280)
            Text("2D map: drag a marker to move a spawn. For buildings, caves and exact heights use 3D.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .card(padding: 12)
    }

    @ViewBuilder
    private func pathCard(_ m: SpawnListModel, _ id: UUID) -> some View {
        let row = m.rows.first { $0.id == id }
        let guid = row?.values[m.guidColumn]?.int ?? 0
        let path = m.pathIDs[guid] ?? 0
        let moving = (row?.values["MovementType"]?.int ?? 0) == 2
        HStack(spacing: 10) {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill").foregroundStyle(.green).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Movement Path").wowHeadline()
                Group {
                    if !m.isSaved(id) { Text("Save the spawn first, then give it a path.") }
                    else if path > 0 { Text("Walks path \(String(path))" + (moving ? "" : " — but Movement isn't set to Waypoint")) }
                    else { Text("Stands still or wanders. Give it a patrol route.") }
                }
                .font(.caption).foregroundStyle(path > 0 && !moving ? .orange : .secondary)
            }
            Spacer()
            Button(path > 0 ? "Edit Path…" : "Create Path…") { Task { await openPath(m, id, guid: guid, existing: path) } }
                .disabled(!m.isSaved(id))
        }
        .card(padding: 12)
    }

    private func openPath(_ m: SpawnListModel, _ id: UUID, guid: Int64, existing: Int64) async {
        guard let db = app.db, let row = m.rows.first(where: { $0.id == id }) else { return }
        var pathID = existing
        if pathID == 0 {
            // AzerothCore convention: path id = spawn guid × 10
            pathID = await CustomRanges.preferred(guid * 10, table: "waypoint_data", column: "id", fallback: CustomRanges.movementPath, db: db)
        }
        let map = row.values["map"]?.int ?? 0
        var ctx = PathContext(map: map, spawnGUID: guid, title: "\(entryName) — spawn \(guid)")
        for r in m.rows where (r.values["map"]?.int ?? -1) == map {
            let g = r.values[m.guidColumn]?.int ?? 0
            ctx.markers.append(.init(x: r.values["position_x"]?.double ?? 0, y: r.values["position_y"]?.double ?? 0,
                                     label: r.id == id ? "Spawn" : "\(g)", isPrimary: r.id == id))
        }
        pathRequest = PathRequest(table: .waypointData, pathID: pathID, context: ctx, row: id)
    }

    private func copyGo(_ m: SpawnListModel, _ id: UUID) {
        guard let r = m.rows.first(where: { $0.id == id }) else { return }
        let cmd = String(format: ".go xyz %.3f %.3f %.3f %d", r.values["position_x"]?.double ?? 0, r.values["position_y"]?.double ?? 0,
                         r.values["position_z"]?.double ?? 0, Int(r.values["map"]?.int ?? 0))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        app.show(.info, "Copied \(cmd)")
    }
}

// MARK: - Placement

struct PlacementSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let title: String
    let onPlace: (WorldLocation) -> Void

    enum Source: String, CaseIterable { case gps = "Paste .gps", character = "My Character", teleport = "Teleport Location", manual = "Coordinates" }
    @State private var source: Source = .gps
    @State private var gpsText = ""
    @State private var location: WorldLocation?
    @State private var manual = WorldLocation()

    // Character
    @State private var charQuery = ""
    @State private var characters: [(String, WorldLocation, Bool)] = []
    @State private var charError: String?
    @State private var saving = false

    // Teleports
    @State private var teleQuery = ""
    @State private var teles: [WorldLocation] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                IconTile(symbol: "mappin.and.ellipse", color: .green, size: 28)
                Text(title).font(.title3.weight(.semibold))
            }
            Picker("", selection: $source) {
                ForEach(Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()

            Group {
                switch source {
                case .gps: gpsPane
                case .character: characterPane
                case .teleport: teleportPane
                case .manual: manualPane
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)

            Divider()
            HStack {
                if let l = currentLocation {
                    Image(systemName: "location.fill").foregroundStyle(.green)
                    Text("\(app.dbcName(.map, l.map) ?? "Map \(l.map)") · \(String(format: "%.2f, %.2f, %.2f  o %.2f", l.x, l.y, l.z, l.o))")
                        .font(.callout.monospacedDigit()).lineLimit(1)
                } else {
                    Text("Choose a location").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Place Here") {
                    if let l = currentLocation { onPlace(l); dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(currentLocation == nil)
            }
        }
        .padding(20)
        .frame(width: 640, height: 500)
    }

    private var currentLocation: WorldLocation? { source == .manual ? manual : location }

    private var gpsPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Type **.gps** in game (or in the worldserver console with a target) and paste the output here.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $gpsText)
                .font(.system(.callout, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .frame(height: 170)
                .onChange(of: gpsText) { location = WorldLocation.parseGPS(gpsText) }
            HStack {
                Button("Paste from Clipboard") {
                    gpsText = NSPasteboard.general.string(forType: .string) ?? ""
                }
                if !gpsText.isEmpty && location == nil {
                    Label("Could not find X: Y: Z: in the text", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                }
            }
        }
    }

    private var characterPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Uses the position stored in **\(app.activeProfile.charactersDatabase).characters**. Positions are saved on logout or with `.save` — or let the app run `.saveall` over SOAP.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("Character name", text: $charQuery).textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await loadCharacters() } }
                Button("Search") { Task { await loadCharacters() } }
                Button {
                    Task {
                        saving = true
                        defer { saving = false }
                        do { _ = try await app.soap?.execute("saveall"); try? await Task.sleep(for: .milliseconds(800)); await loadCharacters() }
                        catch { charError = error.localizedDescription }
                    }
                } label: { if saving { ProgressView().controlSize(.small) } else { Text("Save All & Refresh") } }
                .disabled(app.soap == nil)
                .help(app.soap == nil ? "Configure SOAP in Settings to use this" : "Runs .saveall on the worldserver")
            }
            if let charError { Text(charError).foregroundStyle(.red).font(.callout) }
            List(characters, id: \.0) { c in
                Button {
                    location = c.1
                } label: {
                    HStack {
                        Circle().fill(c.2 ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                        Text(c.0).fontWeight(.medium)
                        Spacer()
                        Text("\(app.dbcName(.map, c.1.map) ?? "Map \(c.1.map)")  \(app.dbcName(.area, c.1.zone) ?? "")")
                            .foregroundStyle(.secondary).font(.callout)
                        if location == c.1 { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.bordered)
        }
        .task { await loadCharacters() }
    }

    private var teleportPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search game_tele (e.g. Goldshire, Dalaran)", text: $teleQuery)
                .textFieldStyle(.roundedBorder)
                .onChange(of: teleQuery) { Task { await loadTeles() } }
            List(teles, id: \.label) { t in
                Button { location = t } label: {
                    HStack {
                        Text(t.label).fontWeight(.medium)
                        Spacer()
                        Text(app.dbcName(.map, t.map) ?? "Map \(t.map)").foregroundStyle(.secondary).font(.callout)
                        if location == t { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .listStyle(.bordered)
        }
        .task { await loadTeles() }
    }

    private var manualPane: some View {
        Form {
            Picker("Map", selection: $manual.map) {
                ForEach(GameEnums.maps, id: \.0) { Text("\($0.1) (\($0.0))").tag($0.0) }
            }
            TextField("X", value: $manual.x, format: .number.grouping(.never))
            TextField("Y", value: $manual.y, format: .number.grouping(.never))
            TextField("Z", value: $manual.z, format: .number.grouping(.never))
            TextField("Orientation", value: $manual.o, format: .number.grouping(.never))
            TextField("Zone ID (optional)", value: $manual.zone, format: .number.grouping(.never))
        }
        .formStyle(.grouped)
    }

    private func loadCharacters() async {
        guard let db = app.db else { return }
        charError = nil
        let chars = SQL.ident(app.activeProfile.charactersDatabase)
        var sql = "SELECT name, map, zone, position_x, position_y, position_z, orientation, online FROM \(chars).`characters`"
        if !charQuery.isEmpty { sql += " WHERE name LIKE \(SQL.quote("%\(SQL.likeEscape(charQuery))%"))" }
        sql += " ORDER BY online DESC, logout_time DESC LIMIT 50"
        do {
            let r = try await db.query(sql)
            characters = r.rows.map { row in
                (row[0].string, WorldLocation(map: row[1].int ?? 0, zone: row[2].int ?? 0, area: 0,
                                              x: row[3].double ?? 0, y: row[4].double ?? 0, z: row[5].double ?? 0, o: row[6].double ?? 0,
                                              label: row[0].string), (row[7].int ?? 0) != 0)
            }
        } catch {
            charError = "Could not read characters: \(error.localizedDescription)"
        }
    }

    private func loadTeles() async {
        guard let db = app.db else { return }
        var sql = "SELECT name, map, position_x, position_y, position_z, orientation FROM game_tele"
        if !teleQuery.isEmpty { sql += " WHERE name LIKE \(SQL.quote("%\(SQL.likeEscape(teleQuery))%"))" }
        sql += " ORDER BY name LIMIT 200"
        if let r = try? await db.query(sql) {
            teles = r.rows.map { WorldLocation(map: $0[1].int ?? 0, x: $0[2].double ?? 0, y: $0[3].double ?? 0, z: $0[4].double ?? 0, o: $0[5].double ?? 0, label: $0[0].string) }
        }
    }
}
