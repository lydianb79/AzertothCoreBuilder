import SwiftUI

/// Flight points and routes on the continent map: add points, connect them, fly the route above the terrain.
struct FlightPathsView: View {
    @Environment(AppModel.self) private var app
    struct StockPath { let id: Int; let from: Int; let to: Int; let cost: Int; let points: [TaxiPointDef] }
    @State private var map = 0
    @State private var stockNodes: [TaxiNodeDef] = []
    @State private var stockPaths: [StockPath] = []
    @State private var selectedNode: Int?
    @State private var selectedPath: Int?
    @State private var connecting = false
    @State private var viewport: MapViewport?
    @State private var panStart: MapViewport?
    @State private var drag: (kind: Int, index: Int)?      // 0 node, 1 path point
    @State private var unsaved = false
    @State private var busy = false
    var initialNode: Int? = nil

    private var patch: ClientPatch { app.clientPatch }
    private var customNodes: [TaxiNodeDef] { patch.project.taxiNodes ?? [] }
    private var customPaths: [TaxiPathDef] { patch.project.taxiPaths ?? [] }
    private var allNodes: [TaxiNodeDef] { stockNodes + customNodes }
    private func node(_ id: Int) -> TaxiNodeDef? { allNodes.first { $0.id == id } }
    private func isCustomNode(_ id: Int) -> Bool { customNodes.contains { $0.id == id } }

