import SwiftUI

/// Where a quest happens: givers (!), turn-ins (?), objective creatures and objects, creatures that drop the
/// quest items, and the quest's map regions (quest_poi), on the zone map — and the spot in 3D.
struct QuestMapView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel

    enum Role: String, CaseIterable, Identifiable {
        case giver = "Quest giver", ender = "Turn in", objective = "Objective", drop = "Drops quest item"
        var id: String { rawValue }
        var color: Color {
            switch self {
            case .giver: return Color(red: 1, green: 0.82, blue: 0)
            case .ender: return Color(red: 0.4, green: 0.85, blue: 1)
            case .objective: return Color(red: 1, green: 0.35, blue: 0.25)
            case .drop: return Color(red: 0.75, green: 0.45, blue: 1)
            }
        }
    }
    struct Point: Identifiable {
        let id = UUID()
        var role: Role, kind: EntityKind, entry: Int64, name: String, map: Int64, x: Double, y: Double, z: Double
    }
    struct Region: Identifiable { let id = UUID(); var objective: Int64; var map: Int64; var points: [(Double, Double)] }

    @State private var points: [Point] = []
    @State private var regions: [Region] = []
    @State private var map: Int64 = 0
    @State private var maps: [Int64] = []
    @State private var viewport: MapViewport?
    @State private var panStart: MapViewport?
    @State private var shown: Set<Role> = Set(Role.allCases)
    @State private var selected: UUID?
    @State private var loading = true
    @State private var show3D = false

    private var visible: [Point] { points.filter { $0.map == map && shown.contains($0.role) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ForEach(Role.allCases) { r in
                    let n = points.filter { $0.role == r && $0.map == map }.count
                    Toggle(isOn: Binding(get: { shown.contains(r) }, set: { if $0 { shown.insert(r) } else { shown.remove(r) } })) {
                        HStack(spacing: 4) { Circle().fill(r.color).frame(width: 9, height: 9); Text("\(r.rawValue) (\(n))") }
                    }
                    .toggleStyle(.checkbox)
                }
                if !regions.filter({ $0.map == map }).isEmpty {
                    HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(Color.yellow.opacity(0.35)).frame(width: 12, height: 9); Text("Quest area") }
                }
                Spacer()
                if maps.count > 1 {
                    Picker("Map", selection: $map) { ForEach(maps, id: \.self) { Text(app.dbcName(.map, $0) ?? "Map \($0)").tag($0) } }
                        .fixedSize()
                        .onChange(of: map) { viewport = nil }
                }
            }
            .font(.callout)
            ZStack(alignment: .topTrailing) {
                GeometryReader { geo in canvas(geo.size) }
                MapControls(map: map, onZoom: { f in viewport = (viewport ?? fit()).zoomed(f) }, onFit: { viewport = nil })
                if loading { ProgressView().padding(40).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Wow.goldDark))
            HStack(spacing: 10) {
                if let p = points.first(where: { $0.id == selected }) {
                    Circle().fill(p.role.color).frame(width: 9, height: 9)
                    Text(p.role.rawValue + ":").foregroundStyle(Wow.muted)
                    EntityLink(kind: p.kind, id: p.entry, name: p.name)
                    Text(String(format: "%.0f, %.0f", p.x, p.y)).font(.caption.monospaced()).foregroundStyle(Wow.muted)
                    Button { show3D = true } label: { Label("See in 3D…", systemImage: "cube") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                        .disabled(app.models == nil)
                    TeleportButton(map: p.map, x: p.x, y: p.y, z: p.z)
                } else {
                    Text(points.isEmpty && !loading ? "Nothing of this quest is spawned in the world yet." : "Click a marker for details. Drag to pan, pinch or use the buttons to zoom.")
                        .font(.caption).foregroundStyle(Wow.muted)
                }
                Spacer()
            }
            .frame(minHeight: 26)
        }
        .padding(16)
        .task(id: model.saveCount) { await load() }
        .sheet(isPresented: $show3D) {
            if let p = points.first(where: { $0.id == selected }) { QuestMap3D(points: points.filter { $0.map == p.map }, center: p) }
        }
    }

    private func canvas(_ size: CGSize) -> some View {
        let vp = viewport ?? fit()
        let _ = app.tiles.revision
        return Canvas { ctx, size in
            let hasTiles = MapLayer.drawTiles(ctx, size, vp, map: map, cache: app.tiles)
            MapLayer.drawGrid(ctx, size, vp, faint: hasTiles)
            for r in regions where r.map == map && r.points.count >= 3 {
                var path = Path()
                for (i, p) in r.points.enumerated() {
                    let s = vp.toScreen(p.0, p.1, in: size)
                    if i == 0 { path.move(to: s) } else { path.addLine(to: s) }
                }
                path.closeSubpath()
                ctx.fill(path, with: .color(.yellow.opacity(0.22)))
                ctx.stroke(path, with: .color(.yellow.opacity(0.7)), lineWidth: 1.5)
            }
            // Small dots first, quest givers / turn-ins on top
            for p in visible.sorted(by: { order($0.role) < order($1.role) }) {
                let s = vp.toScreen(p.x, p.y, in: size)
                let sel = p.id == selected
                switch p.role {
                case .giver, .ender:
                    let r: CGFloat = sel ? 12 : 10
                    let rect = CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(.black.opacity(0.75)))
                    ctx.stroke(Path(ellipseIn: rect), with: .color(p.role.color), lineWidth: sel ? 3 : 2)
                    ctx.draw(Text(p.role == .giver ? "!" : "?").font(.system(size: 14, weight: .black)).foregroundStyle(p.role.color), at: s)
                default:
                    let r: CGFloat = sel ? 6 : 4
                    ctx.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)), with: .color(p.role.color))
                    ctx.stroke(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)), with: .color(.black.opacity(0.6)), lineWidth: 1)
                }
            }
        }
        .background(Color(red: 0.1, green: 0.13, blue: 0.11))
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if panStart == nil { panStart = vp }
                if let st = panStart, hypot(v.translation.width, v.translation.height) > 3 {
                    let s = st.scale(size)
                    viewport = MapViewport(centerX: st.centerX + v.translation.height / s, centerY: st.centerY + v.translation.width / s, span: st.span)
                }
            }
            .onEnded { v in
                if hypot(v.translation.width, v.translation.height) < 3 {
                    selected = visible.map { ($0.id, hypot(vp.toScreen($0.x, $0.y, in: size).x - v.location.x, vp.toScreen($0.x, $0.y, in: size).y - v.location.y)) }
                        .filter { $0.1 < 16 }.min { $0.1 < $1.1 }?.0
                }
                panStart = nil
            })
        .gesture(MagnifyGesture().onChanged { v in viewport = (panStart ?? vp).zoomed(1 / v.magnification) }.onEnded { _ in panStart = nil })
    }

    private func order(_ r: Role) -> Int { r == .drop ? 0 : (r == .objective ? 1 : 2) }

    private func fit() -> MapViewport {
        var pts = visible.map { ($0.x, $0.y) }
        for r in regions where r.map == map { pts += r.points }
        return MapViewport.fit(pts, minSpan: 200)
    }

    private func load() async {
        guard let db = app.db else { return }
        loading = true
        defer { loading = false }
        let q = model.recordID
        let ce = SQL.ident(await db.spawnEntryColumn("creature"))
        func rows(_ sql: String) async -> [[SQLValue]] { (try? await db.query(sql).rows) ?? [] }
        func spawns(_ role: Role, creature sql: String) async -> [Point] {
            await rows(sql).map { Point(role: role, kind: .creature, entry: $0[0].int ?? 0, name: $0[1].string, map: $0[2].int ?? 0,
                                        x: $0[3].double ?? 0, y: $0[4].double ?? 0, z: $0[5].double ?? 0) }
        }
        func objects(_ role: Role, _ sql: String) async -> [Point] {
            await rows(sql).map { Point(role: role, kind: .gameObject, entry: $0[0].int ?? 0, name: $0[1].string, map: $0[2].int ?? 0,
                                        x: $0[3].double ?? 0, y: $0[4].double ?? 0, z: $0[5].double ?? 0) }
        }
        let cCols = "t.`entry`, t.`name`, c.`map`, c.`position_x`, c.`position_y`, c.`position_z`"
        let gCols = "t.`entry`, t.`name`, g.`map`, g.`position_x`, g.`position_y`, g.`position_z`"
        var out: [Point] = []
        out += await spawns(.giver, creature: "SELECT \(cCols) FROM `creature_queststarter` s JOIN `creature_template` t ON t.`entry` = s.`id` JOIN `creature` c ON c.\(ce) = s.`id` WHERE s.`quest` = \(q) LIMIT 50")
        out += await objects(.giver, "SELECT \(gCols) FROM `gameobject_queststarter` s JOIN `gameobject_template` t ON t.`entry` = s.`id` JOIN `gameobject` g ON g.`id` = s.`id` WHERE s.`quest` = \(q) LIMIT 50")
        out += await spawns(.ender, creature: "SELECT \(cCols) FROM `creature_questender` s JOIN `creature_template` t ON t.`entry` = s.`id` JOIN `creature` c ON c.\(ce) = s.`id` WHERE s.`quest` = \(q) LIMIT 50")
        out += await objects(.ender, "SELECT \(gCols) FROM `gameobject_questender` s JOIN `gameobject_template` t ON t.`entry` = s.`id` JOIN `gameobject` g ON g.`id` = s.`id` WHERE s.`quest` = \(q) LIMIT 50")
        for i in 1...4 {
            let target = model.value("RequiredNpcOrGo\(i)").int ?? 0
            if target > 0 {
                out += await spawns(.objective, creature: "SELECT \(cCols) FROM `creature_template` t JOIN `creature` c ON c.\(ce) = t.`entry` WHERE t.`entry` = \(target) LIMIT 400")
            } else if target < 0 {
                out += await objects(.objective, "SELECT \(gCols) FROM `gameobject_template` t JOIN `gameobject` g ON g.`id` = t.`entry` WHERE t.`entry` = \(-target) LIMIT 400")
            }
        }
        for i in 1...6 {
            let item = model.value("RequiredItemId\(i)").int ?? 0
            guard item > 0 else { continue }
            out += await spawns(.drop, creature: """
                SELECT \(cCols) FROM `creature_loot_template` l JOIN `creature_template` t ON t.`lootid` = l.`Entry` JOIN `creature` c ON c.\(ce) = t.`entry`
                WHERE l.`Item` = \(item) LIMIT 400
                """)
            out += await objects(.drop, """
                SELECT \(gCols) FROM `gameobject_loot_template` l JOIN `gameobject_template` t ON t.`Data1` = l.`Entry` AND t.`type` IN (3, 25)
                JOIN `gameobject` g ON g.`id` = t.`entry` WHERE l.`Item` = \(item) LIMIT 400
                """)
        }
        // Quest regions (POI): polygons in world coordinates
        var regs: [Region] = []
        let poi = await rows("SELECT `id`, `ObjectiveIndex`, `MapID` FROM `quest_poi` WHERE `QuestID` = \(q)")
        for p in poi {
            let pts = await rows("SELECT `X`, `Y` FROM `quest_poi_points` WHERE `QuestID` = \(q) AND `Idx1` = \(p[0].int ?? 0) ORDER BY `Idx2`")
                .map { (Double($0[0].int ?? 0), Double($0[1].int ?? 0)) }
            if !pts.isEmpty { regs.append(Region(objective: p[1].int ?? 0, map: p[2].int ?? 0, points: pts)) }
        }
        points = out
        regions = regs
        // Maps by importance: where the quest giver stands first
        var count: [Int64: Int] = [:]
        for p in out { count[p.map, default: 0] += p.role == .giver ? 1000 : 1 }
        for r in regs { count[r.map, default: 0] += 10 }
        maps = count.sorted { $0.value > $1.value }.map(\.key)
        if !maps.contains(map) { map = maps.first ?? 0 }
    }
}

