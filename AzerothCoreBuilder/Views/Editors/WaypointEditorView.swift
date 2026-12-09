import SwiftUI
import AppKit

/// Opens a path for editing in a sheet. `onSaved` receives the (possibly new) path ID.
struct WaypointEditorSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let table: PathTable
    let initialID: Int64
    var context = PathContext()
    var onSaved: (Int64) -> Void = { _ in }

    @State private var model: WaypointPathModel?
    @State private var selection: UUID?
    @State private var showPlacement = false
    @State private var showGPS = false
    @State private var saving = false
    @State private var error: String?
    @State private var mapID: Int64 = -1
    @AppStorage("path.view3D") private var view3D = false

    var body: some View {
        VStack(spacing: 0) {
            if let model {
                header(model)
                Divider()
                SplitPane(.trailing, key: "path.side", defaultWidth: 360, minWidth: 320, maxWidth: 460, mainMinWidth: 420) {
                    Group {
                        if view3D && app.models != nil {
                            PathWorld3D(model: model, context: context, map: mapID < 0 ? context.map : mapID, selection: $selection)
                        } else {
                            PathCanvas(model: model, context: context, map: mapID < 0 ? context.map : mapID, selection: $selection)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } side: {
                    sidePanel(model)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                footer(model)
            } else if let error {
                EmptyStateView(symbol: "exclamationmark.triangle", title: "Could not load path", message: error)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 980, idealWidth: 1180, minHeight: 640, idealHeight: 760)
        .task {
            guard model == nil, let db = app.db else { return }
            let m = WaypointPathModel(table: table, pathID: initialID)
            do { try await m.load(db); model = m; selection = m.points.first?.id }
            catch { self.error = error.localizedDescription }
        }
        .sheet(isPresented: $showPlacement) {
            PlacementSheet(title: "Add Waypoint") { loc in
                if let m = model { selection = m.add(x: loc.x, y: loc.y, z: loc.z, o: loc.o, after: selection) }
            }
        }
        .sheet(isPresented: $showGPS) {
            GPSPasteSheet { loc in
                if let m = model { selection = m.add(x: loc.x, y: loc.y, z: loc.z, o: loc.o, after: selection) }
            }
        }
    }

    // MARK: Header / footer

    private func header(_ m: WaypointPathModel) -> some View {
        HStack(spacing: 12) {
            IconTile(symbol: "point.topleft.down.to.point.bottomright.curvepath.fill", color: .green, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(context.title.isEmpty ? m.table.title : context.title).font(.title3.weight(.semibold))
                    if !m.existed { Badge(text: "NEW", color: .green) } else if m.isDirty { Badge(text: "EDITED", color: .orange) }
                }
                HStack(spacing: 6) {
                    Text(m.table.table).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text("Path").font(.caption).foregroundStyle(.secondary)
                    if m.existed {
                        Text(verbatim: "\(m.pathID)").font(.caption.monospacedDigit())
                    } else {
                        IntegerField(value: Binding(get: { .integer(m.pathID) }, set: { m.changeID($0.int ?? m.pathID) }), width: 110)
                            .controlSize(.small)
                    }
                }
            }
            Spacer()
            Picker("View", selection: $view3D) {
                Text("2D Map").tag(false)
                Text("3D").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 130)
            .disabled(app.models == nil)
            .help(app.models == nil ? "Add your WoW client in Settings → Client Data for the 3D view" : "Top-down map or the 3D world")
            Picker("Map", selection: Binding(get: { mapID < 0 ? context.map : mapID }, set: { mapID = $0 })) {
                ForEach(GameEnums.maps, id: \.0) { Text(app.dbcName(.map, $0.0) ?? $0.1).tag($0.0) }
            }
            .frame(width: 230)
            .help("Paths don't store their map — pick it to see the right terrain")
            stat("\(m.points.count)", "points")
            stat("\(Int(m.totalLength.rounded())) yd", "length")
            stat(SmartDescribe.seconds(m.totalDelay), "total waits")
        }
        .padding(14)
    }

    private func stat(_ v: String, _ l: String) -> some View {
        VStack(spacing: 1) {
            Text(v).font(.headline.monospacedDigit())
            Text(l).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
    }

    private func footer(_ m: WaypointPathModel) -> some View {
        HStack(alignment: .center, spacing: 10) {
            let issues = m.issues
            if let first = issues.first {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(first + (issues.count > 1 ? "  (+\(issues.count - 1) more)" : "")).font(.callout).lineLimit(2)
                    .help(issues.joined(separator: "\n"))
            } else {
                Text(m.table.help).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("Revert") { m.revert() }.disabled(!m.isDirty)
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button {
                Task { await save(m) }
            } label: {
                if saving { ProgressView().controlSize(.small) } else { Text(context.spawnGUID != nil ? "Save Path & Assign" : "Save Path") }
            }
            .keyboardShortcut("s", modifiers: .command)
            .buttonStyle(WowButtonStyle())
            .disabled(saving || (!m.isDirty && (context.spawnGUID == nil || m.existed)) || m.points.isEmpty)
        }
        .padding(12)
    }

    // MARK: Side panel

    private func sidePanel(_ m: WaypointPathModel) -> some View {
        VStack(spacing: 0) {
            HStack {
                Menu {
                    Button("Continue Path (+5 yd)") { selection = m.addNear(selection) }.disabled(m.points.isEmpty)
                    Button("From .gps Output…") { showGPS = true }
                    Button("From Location / Character…") { showPlacement = true }
                    if m.points.isEmpty, let primary = context.markers.first(where: \.isPrimary) {
                        Button("At Spawn Position") { selection = m.add(x: primary.x, y: primary.y, z: 0) }
                    }
                } label: { Label("Add Point", systemImage: "plus") }
                .fixedSize()
                Spacer()
                if app.terrain != nil {
                    Button {
                        let map = mapID < 0 ? context.map : mapID
                        for p in m.points {
                            let pos = m.position(p)
                            m.binding(p.id, "position_z").wrappedValue = .double(PathCanvas.snappedZ(app: app, map: map, x: pos.x, y: pos.y, near: pos.z))
                        }
                    } label: { Image(systemName: "mountain.2") }
                    .help("Snap all outdoor points to the terrain (points far from the ground, e.g. in buildings, are kept)")
                }
                Button { m.reverse() } label: { Image(systemName: "arrow.left.arrow.right") }
                    .help("Reverse path direction").disabled(m.points.count < 2)
            }
            .padding(10)
            Divider()
            List(selection: $selection) {
                ForEach(m.points) { p in
                    let pos = m.position(p)
                    HStack(spacing: 8) {
                        Text(verbatim: "\(p.values[m.table.pointColumn]?.int ?? 0)")
                            .font(.caption.monospacedDigit().weight(.bold))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.green.opacity(0.2)))
                        Text(String(format: "%.1f, %.1f, %.1f", pos.x, pos.y, pos.z)).font(.callout.monospacedDigit())
                        Spacer()
                        let delay = p.values["delay"]?.int ?? 0
                        if delay > 0 { Label(SmartDescribe.seconds(delay), systemImage: "clock").font(.caption).foregroundStyle(.secondary) }
                    }
                    .tag(p.id)
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 160)
            if let id = selection, m.points.contains(where: { $0.id == id }) {
                Divider()
                pointInspector(m, id)
            }
        }
    }

    private func pointInspector(_ m: WaypointPathModel, _ id: UUID) -> some View {
        let s = m.schema
        var specs: [FieldSpec] = [
            FieldSpec("position_x", "X", .decimal), FieldSpec("position_y", "Y", .decimal), FieldSpec("position_z", "Z", .decimal),
            FieldSpec("orientation", "Orientation", .decimal, help: "Facing when the point is reached (leave empty to keep heading)"),
            FieldSpec("delay", "Wait", .milliseconds, help: "Pause at this point"),
        ]
        if m.table == .waypointData {
            specs += [
                FieldSpec("move_type", "Move", .enumeration(PathTable.moveType)),
                FieldSpec("velocity", "Speed Override", .decimal, help: "0 = creature's normal speed"),
                FieldSpec("smoothTransition", "Smooth Transition", .bool, help: "Don't stop at this point"),
                FieldSpec("action", "Script (waypoint_scripts)", .integer),
                FieldSpec("action_chance", "Script Chance %", .integer),
            ]
        } else {
            specs.append(FieldSpec("point_comment", "Comment", .text))
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button { m.moveUp(id) } label: { Image(systemName: "arrow.up") }
                    Button { m.moveDown(id) } label: { Image(systemName: "arrow.down") }
                    Button { selection = m.addNear(id) } label: { Label("Insert After", systemImage: "plus") }
                    Spacer()
                    Button { copyGo(m, id) } label: { Image(systemName: "location.north.line") }.help("Copy .go xyz to this point")
                    if app.terrain != nil {
                        Button {
                            if let p = m.points.first(where: { $0.id == id }), let g = app.groundZ(map: mapID < 0 ? context.map : mapID, x: m.position(p).x, y: m.position(p).y) {
                                m.binding(id, "position_z").wrappedValue = .double((g * 100).rounded() / 100)
                            }
                        } label: { Image(systemName: "arrow.down.to.line") }
                        .help("Snap Z to the terrain height (not for points inside buildings or caves)")
                    }
                    Button(role: .destructive) {
                        let i = m.points.firstIndex { $0.id == id } ?? 0
                        m.remove(id)
                        selection = m.points.indices.contains(max(0, i - 1)) ? m.points[max(0, i - 1)].id : nil
                    } label: { Image(systemName: "trash") }
                }
                .controlSize(.small)
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 7) {
                    ForEach(specs.filter { s?.has($0.column) ?? true }) { spec in
                        GridRow {
                            Text(spec.label).foregroundStyle(.secondary).lineLimit(1).gridColumnAlignment(.trailing)
                                .help(spec.help ?? spec.column)
                            FieldControl(spec: spec, column: s?.column(spec.column), value: m.binding(id, spec.column))
                        }
                    }
                }
            }
            .padding(12)
        }
        .frame(maxHeight: 360)
    }

    private func copyGo(_ m: WaypointPathModel, _ id: UUID) {
        guard let p = m.points.first(where: { $0.id == id }) else { return }
        let pos = m.position(p)
        let cmd = String(format: ".go xyz %.2f %.2f %.2f %d", pos.x, pos.y, pos.z, Int(context.map))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        app.show(.info, "Copied \(cmd)")
    }

    // MARK: Save

    private func save(_ m: WaypointPathModel) async {
        saving = true; defer { saving = false }
        if await m.save(app: app, spawnGUID: context.spawnGUID) {
            onSaved(m.pathID)
            dismiss()
        }
    }
}