    var body: some View {
        SplitPane(.trailing, key: "flight.detail", defaultWidth: 360, minWidth: 300, maxWidth: 520) {
            VStack(spacing: 8) {
                toolbar
                ZStack(alignment: .topTrailing) {
                    GeometryReader { g in canvas(g.size) }
                    MapControls(map: Int64(map), onZoom: { f in viewport = (viewport ?? fit()).zoomed(f) }, onFit: { viewport = nil })
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                Text(connecting ? "Click the flight point to fly to — the route goes both ways." : "Click a flight point or route. Drag your own points (and a selected route's waypoints) to move them; drag elsewhere to pan.")
                    .font(.caption).foregroundStyle(connecting ? .orange : Wow.muted)
            }
            .padding(12)
        } side: {
            ScrollView {
                if let id = selectedPath, let p = customPaths.first(where: { $0.id == id }) { customPathDetail(p) }
                else if let id = selectedPath, let p = stockPaths.first(where: { $0.id == id }) { stockPathDetail(p) }
                else if let id = selectedNode, let n = node(id) { nodeDetail(n) }
                else {
                    ContentUnavailableView("Flight points", systemImage: "bird",
                                           description: Text("Gold: both factions · blue: Alliance · red: Horde · pink: yours. Add a point, connect it to another, give it a flight master — then rebuild the client patch and restart the server."))
                }
            }
        }
        .task { load(); if selectedNode == nil, let initialNode { selectedNode = initialNode; if let n = node(initialNode) { map = n.map } } }
        .onChange(of: map) { viewport = nil }
    }

    private var toolbar: some View {
        HStack {
            Text("Flight Paths").font(Wow.font(20)).foregroundStyle(Wow.gold)
            Picker("", selection: $map) {
                ForEach([0, 1, 530, 571], id: \.self) { m in Text(app.dbcName(.map, Int64(m)) ?? "Map \(m)").tag(m) }
            }
            .labelsHidden().fixedSize()
            Spacer()
            Button { newNode() } label: { Label("New Flight Point", systemImage: "plus") }
                .buttonStyle(WowSecondaryButtonStyle()).disabled(app.client == nil)
            Button { Task { await saveServer() } } label: { Label(unsaved ? "Save to Server" : "Saved", systemImage: unsaved ? "square.and.arrow.down" : "checkmark") }
                .buttonStyle(WowButtonStyle()).disabled(!unsaved || busy)
        }
        .controlSize(.small)
    }

    // MARK: Canvas

    private func fit() -> MapViewport {
        if let id = selectedNode, let n = node(id), n.map == map { return MapViewport(centerX: n.x, centerY: n.y, span: 2500) }
        let pts = allNodes.filter { $0.map == map }.map { ($0.x, $0.y) }
        return MapViewport.fit(pts, minSpan: 1000)
    }

    private func color(_ n: TaxiNodeDef) -> Color {
        if isCustomNode(n.id) { return .pink }
        if n.mountAlliance > 0 && n.mountHorde > 0 { return Wow.gold }
        return n.mountAlliance > 0 ? .blue : (n.mountHorde > 0 ? .red : .gray)
    }

    private func canvas(_ size: CGSize) -> some View {
        let vp = viewport ?? fit()
        let _ = app.tiles.revision
        let nodes = allNodes.filter { $0.map == map }
        let nodeIDs = Set(nodes.map(\.id))
        return Canvas { ctx, size in
            let has = MapLayer.drawTiles(ctx, size, vp, map: Int64(map), cache: app.tiles)
            MapLayer.drawGrid(ctx, size, vp, faint: has)
            func line(_ pts: [TaxiPointDef], _ c: Color, _ w: CGFloat) {
                guard pts.count > 1 else { return }
                var p = Path()
                p.move(to: vp.toScreen(pts[0].x, pts[0].y, in: size))
                for q in pts.dropFirst() { p.addLine(to: vp.toScreen(q.x, q.y, in: size)) }
                ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
            for p in stockPaths where nodeIDs.contains(p.from) {
                let sel = p.id == selectedPath || p.from == selectedNode || p.to == selectedNode
                line(p.points, Wow.goldSoft.opacity(sel ? 0.9 : 0.25), sel ? 2.5 : 1)
            }
            for p in customPaths where nodeIDs.contains(p.from) {
                line(p.points, .pink.opacity(p.id == selectedPath ? 1 : 0.7), p.id == selectedPath ? 3 : 2)
                if p.id == selectedPath {
                    for q in p.points { let s = vp.toScreen(q.x, q.y, in: size); ctx.fill(Path(ellipseIn: CGRect(x: s.x - 3, y: s.y - 3, width: 6, height: 6)), with: .color(.white)) }
                }
            }
            for n in nodes {
                let s = vp.toScreen(n.x, n.y, in: size)
                let sel = n.id == selectedNode
                let r: CGFloat = sel ? 8 : 5.5
                ctx.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)), with: .color(color(n)))
                ctx.stroke(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)), with: .color(.black), lineWidth: 1.5)
                if sel || vp.span < 3000 {
                    ctx.draw(Text(n.name.components(separatedBy: ",").first ?? n.name).font(.caption.bold()).foregroundStyle(.white), at: CGPoint(x: s.x, y: s.y - 15))
                }
            }
        }
        .background(Color(red: 0.08, green: 0.1, blue: 0.14))
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if panStart == nil && drag == nil {
                    if let id = selectedNode, isCustomNode(id), let n = node(id), dist(vp.toScreen(n.x, n.y, in: size), v.startLocation) < 12 { drag = (0, 0) }
                    else if let id = selectedPath, let p = customPaths.first(where: { $0.id == id }),
                            let i = p.points.indices.dropFirst().dropLast().min(by: { dist(vp.toScreen(p.points[$0].x, p.points[$0].y, in: size), v.startLocation) < dist(vp.toScreen(p.points[$1].x, p.points[$1].y, in: size), v.startLocation) }),
                            dist(vp.toScreen(p.points[i].x, p.points[i].y, in: size), v.startLocation) < 8 { drag = (1, i) }
                    else { panStart = vp }
                }
                if let d = drag, hypot(v.translation.width, v.translation.height) > 3 {
                    let w = vp.toWorld(v.location, in: size)
                    if d.kind == 0, let id = selectedNode { moveNode(id, w.x, w.y) }
                    else if let id = selectedPath { movePoint(id, d.index, w.x, w.y) }
                } else if let st = panStart {
                    let sc = st.scale(size)
                    viewport = MapViewport(centerX: st.centerX + v.translation.height / sc, centerY: st.centerY + v.translation.width / sc, span: st.span)
                }
            }
            .onEnded { v in
                if hypot(v.translation.width, v.translation.height) < 3 { click(v.location, vp, size, nodes) }
                panStart = nil; drag = nil
            })
        .gesture(MagnifyGesture().onChanged { v in viewport = (panStart ?? vp).zoomed(1 / v.magnification) }.onEnded { _ in panStart = nil })
    }

    private func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private func click(_ p: CGPoint, _ vp: MapViewport, _ size: CGSize, _ nodes: [TaxiNodeDef]) {
        if let n = nodes.min(by: { dist(vp.toScreen($0.x, $0.y, in: size), p) < dist(vp.toScreen($1.x, $1.y, in: size), p) }), dist(vp.toScreen(n.x, n.y, in: size), p) < 12 {
            if connecting, let from = selectedNode, from != n.id { connect(from, n.id); connecting = false; return }
            selectedNode = n.id; selectedPath = nil; connecting = false
            return
        }
        // nearest route
        var best: (Int, CGFloat)?
        let paths = stockPaths.map { ($0.id, $0.points) } + customPaths.map { ($0.id, $0.points) }
        let mapNodes = Set(nodes.map(\.id))
        for (id, pts) in paths where pts.count > 1 {
            guard let from = (stockPaths.first { $0.id == id }?.from ?? customPaths.first { $0.id == id }?.from), mapNodes.contains(from) else { continue }
            for i in 1..<pts.count {
                let d = segDist(p, vp.toScreen(pts[i - 1].x, pts[i - 1].y, in: size), vp.toScreen(pts[i].x, pts[i].y, in: size))
                if d < (best?.1 ?? 6) { best = (id, d) }
            }
        }
        if let best { selectedPath = best.0; selectedNode = nil } else { selectedPath = nil; selectedNode = nil }
        connecting = false
    }

    private func segDist(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
        let t = l == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    // MARK: Side panels

    private func nodeDetail(_ n: TaxiNodeDef) -> some View {
        let custom = isCustomNode(n.id)
        let out = stockPaths.filter { $0.from == n.id }.map { ($0.id, $0.to, $0.cost, false) } + customPaths.filter { $0.from == n.id }.map { ($0.id, $0.to, $0.cost, true) }
        return VStack(alignment: .leading, spacing: 12) {
            if custom {
                TextField("Name", text: nodeBinding(n.id, \.name)).font(Wow.font(20)).textFieldStyle(.plain).foregroundStyle(Wow.gold)
            } else {
                Text(n.name).font(Wow.font(20)).foregroundStyle(Wow.gold)
            }
            Text("Flight point \(n.id) · \(String(format: "%.0f, %.0f, %.0f", n.x, n.y, n.z))").font(.callout).foregroundStyle(Wow.muted)
            if custom {
                HStack {
                    Toggle("Alliance", isOn: Binding(get: { n.mountAlliance > 0 }, set: { v in updateNode(n.id) { $0.mountAlliance = v ? FlightMeta.gryphon : 0 } }))
                    Toggle("Horde", isOn: Binding(get: { n.mountHorde > 0 }, set: { v in updateNode(n.id) { $0.mountHorde = v ? FlightMeta.windRider : 0 } }))
                }
            } else {
                Text([n.mountAlliance > 0 ? "Alliance" : nil, n.mountHorde > 0 ? "Horde" : nil].compactMap { $0 }.joined(separator: " & ") + " (game flight point)").foregroundStyle(Wow.cream)
            }
            HStack {
                Button { connecting = true } label: { Label("Connect to…", systemImage: "arrow.triangle.swap") }.buttonStyle(WowButtonStyle())
                TeleportButton(map: Int64(n.map), x: n.x, y: n.y, z: n.z)
                if custom { Button("Delete", role: .destructive) { deleteNode(n.id) }.buttonStyle(WowSecondaryButtonStyle()) }
            }
            .controlSize(.small)
            Text("ROUTES FROM HERE (\(out.count))").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            ForEach(out, id: \.0) { r in
                Button { selectedPath = r.0 } label: {
                    HStack {
                        Image(systemName: "arrow.right").foregroundStyle(r.3 ? .pink : Wow.muted)
                        Text(node(r.1)?.name ?? "Flight point \(r.1)").foregroundStyle(Wow.cream).lineLimit(1)
                        Spacer()
                        MoneyText(copper: Int64(r.2))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            FlightMasters(node: n, faction: n.mountHorde > 0 && n.mountAlliance == 0 ? 1 : 0)
        }
        .padding(14)
    }

    private func stockPathDetail(_ p: StockPath) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(node(p.from)?.name ?? "?") → \(node(p.to)?.name ?? "?")").font(Wow.font(18)).foregroundStyle(Wow.gold)
            HStack { Text("Route \(p.id) · \(p.points.count) waypoints · price").foregroundStyle(Wow.muted); MoneyText(copper: Int64(p.cost)) }
            Text("A route of the game. Make your own between any two flight points with Connect to….").font(.callout).foregroundStyle(Wow.muted)
        }
        .padding(14)
    }

    @State private var height = 40.0

    private func customPathDetail(_ p: TaxiPathDef) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(node(p.from)?.name ?? "?") → \(node(p.to)?.name ?? "?")").font(Wow.font(18)).foregroundStyle(Wow.gold)
            Text("Your route \(p.id) · \(p.points.count) waypoints").foregroundStyle(Wow.muted)
            HStack {
                Text("Price").foregroundStyle(Wow.muted)
                TextField("", value: Binding(get: { Double(p.cost) / 100 }, set: { v in updatePath(p.id) { $0.cost = Int(v * 100) } }), format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder).frame(width: 80)
                Text("silver").foregroundStyle(Wow.muted)
                MoneyText(copper: Int64(p.cost))
            }
            HStack {
                Text("Height above ground").foregroundStyle(Wow.muted)
                Slider(value: $height, in: 15...150, step: 5).frame(width: 140)
                Text("\(Int(height)) yd").monospacedDigit()
            }
            HStack {
                Button("Re-route Straight") { reroute(p.id) }.buttonStyle(WowSecondaryButtonStyle())
                Button("Delete Route", role: .destructive) { patch.project.taxiPaths?.removeAll { $0.id == p.id }; patch.save(); selectedPath = nil; unsaved = true }
                    .buttonStyle(WowSecondaryButtonStyle())
            }
            .controlSize(.small)
            Text("Drag the white waypoints on the map to fly around mountains or through a valley.").font(.caption).foregroundStyle(Wow.muted)
        }
        .padding(14)
    }

    private func nodeBinding(_ id: Int, _ kp: WritableKeyPath<TaxiNodeDef, String>) -> Binding<String> {
        Binding(get: { customNodes.first { $0.id == id }?[keyPath: kp] ?? "" }, set: { v in updateNode(id) { $0[keyPath: kp] = v } })
    }

    // MARK: Editing

    private func updateNode(_ id: Int, _ f: (inout TaxiNodeDef) -> Void) {
        guard let i = patch.project.taxiNodes?.firstIndex(where: { $0.id == id }) else { return }
        f(&patch.project.taxiNodes![i]); patch.save(); unsaved = true
    }

    private func updatePath(_ id: Int, _ f: (inout TaxiPathDef) -> Void) {
        guard let i = patch.project.taxiPaths?.firstIndex(where: { $0.id == id }) else { return }
        f(&patch.project.taxiPaths![i]); patch.save(); unsaved = true
    }

    private func moveNode(_ id: Int, _ x: Double, _ y: Double) {
        updateNode(id) { n in n.x = (x * 10).rounded() / 10; n.y = (y * 10).rounded() / 10; n.z = app.groundZ(map: Int64(n.map), x: n.x, y: n.y) ?? n.z }
        // routes keep their ends on the point
        guard let n = node(id) else { return }
        for p in customPaths where p.from == id || p.to == id {
            updatePath(p.id) { q in
                if q.from == id { q.points[0] = TaxiPointDef(x: n.x, y: n.y, z: n.z + 2) }
                if q.to == id { q.points[q.points.count - 1] = TaxiPointDef(x: n.x, y: n.y, z: n.z + 2) }
            }
        }
    }

    private func movePoint(_ id: Int, _ i: Int, _ x: Double, _ y: Double) {
        updatePath(id) { p in
            let g = app.groundZ(map: Int64(map), x: x, y: y) ?? p.points[i].z - height
            p.points[i] = TaxiPointDef(x: (x * 10).rounded() / 10, y: (y * 10).rounded() / 10, z: ((g + height) * 10).rounded() / 10)
        }
    }

    private func newNode() {
        let used = Set(allNodes.map(\.id))
        guard let id = (1..<FlightMeta.maxNodeID).first(where: { !used.contains($0) }) else { app.show(.error, "No flight point numbers left (the game allows \(FlightMeta.maxNodeID))"); return }
        let vp = viewport ?? fit()
        let z = app.groundZ(map: Int64(map), x: vp.centerX, y: vp.centerY) ?? 0
        let n = TaxiNodeDef(id: id, map: map, x: (vp.centerX * 10).rounded() / 10, y: (vp.centerY * 10).rounded() / 10, z: z,
                            name: "New Flight Point", mountHorde: FlightMeta.windRider, mountAlliance: FlightMeta.gryphon)
        patch.project.taxiNodes = customNodes + [n]
        patch.save(); unsaved = true
        selectedNode = id; selectedPath = nil
    }

    private func deleteNode(_ id: Int) {
        patch.project.taxiNodes?.removeAll { $0.id == id }
        patch.project.taxiPaths?.removeAll { $0.from == id || $0.to == id }
        patch.save(); unsaved = true; selectedNode = nil
    }

    private func nextPathID() -> Int {
        max(stockPaths.map(\.id).max() ?? 0, customPaths.map(\.id).max() ?? 0) + 1
    }

    /// Routes both ways between two flight points.
    private func connect(_ a: Int, _ b: Int) {
        guard let na = node(a), let nb = node(b) else { return }
        guard na.map == nb.map else { app.show(.error, "Both flight points must be on the same continent"); return }
        var list = customPaths
        for (f, t) in [(na, nb), (nb, na)] where !list.contains(where: { $0.from == f.id && $0.to == t.id }) && !stockPaths.contains(where: { $0.from == f.id && $0.to == t.id }) {
            let pts = FlightMeta.route(from: (f.x, f.y, f.z), to: (t.x, t.y, t.z), height: height) { x, y in app.groundZ(map: Int64(f.map), x: x, y: y) }
            list.append(TaxiPathDef(id: max(nextPathID(), (list.map(\.id).max() ?? 0) + 1), from: f.id, to: t.id, cost: FlightMeta.price(pts), points: pts))
        }
        patch.project.taxiPaths = list
        patch.save(); unsaved = true
        selectedPath = list.last { $0.from == a && $0.to == b }?.id
        selectedNode = nil
    }

    private func reroute(_ id: Int) {
        guard let p = customPaths.first(where: { $0.id == id }), let f = node(p.from), let t = node(p.to) else { return }
        updatePath(id) { $0.points = FlightMeta.route(from: (f.x, f.y, f.z), to: (t.x, t.y, t.z), height: height) { x, y in app.groundZ(map: Int64(f.map), x: x, y: y) } }
    }

    // MARK: Load / save

    private func load() {
        guard let chain = app.client else { return }
        let ex = patch.project.patchName
        var nodes: [TaxiNodeDef] = []
        if let d = chain.read("DBFilesClient\\TaxiNodes.dbc", excluding: ex), let f = try? DBCFile(data: d) {
            for r in 0..<f.recordCount {
                nodes.append(TaxiNodeDef(id: Int(f.uint(r, 0)), map: Int(f.uint(r, 1)), x: Double(Float(bitPattern: f.uint(r, 2))), y: Double(Float(bitPattern: f.uint(r, 3))), z: Double(Float(bitPattern: f.uint(r, 4))),
                                         name: f.localized(r, 5), mountHorde: Int(f.uint(r, 22)), mountAlliance: Int(f.uint(r, 23))))
            }
        }
        var pts: [Int: [(Int, TaxiPointDef)]] = [:]
        if let d = chain.read("DBFilesClient\\TaxiPathNode.dbc", excluding: ex), let f = try? DBCFile(data: d) {
            for r in 0..<f.recordCount {
                pts[Int(f.uint(r, 1)), default: []].append((Int(f.uint(r, 2)), TaxiPointDef(x: Double(Float(bitPattern: f.uint(r, 4))), y: Double(Float(bitPattern: f.uint(r, 5))), z: Double(Float(bitPattern: f.uint(r, 6))))))
            }
        }
        var paths: [StockPath] = []
        if let d = chain.read("DBFilesClient\\TaxiPath.dbc", excluding: ex), let f = try? DBCFile(data: d) {
            for r in 0..<f.recordCount {
                let id = Int(f.uint(r, 0))
                paths.append(StockPath(id: id, from: Int(f.uint(r, 1)), to: Int(f.uint(r, 2)), cost: Int(f.uint(r, 3)), points: (pts[id] ?? []).sorted { $0.0 < $1.0 }.map(\.1)))
            }
        }
        // Points without routes are unused test points of the game: hidden
        let routed = Set(paths.flatMap { [$0.from, $0.to] })
        stockNodes = nodes.filter { routed.contains($0.id) }
        stockPaths = paths
        let s = try? JSONEncoder().encode(customNodes), saved = UserDefaults.standard.data(forKey: "flight.saved")
        unsaved = !customNodes.isEmpty && s != saved
    }

    private func saveServer() async {
        guard let db = app.db, let chain = app.client else { return }
        busy = true; defer { busy = false }
        var sql = await patch.taxiServerSQL(chain: chain, db: db)
        // Points and routes you deleted
        let keepNodes = customNodes.map { String($0.id) }, keepPaths = customPaths.map { String($0.id) }
        sql.insert("DELETE FROM `taxinodes_dbc` WHERE `ID` NOT IN (\((keepNodes + ["0"]).joined(separator: ",")));", at: 0)
        sql.insert("DELETE FROM `taxipath_dbc` WHERE `ID` NOT IN (\((keepPaths + ["0"]).joined(separator: ",")));", at: 0)
        sql.insert("DELETE FROM `taxipathnode_dbc` WHERE `PathID` NOT IN (\((keepPaths + ["0"]).joined(separator: ",")));", at: 0)
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Flight paths (\(customNodes.count) points, \(customPaths.count) routes)", sql: sql.joined(separator: "\n"), database: db.worldName))
            UserDefaults.standard.set(try? JSONEncoder().encode(customNodes), forKey: "flight.saved")
            unsaved = false
            app.show(.success, "Saved — restart the server, and rebuild the client patch")
        } catch { app.show(.error, error.localizedDescription) }
    }
}