/// The quest's spots near one point, as pins in the 3D world (read-only).
private struct QuestMap3D: View {
    @Environment(\.dismiss) private var dismiss
    @State private var world: World3DModel

    init(points: [QuestMapView.Point], center: QuestMapView.Point) {
        let w = World3DModel(map: center.map, center: SIMD3(center.x, center.y, center.z))
        w.markers = points.filter { hypot($0.x - center.x, $0.y - center.y) < 160 }.prefix(80).map {
            WorldMarker(id: $0.id, x: $0.x, y: $0.y, z: $0.z, o: 0, style: .pin)
        }
        w.selected = center.id
        _world = State(initialValue: w)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Quest spots in 3D").font(Wow.font(18)).foregroundStyle(Wow.gold)
                Spacer()
                World3DLayerMenu(model: world)
                Button("Done") { dismiss() }.buttonStyle(WowButtonStyle()).keyboardShortcut(.defaultAction)
            }
            .padding(12)
            World3DContainer(model: world, hint: "Orange pins: quest givers, objectives and drop sources nearby  ·  WASD to move  ·  drag to orbit  ·  scroll to zoom")
        }
        .frame(minWidth: 900, idealWidth: 1100, minHeight: 640, idealHeight: 760)
        .background(WowBackground())
    }
}
