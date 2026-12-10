import SwiftUI

/// An area trigger as in the `areatrigger` table and AreaTrigger.dbc (same fields).
struct AreaTriggerDef: Codable, Hashable, Identifiable {
    var id: Int64
    var map: Int64
    var x: Double, y: Double, z: Double
    var radius: Double, length: Double, width: Double, height: Double, orientation: Double

    var isBox: Bool { radius == 0 && (length > 0 || width > 0) }

    func record(recordSize: Int) -> Data {
        var r = Data(count: recordSize)
        DBCWriter.set(&r, 0, UInt32(id)); DBCWriter.set(&r, 1, UInt32(map))
        for (i, v) in [x, y, z, radius, length, width, height, orientation].enumerated() { DBCWriter.set(&r, 2 + i, Float(v).bitPattern) }
        return r
    }
}

extension ClientPatch {
    /// AreaTrigger.dbc with the project's triggers (the client decides when a player stands in one).
    func areaTriggerTable(chain: MPQChain) -> Data? {
        let list = project.areaTriggers ?? []
        guard !list.isEmpty, let d = chain.read("DBFilesClient\\AreaTrigger.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) else { return nil }
        var w = DBCWriter(f)
        for t in list { w.put(t.record(recordSize: w.recordSize)) }
        return w.data()
    }
}

/// Area triggers on the zone map: teleports (portals, instance entrances), inns, quest spots and scripted spots.
struct AreaTriggersView: View {
    @Environment(AppModel.self) private var app
    struct Info { var teleport: (map: Int64, x: Double, y: Double, z: Double, o: Double, name: String)?; var script = ""; var inn = false; var quests: [Int64] = [] }

    @State private var map: Int64 = 0
    @State private var maps: [(Int64, Int)] = []
    @State private var triggers: [AreaTriggerDef] = []
    @State private var info: [Int64: Info] = [:]
    @State private var selected: Int64?
    @State private var viewport: MapViewport?
    @State private var panStart: MapViewport?
    @State private var dragging = false
    var initial: Int64? = nil