/// Flight masters near a flight point, and making a new one.
private struct FlightMasters: View {
    @Environment(AppModel.self) private var app
    let node: TaxiNodeDef
    let faction: Int
    @State private var masters: [(entry: Int64, name: String, dist: Double)] = []
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("FLIGHT MASTERS NEARBY").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            if masters.isEmpty { Text("None within 60 yards — players can't use this point without one.").font(.callout).foregroundStyle(.orange) }
            ForEach(masters, id: \.entry) { m in
                HStack { EntityLink(kind: .creature, id: m.entry, name: m.name); Spacer(); Text("\(Int(m.dist)) yd").font(.caption).foregroundStyle(Wow.muted) }
            }
            HStack {
                TextField("Name of a new flight master", text: $name).textFieldStyle(.roundedBorder)
                Button("Create Here") { Task { await create() } }.buttonStyle(WowSecondaryButtonStyle()).disabled(name.isEmpty || app.db == nil)
            }
            .controlSize(.small)
            Text("Copies the game's \(faction == 1 ? "wind rider master" : "gryphon master") and puts it next to the flight point.").font(.caption).foregroundStyle(Wow.muted)
        }
        .task(id: node) { await load() }
    }

    private func load() async {
        guard let db = app.db else { return }
        let ce = SQL.ident(await db.spawnEntryColumn("creature"))
        let r = try? await db.query("""
            SELECT t.`entry`, t.`name`, SQRT(POW(c.`position_x` - \(node.x), 2) + POW(c.`position_y` - \(node.y), 2)) d FROM `creature` c
            JOIN `creature_template` t ON t.`entry` = c.\(ce) WHERE c.`map` = \(node.map) AND (t.`npcflag` & 8192) <> 0
            AND ABS(c.`position_x` - \(node.x)) < 60 AND ABS(c.`position_y` - \(node.y)) < 60 ORDER BY d LIMIT 5
            """)
        masters = (r?.rows ?? []).map { ($0[0].int ?? 0, $0[1].string, $0[2].double ?? 0) }
    }

    private func create() async {
        guard let db = app.db, let ct = try? await db.schema("creature_template"), let cs = try? await db.schema("creature") else { return }
        let base = faction == 1 ? FlightMeta.masterTemplates.horde : FlightMeta.masterTemplates.alliance
        do {
            guard var row = try await db.fetchRows("creature_template", where: "`entry` = \(base)").first else { return }
            let entry = try await db.nextFreeID(table: "creature_template", column: "entry", minimum: Prefs.customStart(.creature))
            row[ct.resolve("entry") ?? "entry"] = .integer(entry)
            row[ct.resolve("name") ?? "name"] = .text(name)
            row[ct.resolve("subname") ?? "subname"] = .text(faction == 1 ? "Wind Rider Master" : "Gryphon Master")
            var sql = [SQLBuilder.insert("creature_template", schema: ct, rows: [row])!]
            if let ms = try? await db.schema("creature_template_model") {
                let models = try await db.fetchRows("creature_template_model", where: "`CreatureID` = \(base)").map { r -> [String: SQLValue] in var v = r; v[ms.resolve("CreatureID") ?? "CreatureID"] = .integer(entry); return v }
                if let i = SQLBuilder.insert("creature_template_model", schema: ms, rows: models) { sql.append(i) }
            }
            let guid = try await db.nextFreeID(table: "creature", column: "guid", minimum: CustomRanges.spawnGUID)
            var s = cs.blankRow
            let x = node.x + 3, y = node.y
            func set(_ c: String, _ v: SQLValue) { if let k = cs.resolve(c) { s[k] = v } }
            set("guid", .integer(guid)); set(await db.spawnEntryColumn("creature"), .integer(entry)); set("map", .integer(Int64(node.map)))
            set("position_x", .double(x)); set("position_y", .double(y)); set("position_z", .double(app.groundZ(map: Int64(node.map), x: x, y: y) ?? node.z))
            set("orientation", .double(3.14)); set("spawnMask", .integer(1)); set("phaseMask", .integer(1)); set("spawntimesecs", .integer(300)); set("equipment_id", .integer(1))
            set("Comment", .text("Flight master placed with AzerothCore Builder"))
            sql.append(SQLBuilder.insert("creature", schema: cs, rows: [s])!)
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Flight master \(name) at \(node.name)", kind: .creature, entityID: entry, sql: sql.joined(separator: "\n"), database: db.worldName))
            app.show(.success, "\(name) stands at \(node.name) — restart the server")
            name = ""
            await load()
        } catch { app.show(.error, error.localizedDescription) }
    }
}