// MARK: - Canvas

struct PathCanvas: View {
    @Environment(AppModel.self) private var app
    let model: WaypointPathModel
    let context: PathContext
    let map: Int64
    @Binding var selection: UUID?

    @State private var viewport: MapViewport?
    @State private var dragging: UUID?
    @State private var frozen: MapViewport?
    @State private var panStart: MapViewport?

    /// Height for a point at x,y: terrain if it's plausibly the same floor as `near`, else `near`.
    static func snappedZ(app: AppModel, map: Int64, x: Double, y: Double, near: Double) -> Double {
        guard let g = app.groundZ(map: map, x: x, y: y) else { return near }
        // Inside buildings (WMOs such as Ironforge) the terrain is far away — keep the current height.
        return abs(g - near) <= 12 ? (g * 100).rounded() / 100 : near
    }

    private var fitted: MapViewport {
        MapViewport.fit(model.points.map { (model.position($0).x, model.position($0).y) } + context.markers.map { ($0.x, $0.y) })
    }

    var body: some View {
        GeometryReader { geo in
            let vp = frozen ?? viewport ?? fitted
            let _ = app.tiles.revision
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in draw(ctx, size, vp) }
                    .background(LinearGradient(colors: [Color(red: 0.12, green: 0.16, blue: 0.13), Color(red: 0.08, green: 0.1, blue: 0.09)], startPoint: .top, endPoint: .bottom))
                    .gesture(dragGesture(geo.size, vp))
                    .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { e in addAt(e.location, geo.size, vp) })
                    .gesture(MagnifyGesture()
                        .onChanged { v in if panStart == nil { panStart = vp }; viewport = panStart!.zoomed(1 / v.magnification) }
                        .onEnded { _ in panStart = nil })
                legend
                MapControls(map: map, onZoom: { viewport = vp.zoomed($0) }, onFit: { viewport = nil })
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
            }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("N", systemImage: "location.north.fill").font(.caption.weight(.bold))
            Text("Drag points to move · double-click to add · drag map to pan").font(.caption2)
            if app.terrain != nil { Label("Z follows terrain outdoors", systemImage: "mountain.2.fill").font(.caption2) }
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(8)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
        .padding(10)
        .allowsHitTesting(false)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ vp: MapViewport) {
        let hasTiles = MapLayer.drawTiles(ctx, size, vp, map: map, cache: app.tiles)
        MapLayer.drawGrid(ctx, size, vp, faint: hasTiles)

        // Spawn markers
        for m in context.markers {
            let p = vp.toScreen(m.x, m.y, in: size)
            let r: CGFloat = m.isPrimary ? 8 : 5
            let diamond = Path { d in
                d.move(to: CGPoint(x: p.x, y: p.y - r)); d.addLine(to: CGPoint(x: p.x + r, y: p.y))
                d.addLine(to: CGPoint(x: p.x, y: p.y + r)); d.addLine(to: CGPoint(x: p.x - r, y: p.y)); d.closeSubpath()
            }
            ctx.fill(diamond, with: .color(m.isPrimary ? .orange : .orange.opacity(0.55)))
            ctx.stroke(diamond, with: .color(.black.opacity(0.6)), lineWidth: 1)
            if m.isPrimary || context.markers.count < 8 {
                ctx.draw(Text(m.label).font(.caption2.weight(.semibold)).foregroundStyle(.orange), at: CGPoint(x: p.x, y: p.y + r + 9))
            }
        }

        let pts = model.points.map { (row: $0, p: vp.toScreen(model.position($0).x, model.position($0).y, in: size)) }
        guard !pts.isEmpty else {
            ctx.draw(Text("No points yet — double-click to add one").foregroundStyle(.white.opacity(0.8)), at: CGPoint(x: size.width / 2, y: size.height / 2))
            return
        }
        if pts.count > 2 && model.table == .waypointData {
            var loop = Path(); loop.move(to: pts.last!.p); loop.addLine(to: pts.first!.p)
            ctx.stroke(loop, with: .color(.green.opacity(0.5)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
        }
        var line = Path()
        line.move(to: pts[0].p)
        for q in pts.dropFirst() { line.addLine(to: q.p) }
        ctx.stroke(line, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        ctx.stroke(line, with: .color(Color(red: 0.35, green: 1, blue: 0.45)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

        for (a, b) in zip(pts, pts.dropFirst()) {
            let mid = CGPoint(x: (a.p.x + b.p.x) / 2, y: (a.p.y + b.p.y) / 2)
            let ang = atan2(b.p.y - a.p.y, b.p.x - a.p.x)
            guard hypot(b.p.x - a.p.x, b.p.y - a.p.y) > 30 else { continue }
            var arrow = Path()
            arrow.move(to: CGPoint(x: mid.x + 7 * cos(ang), y: mid.y + 7 * sin(ang)))
            arrow.addLine(to: CGPoint(x: mid.x + 7 * cos(ang + 2.5), y: mid.y + 7 * sin(ang + 2.5)))
            arrow.addLine(to: CGPoint(x: mid.x + 7 * cos(ang - 2.5), y: mid.y + 7 * sin(ang - 2.5)))
            arrow.closeSubpath()
            ctx.fill(arrow, with: .color(Color(red: 0.35, green: 1, blue: 0.45)))
        }

        for (i, q) in pts.enumerated() {
            let selected = q.row.id == selection
            let r: CGFloat = selected ? 13 : 10
            let circle = Path(ellipseIn: CGRect(x: q.p.x - r, y: q.p.y - r, width: r * 2, height: r * 2))
            ctx.fill(circle, with: .color(i == 0 ? Color(red: 0.2, green: 0.75, blue: 0.35) : Color(red: 0.1, green: 0.45, blue: 0.22)))
            ctx.stroke(circle, with: .color(selected ? .white : .white.opacity(0.6)), lineWidth: selected ? 2.5 : 1.2)
            if (q.row.values["delay"]?.int ?? 0) > 0 {
                let ring = Path(ellipseIn: CGRect(x: q.p.x - r - 4, y: q.p.y - r - 4, width: (r + 4) * 2, height: (r + 4) * 2))
                ctx.stroke(ring, with: .color(.yellow.opacity(0.9)), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
            }
            ctx.draw(Text("\(i + 1)").font(.system(size: selected ? 11 : 10, weight: .bold)).foregroundStyle(.white), at: q.p)
            if let ov = q.row.values["orientation"], !ov.isNull, let o = ov.double, o != 0 {
                let dir = CGPoint(x: -sin(o), y: -cos(o))
                var tick = Path()
                tick.move(to: CGPoint(x: q.p.x + dir.x * r, y: q.p.y + dir.y * r))
                tick.addLine(to: CGPoint(x: q.p.x + dir.x * (r + 9), y: q.p.y + dir.y * (r + 9)))
                ctx.stroke(tick, with: .color(.white.opacity(0.9)), lineWidth: 2)
            }
        }
    }

    private func nearest(_ p: CGPoint, _ size: CGSize, _ vp: MapViewport) -> UUID? {
        var best: (UUID, CGFloat)?
        for r in model.points {
            let s = vp.toScreen(model.position(r).x, model.position(r).y, in: size)
            let d = hypot(s.x - p.x, s.y - p.y)
            if d < 16 && (best == nil || d < best!.1) { best = (r.id, d) }
        }
        return best?.0
    }

    private func dragGesture(_ size: CGSize, _ vp: MapViewport) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragging == nil && frozen == nil && panStart == nil {
                    if let hit = nearest(v.startLocation, size, vp) {
                        frozen = vp; dragging = hit; selection = hit
                    } else {
                        panStart = vp
                    }
                }
                if let id = dragging, let f = frozen, hypot(v.translation.width, v.translation.height) > 2 {
                    let w = f.toWorld(v.location, in: size)
                    model.move(id, toX: w.x, y: w.y)
                } else if let start = panStart {
                    let s = start.scale(size)
                    viewport = MapViewport(centerX: start.centerX + v.translation.height / s, centerY: start.centerY + v.translation.width / s, span: start.span)
                }
            }
            .onEnded { v in
                if let id = dragging, let p = model.points.first(where: { $0.id == id }) {
                    // Follow the ground after a drag (outdoors only)
                    let pos = model.position(p)
                    model.binding(id, "position_z").wrappedValue = .double(Self.snappedZ(app: app, map: map, x: pos.x, y: pos.y, near: pos.z))
                } else if panStart != nil, hypot(v.translation.width, v.translation.height) < 3 {
                    selection = nearest(v.location, size, vp)
                }
                if frozen != nil, viewport == nil { viewport = frozen }
                dragging = nil
                frozen = nil
                panStart = nil
            }
    }

    private func addAt(_ p: CGPoint, _ size: CGSize, _ vp: MapViewport) {
        guard nearest(p, size, vp) == nil else { return }
        let w = vp.toWorld(p, in: size)
        let nearZ = model.points.min { a, b in
            hypot(model.position(a).x - w.x, model.position(a).y - w.y) < hypot(model.position(b).x - w.x, model.position(b).y - w.y)
        }.map { model.position($0).z }
        let x = (w.x * 100).rounded() / 100, y = (w.y * 100).rounded() / 100
        let z: Double
        if let nearZ { z = Self.snappedZ(app: app, map: map, x: x, y: y, near: nearZ) }
        else { z = app.groundZ(map: map, x: x, y: y) ?? 0 }
        if viewport == nil { viewport = vp }   // don't re-fit while sketching
        selection = model.add(x: x, y: y, z: z, after: selection)
    }
}

// MARK: - .gps paste

struct GPSPasteSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onAdd: (WorldLocation) -> Void
    @State private var text = ""
    var body: some View {
        let loc = WorldLocation.parseGPS(text)
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Point from .gps").font(.title3.weight(.semibold))
            Text("Stand where the creature should walk, type **.gps** in game, and paste the output.").font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $text).font(.system(.callout, design: .monospaced))
                .frame(height: 150)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            HStack {
                Button("Paste") { text = NSPasteboard.general.string(forType: .string) ?? "" }
                if let loc { Text(String(format: "%.2f, %.2f, %.2f", loc.x, loc.y, loc.z)).font(.callout.monospacedDigit()).foregroundStyle(.green) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Point") { if let loc { onAdd(loc); dismiss() } }.keyboardShortcut(.defaultAction).disabled(loc == nil)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}


// MARK: - 3D path view

/// The path in the 3D world: numbered points on the real ground (or a building floor), joined by lines.
struct PathWorld3D: View {
    let model: WaypointPathModel
    let context: PathContext
    let map: Int64
    @Binding var selection: UUID?
    @State private var world: World3DModel?
    @State private var addTool = true

    var body: some View {
        VStack(spacing: 0) {
            if let world {
                HStack(spacing: 10) {
                    Picker("", selection: $addTool) { Text("Click adds a point").tag(true); Text("Click moves selected").tag(false) }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    World3DLayerControls(model: world).controlSize(.small)
                }
                .padding(8)
                World3DContainer(model: world, hint: (addTool ? "Click to add a point after the selected one" : "Click to move the selected point") + "  ·  click a point to select it  ·  drag to orbit  ·  ⌥-drag to pan")
            }
        }
        .task(id: map) {
            let start: (x: Double, y: Double, z: Double) = model.points.first.map(model.position) ?? context.markers.first.map { (x: $0.x, y: $0.y, z: 0.0) } ?? (x: 0, y: 0, z: 0)
            let w = World3DModel(map: map, center: SIMD3(start.x, start.y, start.z))
            w.connectPoints = true
            w.onMarker = { id in selection = id }
            w.onGround = { x, y, z in clicked(x, y, z) }
            world = w
            sync()
        }
        .onChange(of: signature) { sync() }
        .onChange(of: selection) { world?.selected = selection }
    }

    /// Changes whenever points move, appear, disappear or are reordered.
    private var signature: String {
        model.points.map { r in
            let p = model.position(r)
            return "\(r.id)|\(p.x)|\(p.y)|\(p.z)|\(r.values["orientation"]?.double ?? 0)"
        }.joined(separator: ";")
    }

    private func sync() {
        guard let world else { return }
        world.markers = model.points.enumerated().map { i, r in
            let p = model.position(r)
            return WorldMarker(id: r.id, x: p.x, y: p.y, z: p.z, o: r.values["orientation"]?.double ?? 0, style: .pathPoint(number: i + 1))
        }
        world.selected = selection
    }

    private func clicked(_ x: Double, _ y: Double, _ z: Double) {
        func r(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        if addTool || selection == nil {
            selection = model.add(x: r(x), y: r(y), z: r(z), after: selection)
        } else if let id = selection {
            model.binding(id, "position_x").wrappedValue = .double(r(x))
            model.binding(id, "position_y").wrappedValue = .double(r(y))
            model.binding(id, "position_z").wrappedValue = .double(r(z))
        }
        if let world, world.isFarFromCenter(x, y) { world.recenter(x, y, z) }
    }
}