    var body: some View {
        SplitPane(.trailing, key: "triggers.detail", defaultWidth: 360, minWidth: 300, maxWidth: 520) {
            VStack(spacing: 8) {
                HStack {
                    Text("Area Triggers").font(Wow.font(20)).foregroundStyle(Wow.gold)
                    Picker("", selection: $map) { ForEach(maps, id: \.0) { Text("\(app.dbcName(.map, $0.0) ?? "Map \($0.0)") (\($0.1))").tag($0.0) } }
                        .labelsHidden().fixedSize()
                        .onChange(of: map) { viewport = nil; Task { await loadMap() } }
                    Spacer()
                    legend(.cyan, "Teleport"); legend(.yellow, "Quest"); legend(Wow.gold, "Inn"); legend(.purple, "Script"); legend(.gray, "Other")
                    Button { Task { await newTrigger() } } label: { Label("New Here", systemImage: "plus") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                        .help("A new trigger in the middle of the map view")
                }
                ZStack(alignment: .topTrailing) {
                    GeometryReader { g in canvas(g.size) }
                    MapControls(map: map, onZoom: { f in viewport = (viewport ?? fit()).zoomed(f) }, onFit: { viewport = nil })
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                Text("Click a trigger to select it; drag the selected one to move it. Drag elsewhere to pan.").font(.caption).foregroundStyle(Wow.muted)
            }
            .padding(12)
        } side: {
            if let id = selected, let i = triggers.firstIndex(where: { $0.id == id }) {
                TriggerDetail(trigger: $triggers[i], info: info[id] ?? Info()) { dest in
                    if let dest { map = dest.0; viewport = MapViewport(centerX: dest.1, centerY: dest.2, span: 200) }
                    else { Task { await loadMap() } }
                }
                .id(id)
            } else {
                ContentUnavailableView("Choose a trigger", systemImage: "circle.dashed",
                                       description: Text("Invisible spots that do something when a player walks in: portals and instance entrances, inns (rested XP), quest objectives and scripts."))
            }
        }
        .task { await loadMaps(); await loadMap(); if selected == nil { selected = initial } }
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) { Circle().fill(c).frame(width: 8, height: 8); Text(t).font(.caption).foregroundStyle(Wow.muted) }
    }

    private func color(_ t: AreaTriggerDef) -> Color {
        let i = info[t.id]
        if i?.teleport != nil { return .cyan }
        if !(i?.quests.isEmpty ?? true) { return .yellow }
        if i?.inn == true { return Wow.gold }
        if !(i?.script.isEmpty ?? true) { return .purple }
        return .gray
    }

    private func fit() -> MapViewport {
        if let s = triggers.first(where: { $0.id == selected }) { return MapViewport(centerX: s.x, centerY: s.y, span: 300) }
        return MapViewport.fit(triggers.map { ($0.x, $0.y) }, minSpan: 400)
    }

    private func canvas(_ size: CGSize) -> some View {
        let vp = viewport ?? fit()
        let _ = app.tiles.revision
        return Canvas { ctx, size in
            let has = MapLayer.drawTiles(ctx, size, vp, map: map, cache: app.tiles)
            MapLayer.drawGrid(ctx, size, vp, faint: has)
            let s = vp.scale(size)
            for t in triggers {
                let p = vp.toScreen(t.x, t.y, in: size)
                let c = color(t), sel = t.id == selected
                var path: Path
                if t.isBox {
                    let w = max(4, t.width * s), h = max(4, t.length * s)
                    path = Path(CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
                        .applying(CGAffineTransform(rotationAngle: -t.orientation).concatenating(CGAffineTransform(translationX: p.x, y: p.y)))
                } else {
                    let r = max(4, t.radius * s)
                    path = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                }
                ctx.fill(path, with: .color(c.opacity(sel ? 0.45 : 0.25)))
                ctx.stroke(path, with: .color(c), lineWidth: sel ? 2.5 : 1.2)
                if sel || s > 1.2 { ctx.draw(Text("\(t.id)").font(.caption2.bold()).foregroundStyle(.white), at: CGPoint(x: p.x, y: p.y)) }
            }
        }
        .background(Color(red: 0.1, green: 0.13, blue: 0.11))
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if panStart == nil && !dragging {
                    if let sel = triggers.first(where: { $0.id == selected }), hypot(vp.toScreen(sel.x, sel.y, in: size).x - v.startLocation.x, vp.toScreen(sel.x, sel.y, in: size).y - v.startLocation.y) < max(14, sel.radius * vp.scale(size)) {
                        dragging = true
                    } else { panStart = vp }
                }
                if dragging, let i = triggers.firstIndex(where: { $0.id == selected }), hypot(v.translation.width, v.translation.height) > 3 {
                    let w = vp.toWorld(v.location, in: size)
                    triggers[i].x = (w.x * 10).rounded() / 10; triggers[i].y = (w.y * 10).rounded() / 10
                } else if let st = panStart {
                    let sc = st.scale(size)
                    viewport = MapViewport(centerX: st.centerX + v.translation.height / sc, centerY: st.centerY + v.translation.width / sc, span: st.span)
                }
            }
            .onEnded { v in
                if hypot(v.translation.width, v.translation.height) < 3 {
                    selected = triggers.map { t -> (Int64, CGFloat) in
                        let p = vp.toScreen(t.x, t.y, in: size)
                        return (t.id, hypot(p.x - v.location.x, p.y - v.location.y) - CGFloat(max(t.radius, max(t.width, t.length) / 2) * vp.scale(size)))
                    }.filter { $0.1 < 10 }.min { $0.1 < $1.1 }?.0 ?? selected
                }
                panStart = nil; dragging = false
            })
        .gesture(MagnifyGesture().onChanged { v in viewport = (panStart ?? vp).zoomed(1 / v.magnification) }.onEnded { _ in panStart = nil })
    }

    private func loadMaps() async {
        guard let db = app.db else { return }
        let r = try? await db.query("SELECT `map`, COUNT(*) FROM `areatrigger` GROUP BY `map` ORDER BY COUNT(*) DESC")
        maps = (r?.rows ?? []).map { ($0[0].int ?? 0, Int($0[1].int ?? 0)) }
        if !maps.contains(where: { $0.0 == map }), let f = maps.first { map = f.0 }
    }

    func loadMap() async {
        guard let db = app.db else { return }
        let r = try? await db.query("SELECT `entry`, `map`, `x`, `y`, `z`, `radius`, `length`, `width`, `height`, `orientation` FROM `areatrigger` WHERE `map` = \(map)")
        triggers = (r?.rows ?? []).map { AreaTriggerDef(id: $0[0].int ?? 0, map: $0[1].int ?? 0, x: $0[2].double ?? 0, y: $0[3].double ?? 0, z: $0[4].double ?? 0,
                                                         radius: $0[5].double ?? 0, length: $0[6].double ?? 0, width: $0[7].double ?? 0, height: $0[8].double ?? 0, orientation: $0[9].double ?? 0) }
        let ids = triggers.map { String($0.id) }.joined(separator: ",")
        guard !ids.isEmpty else { info = [:]; return }
        var out: [Int64: Info] = [:]
        for r in (try? await db.query("SELECT `ID`, `target_map`, `target_position_x`, `target_position_y`, `target_position_z`, `target_orientation`, `Name` FROM `areatrigger_teleport` WHERE `ID` IN (\(ids))"))?.rows ?? [] {
            out[r[0].int ?? 0, default: Info()].teleport = (r[1].int ?? 0, r[2].double ?? 0, r[3].double ?? 0, r[4].double ?? 0, r[5].double ?? 0, r[6].string)
        }
        for r in (try? await db.query("SELECT `entry`, `ScriptName` FROM `areatrigger_scripts` WHERE `entry` IN (\(ids))"))?.rows ?? [] { out[r[0].int ?? 0, default: Info()].script = r[1].string }
        for r in (try? await db.query("SELECT `id` FROM `areatrigger_tavern` WHERE `id` IN (\(ids))"))?.rows ?? [] { out[r[0].int ?? 0, default: Info()].inn = true }
        for r in (try? await db.query("SELECT `id`, `quest` FROM `areatrigger_involvedrelation` WHERE `id` IN (\(ids))"))?.rows ?? [] { out[r[0].int ?? 0, default: Info()].quests.append(r[1].int ?? 0) }
        info = out
    }

    private func newTrigger() async {
        guard let db = app.db, let chain = app.client else { app.show(.error, "Needs your client (the trigger also goes into the client patch)"); return }
        var maxID = Int64((try? await db.query("SELECT COALESCE(MAX(`entry`), 0) FROM `areatrigger`"))?.rows.first?[0].int ?? 0)
        if let d = chain.read("DBFilesClient\\AreaTrigger.dbc", excluding: app.clientPatch.project.patchName), let f = try? DBCFile(data: d) {
            for r in 0..<f.recordCount { maxID = max(maxID, Int64(f.uint(r, 0))) }
        }
        maxID = max(maxID, (app.clientPatch.project.areaTriggers ?? []).map(\.id).max() ?? 0)
        let vp = viewport ?? fit()
        let z = app.groundZ(map: map, x: vp.centerX, y: vp.centerY) ?? 0
        let t = AreaTriggerDef(id: maxID + 1, map: map, x: (vp.centerX * 10).rounded() / 10, y: (vp.centerY * 10).rounded() / 10, z: z,
                               radius: 5, length: 0, width: 0, height: 0, orientation: 0)
        let sql = "INSERT INTO `areatrigger` (`entry`, `map`, `x`, `y`, `z`, `radius`, `length`, `width`, `height`, `orientation`) VALUES (\(t.id), \(t.map), \(t.x), \(t.y), \(t.z), 5, 0, 0, 0, 0);"
        do {
            try await db.transaction([sql])
            app.journal.add(ChangeEntry(title: "New area trigger \(t.id)", sql: sql, database: db.worldName))
            app.clientPatch.project.areaTriggers = (app.clientPatch.project.areaTriggers ?? []) + [t]
            app.clientPatch.save()
            triggers.append(t)
            selected = t.id
            app.show(.success, "Trigger \(t.id) created — it works after a server restart and with the rebuilt client patch")
        } catch { app.show(.error, error.localizedDescription) }
    }
}

private struct TriggerDetail: View {
    @Environment(AppModel.self) private var app
    @Binding var trigger: AreaTriggerDef
    let info: AreaTriggersView.Info
    let changed: ((Int64, Double, Double)?) -> Void
    @State private var original: AreaTriggerDef?
    @State private var tables: KeyedTablesModel?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Trigger \(String(trigger.id))").font(Wow.font(20)).foregroundStyle(Wow.gold)
                    Spacer()
                    if trigger != original {
                        Button("Revert") { if let original { trigger = original } }.buttonStyle(WowSecondaryButtonStyle())
                        Button("Save") { Task { await save() } }.buttonStyle(WowButtonStyle())
                    }
                }
                .controlSize(.small)
                if let t = info.teleport {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("TELEPORTS TO").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                        Text(t.name).foregroundStyle(Wow.cream)
                        HStack {
                            Text("\(app.dbcName(.map, t.map) ?? "Map \(t.map)") · \(String(format: "%.0f, %.0f, %.0f", t.x, t.y, t.z))").font(.callout).foregroundStyle(Wow.muted)
                            Button("Show") { changed((t.map, t.x, t.y)) }.buttonStyle(.borderless)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("SHAPE & POSITION").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    Grid(alignment: .leading, verticalSpacing: 6) {
                        GridRow { field("X", $trigger.x); field("Y", $trigger.y); field("Z", $trigger.z) }
                        GridRow { field("Radius", $trigger.radius); field("Height", $trigger.height); Text("") }
                        GridRow { field("Length", $trigger.length); field("Width", $trigger.width); field("Turn", $trigger.orientation) }
                    }
                    Text("A sphere when Radius is set, otherwise a box. The client checks this, so changes go into the client patch too.")
                        .font(.caption).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
                    TeleportButton(map: trigger.map, x: trigger.x, y: trigger.y, z: trigger.z)
                }
                if let tables { KeyedTablesEditor(model: tables) }
            }
            .padding(14)
        }
        .task {
            original = trigger
            guard let db = app.db else { return }
            let m = KeyedTablesModel(specs: [
                KeyedTableSpec(table: "areatrigger_teleport", key: "ID", title: "Teleport", help: "Where the player is sent (instance entrances, portals).",
                               kinds: ["target_map": .dbc(.map)]),
                KeyedTableSpec(table: "areatrigger_involvedrelation", key: "id", title: "Quest Objective", help: "Entering it completes the quest's exploration objective.",
                               kinds: ["quest": .reference(.quest)]),
                KeyedTableSpec(table: "areatrigger_tavern", key: "id", title: "Inn", help: "Players rest here (rested XP, logging out instantly)."),
                KeyedTableSpec(table: "areatrigger_scripts", key: "entry", title: "Script", help: "C++ or SmartAI script run on entering (SmartTrigger = SmartAI with source type 2)."),
            ], key: trigger.id, label: "area trigger \(trigger.id)")
            await m.load(db)
            tables = m
        }
    }

    private func field(_ l: String, _ v: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(l).font(.caption).foregroundStyle(Wow.muted).lineLimit(1).fixedSize()
            TextField("", value: v, format: .number.precision(.fractionLength(0...3))).textFieldStyle(.roundedBorder).frame(width: 72)
        }
    }

    private func save() async {
        guard let db = app.db else { return }
        let t = trigger
        let sql = "UPDATE `areatrigger` SET `x` = \(t.x), `y` = \(t.y), `z` = \(t.z), `radius` = \(t.radius), `length` = \(t.length), `width` = \(t.width), `height` = \(t.height), `orientation` = \(t.orientation) WHERE `entry` = \(t.id);"
        do {
            try await db.transaction([sql])
            app.journal.add(ChangeEntry(title: "Area trigger \(t.id)", sql: sql, database: db.worldName))
            var list = app.clientPatch.project.areaTriggers ?? []
            list.removeAll { $0.id == t.id }; list.append(t)
            app.clientPatch.project.areaTriggers = list
            app.clientPatch.save()
            original = t
            app.show(.success, "Saved — restart the server, and rebuild the client patch")
        } catch { app.show(.error, error.localizedDescription) }
    }
}
