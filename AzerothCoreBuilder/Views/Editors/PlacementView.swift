import SwiftUI
import SceneKit

/// What is being placed, and where it starts.
struct PlacementRequest: Identifiable {
    enum Kind { case creature, gameObject }
    let id = UUID()
    var kind: Kind
    var entry: Int64
    var title: String
    var map: Int64
    var x: Double
    var y: Double
    var z: Double
    var o: Double
    /// Spawn GUID being moved (hidden from the surrounding spawns)
    var guid: Int64 = 0
    /// Spawn list row to write back to
    var row: UUID? = nil
}

/// Shared state between the SwiftUI controls and the SceneKit view.
@MainActor
@Observable
final class PlacementModel {
    var x: Double
    var y: Double
    var z: Double
    var o: Double
    var status = "Loading…"
    var loading = true
    var radius: Double = 180
    var layers = WorldSceneBuilder.Layers()
    var reloadToken = 0
    /// Set by the view: camera position in world coordinates (for "Face Camera")
    @ObservationIgnored var cameraWorld: (() -> (x: Double, y: Double)?)?
    @ObservationIgnored var focus: (() -> Void)?

    init(_ r: PlacementRequest) { x = r.x; y = r.y; z = r.z; o = r.o }

    var degrees: Double {
        get { (o * 180 / .pi).truncatingRemainder(dividingBy: 360) }
        set { var v = newValue.truncatingRemainder(dividingBy: 360); if v < 0 { v += 360 }; o = v * .pi / 180 }
    }
    func turn(_ deg: Double) { degrees = degrees + deg }
}

struct PlacementView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: PlacementRequest
    let apply: (_ x: Double, _ y: Double, _ z: Double, _ o: Double) -> Void
    @State private var model: PlacementModel

    init(request: PlacementRequest, apply: @escaping (Double, Double, Double, Double) -> Void) {
        self.request = request
        self.apply = apply
        _model = State(initialValue: PlacementModel(request))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                PlacementSceneView(request: request, model: model)
                if model.loading {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.large)
                        Text(model.status).font(Wow.font(13)).foregroundStyle(Wow.cream)
                    }
                    .padding(24)
                    .modifier(WowFrame(padding: 0))
                }
                VStack {
                    Spacer()
                    HStack {
                        Text("Click the ground or a floor to place  ·  drag to orbit  ·  scroll / pinch to zoom  ·  ⌥-drag to pan")
                            .font(.caption).foregroundStyle(Wow.cream.opacity(0.85))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(.black.opacity(0.55)))
                        Spacer()
                    }
                    .padding(10)
                }
            }
            controls
        }
        .frame(minWidth: 1000, idealWidth: 1280, minHeight: 680, idealHeight: 820)
        .background(WowBackground())
    }

    private var header: some View {
        HStack(spacing: 12) {
            IconTile(symbol: request.kind == .creature ? EntityKind.creature.icon : EntityKind.gameObject.icon,
                     color: request.kind == .creature ? EntityKind.creature.tint : EntityKind.gameObject.tint, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("Place \(request.title)").font(Wow.font(18)).foregroundStyle(Wow.gold)
                Text("\(app.dbcName(.map, request.map) ?? "Map \(request.map)") — terrain, buildings and spawns from your client and database")
                    .font(.caption).foregroundStyle(Wow.muted)
            }
            Spacer()
            Picker("Area", selection: $model.radius) {
                Text("100 yd").tag(100.0); Text("180 yd").tag(180.0); Text("300 yd").tag(300.0); Text("450 yd").tag(450.0)
            }
            .pickerStyle(.segmented).frame(width: 260)
            .help("How much of the surroundings to load")
            Toggle("Buildings", isOn: $model.layers.buildings).toggleStyle(.checkbox)
            Toggle("Props", isOn: $model.layers.doodads).toggleStyle(.checkbox)
            Toggle("Spawns", isOn: $model.layers.spawns).toggleStyle(.checkbox)
            Toggle("Holiday Decor", isOn: $model.layers.events).toggleStyle(.checkbox)
                .disabled(!model.layers.spawns)
                .help("Show spawns that only appear during events (Hallow's End, Winter Veil, Brewfest …)")
            Button { model.reloadToken += 1 } label: { Image(systemName: "arrow.clockwise") }
                .help("Reload the surroundings around the current position")
        }
        .padding(12)
        .onChange(of: model.radius) { model.reloadToken += 1 }
        .onChange(of: model.layers.buildings) { model.reloadToken += 1 }
        .onChange(of: model.layers.doodads) { model.reloadToken += 1 }
        .onChange(of: model.layers.spawns) { model.reloadToken += 1 }
        .onChange(of: model.layers.events) { model.reloadToken += 1 }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("POSITION").font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim)
                Text(String(format: "X %.2f   Y %.2f   Z %.2f", model.x, model.y, model.z))
                    .font(.system(.callout, design: .monospaced)).foregroundStyle(Wow.cream).textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("HEIGHT").font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim)
                HStack(spacing: 4) {
                    Button("−1") { model.z -= 1 }
                    Button("−0.1") { model.z -= 0.1 }.keyboardShortcut(.downArrow, modifiers: [.option])
                    Button("+0.1") { model.z += 0.1 }.keyboardShortcut(.upArrow, modifiers: [.option])
                    Button("+1") { model.z += 1 }
                }
                .controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("FACING  \(Int(model.degrees.rounded()))°  (Q / E)").font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim)
                HStack(spacing: 6) {
                    Button { model.turn(5) } label: { Image(systemName: "arrow.counterclockwise") }.keyboardShortcut("q", modifiers: [])
                    Slider(value: Binding(get: { model.degrees }, set: { model.degrees = $0 }), in: 0...359.9).frame(width: 180)
                    Button { model.turn(-5) } label: { Image(systemName: "arrow.clockwise") }.keyboardShortcut("e", modifiers: [])
                    Button("Face Camera") {
                        if let c = model.cameraWorld?() {
                            var a = atan2(c.y - model.y, c.x - model.x)
                            if a < 0 { a += 2 * .pi }
                            model.o = a
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }
            Spacer()
            Button("Focus") { model.focus?() }.help("Point the camera at the spawn again")
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Apply Position") {
                func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
                apply(r(model.x), r(model.y), r(model.z), r(model.o))
                dismiss()
            }
            .buttonStyle(WowButtonStyle())
            .keyboardShortcut(.defaultAction)
        }
        .padding(12)
        .background(.black.opacity(0.35))
        .overlay(alignment: .top) { Rectangle().fill(Wow.goldDark).frame(height: 1) }
    }
}

// MARK: - SceneKit view

struct PlacementSceneView: NSViewRepresentable {
    @Environment(AppModel.self) private var app
    let request: PlacementRequest
    let model: PlacementModel

    func makeCoordinator() -> Coordinator { Coordinator(request: request, model: model) }

    func makeNSView(context: Context) -> SCNView {
        let v = SCNView()
        v.allowsCameraControl = true
        v.defaultCameraController.interactionMode = .orbitTurntable
        v.defaultCameraController.inertiaEnabled = true
        v.antialiasingMode = .multisampling4X
        v.backgroundColor = NSColor(calibratedRed: 0.42, green: 0.55, blue: 0.70, alpha: 1)
        v.addGestureRecognizer(NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.clicked(_:))))
        context.coordinator.view = v
        context.coordinator.app = app
        model.cameraWorld = { [weak coordinator = context.coordinator] in coordinator?.cameraWorld() }
        model.focus = { [weak coordinator = context.coordinator] in coordinator?.focusCamera() }
        return v
    }

    func updateNSView(_ v: SCNView, context: Context) {
        let c = context.coordinator
        // read the observed values so SwiftUI updates the ghost when they change
        _ = (model.x, model.y, model.z, model.o)
        c.updateGhost()
        if c.loadedToken != model.reloadToken || c.scene == nil {
            c.loadedToken = model.reloadToken
            c.reload()
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        let request: PlacementRequest
        let model: PlacementModel
        weak var view: SCNView?
        weak var app: AppModel?
        var scene: SCNScene?
        var builder: WorldSceneBuilder?
        var ghost: SCNNode?
        var camera: SCNNode?
        var loadedToken = -1
        private var loadTask: Task<Void, Never>?

        init(request: PlacementRequest, model: PlacementModel) {
            self.request = request
            self.model = model
        }

        // MARK: Loading

        func reload() {
            guard let app, let lib = app.models, let mm = app.minimap, let db = app.db else {
                model.status = "Add your WoW client in Settings → Client Data to use the 3D view"
                return
            }
            loadTask?.cancel()
            model.loading = true
            model.status = "Loading…"
            let center = SIMD3(model.x, model.y, model.z)
            let builder = WorldSceneBuilder(library: lib, minimap: mm, map: request.map, center: center)
            let radius = model.radius, layers = model.layers, req = request
            loadTask = Task {
                let spawns = layers.spawns ? await Self.nearbySpawns(db: db, map: req.map, center: center, radius: radius, excludeGUID: req.guid,
                                                                     excludeKind: req.kind, includeEvents: layers.events) : []
                let ghostDisplay = await Self.display(db: db, kind: req.kind, entry: req.entry)
                let model = self.model
                let root = await Task.detached(priority: .userInitiated) {
                    builder.build(radius: radius, layers: layers, spawns: spawns) { text in
                        Task { @MainActor in model.status = text }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.install(root: root, builder: builder, ghostDisplay: ghostDisplay, radius: radius)
            }
        }

        private func install(root: SCNNode, builder: WorldSceneBuilder, ghostDisplay: Int64, radius: Double) {
            let keepCamera = camera.map { (builder.worldPoint($0.worldPosition), $0.orientation) }
            let s = SCNScene()
            s.rootNode.addChildNode(root)
            let sky = NSColor(calibratedRed: 0.42, green: 0.55, blue: 0.70, alpha: 1)
            s.background.contents = sky
            s.fogColor = sky
            s.fogStartDistance = CGFloat(radius * 0.7)
            s.fogEndDistance = CGFloat(radius * 1.5)
            // Sun from the south-east, high; plus soft ambient
            let sun = SCNNode(); sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 950
            sun.eulerAngles = SCNVector3(-1.0, 2.5, 0)
            let amb = SCNNode(); amb.light = SCNLight(); amb.light!.type = .ambient; amb.light!.intensity = 520
            s.rootNode.addChildNode(sun); s.rootNode.addChildNode(amb)
            // Ghost: the thing being placed, with a gold ring
            let g = SCNNode()
            let spawnKind: WorldSceneBuilder.Spawn.Kind = request.kind == .creature ? .creature : .gameObject
            if let m = builder.spawnNode(.init(kind: spawnKind, displayID: ghostDisplay, x: builder.center.x, y: builder.center.y, z: builder.center.z, orientation: 0),
                                         mask: WorldSceneBuilder.ghostMask) {
                m.position = SCNVector3(0, 0, 0)
                g.addChildNode(m)
            } else {
                let box = SCNCylinder(radius: 0.4, height: 2)
                box.firstMaterial?.diffuse.contents = NSColor.systemYellow
                let n = SCNNode(geometry: box); n.position.y = 1; g.addChildNode(n)
            }
            let (bmin, bmax) = g.boundingBox
            let ringRadius = max(0.8, Double(max(bmax.x - bmin.x, bmax.z - bmin.z)) * 0.6)
            let ring = SCNTorus(ringRadius: CGFloat(ringRadius), pipeRadius: 0.06)
            ring.firstMaterial?.diffuse.contents = NSColor(calibratedRed: 1, green: 0.82, blue: 0.1, alpha: 1)
            ring.firstMaterial?.lightingModel = .constant
            let ringNode = SCNNode(geometry: ring); ringNode.position.y = 0.05
            g.addChildNode(ringNode)
            // facing arrow
            let arrow = SCNCone(topRadius: 0, bottomRadius: 0.18, height: 0.6)
            arrow.firstMaterial?.diffuse.contents = NSColor(calibratedRed: 1, green: 0.82, blue: 0.1, alpha: 1)
            arrow.firstMaterial?.lightingModel = .constant
            let arrowNode = SCNNode(geometry: arrow)
            arrowNode.eulerAngles.x = .pi / 2
            arrowNode.position = SCNVector3(0, 0.1, CGFloat(ringRadius + 0.35))
            g.addChildNode(arrowNode)
            g.enumerateHierarchy { n, _ in n.categoryBitMask = WorldSceneBuilder.ghostMask }
            s.rootNode.addChildNode(g)
            // Camera
            let cam = SCNNode(); cam.camera = SCNCamera()
            cam.camera!.fieldOfView = 55
            cam.camera!.zNear = 0.3
            cam.camera!.zFar = radius * 3
            s.rootNode.addChildNode(cam)

            scene = s; self.builder = builder; ghost = g; camera = cam
            view?.scene = s
            view?.pointOfView = cam
            updateGhost()
            if let keep = keepCamera {
                cam.worldPosition = builder.scenePoint(x: keep.0.x, y: keep.0.y, z: keep.0.z)
                cam.orientation = keep.1
                view?.defaultCameraController.target = g.worldPosition
            } else {
                focusCamera()
            }
            model.loading = false
        }

        // MARK: Interaction

        func updateGhost() {
            guard let ghost, let builder else { return }
            ghost.position = builder.scenePoint(x: model.x, y: model.y, z: model.z)
            ghost.eulerAngles.y = CGFloat(model.o)
        }

        /// Camera south of the spawn looking north (north = away from you, east = right — like the map).
        func focusCamera() {
            guard let cam = camera, let ghost else { return }
            let p = ghost.position
            cam.position = SCNVector3(p.x, p.y + 14, p.z - 26)
            cam.look(at: SCNVector3(p.x, p.y + 1, p.z))
            view?.defaultCameraController.target = SCNVector3(p.x, p.y + 1, p.z)
        }

        func cameraWorld() -> (x: Double, y: Double)? {
            guard let cam = view?.pointOfView, let builder else { return nil }
            let w = builder.worldPoint(cam.worldPosition)
            return (w.x, w.y)
        }

        @objc func clicked(_ g: NSClickGestureRecognizer) {
            guard let v = view, let builder else { return }
            let p = g.location(in: v)
            let hits = v.hitTest(p, options: [.categoryBitMask: WorldSceneBuilder.groundMask, .searchMode: SCNHitTestSearchMode.closest.rawValue])
            guard let hit = hits.first else { return }
            let w = builder.worldPoint(hit.worldCoordinates)
            model.x = w.x; model.y = w.y; model.z = w.z
        }

        // MARK: Database

        nonisolated static func display(db: WorldDatabase, kind: PlacementRequest.Kind, entry: Int64) async -> Int64 {
            if kind == .gameObject {
                return (try? await db.query("SELECT `displayId` FROM `gameobject_template` WHERE `entry` = \(entry)").rows.first?.first?.int) ?? 0
            }
            return await creatureDisplays(db: db, entries: [entry])[entry] ?? 0
        }

        nonisolated static func creatureDisplays(db: WorldDatabase, entries: [Int64]) async -> [Int64: Int64] {
            guard !entries.isEmpty else { return [:] }
            let list = entries.map(String.init).joined(separator: ",")
            var out: [Int64: Int64] = [:]
            if let r = try? await db.query("SELECT `CreatureID`, `CreatureDisplayID` FROM `creature_template_model` WHERE `CreatureID` IN (\(list)) ORDER BY `Idx` DESC") {
                for row in r.rows { if let e = row[0].int, let d = row[1].int { out[e] = d } }
            } else if let r = try? await db.query("SELECT `entry`, `modelid1` FROM `creature_template` WHERE `entry` IN (\(list))") {
                for row in r.rows { if let e = row[0].int, let d = row[1].int { out[e] = d } }
            }
            return out
        }

        nonisolated static func nearbySpawns(db: WorldDatabase, map: Int64, center: SIMD3<Double>, radius: Double,
                                             excludeGUID: Int64, excludeKind: PlacementRequest.Kind, includeEvents: Bool = false) async -> [WorldSceneBuilder.Spawn] {
            let box = "s.`map` = \(map) AND s.`position_x` BETWEEN \(center.x - radius) AND \(center.x + radius) AND s.`position_y` BETWEEN \(center.y - radius) AND \(center.y + radius)"
            var out: [WorldSceneBuilder.Spawn] = []
            let ce = SQL.ident(await db.spawnEntryColumn("creature"))
            // Invisible trigger NPCs (flags_extra TRIGGER) and event-only spawns are left out
            let creatureEvents = includeEvents ? "" : " AND s.`guid` NOT IN (SELECT `guid` FROM `game_event_creature`)"
            if let r = try? await db.query("SELECT s.`guid`, s.\(ce), s.`position_x`, s.`position_y`, s.`position_z`, s.`orientation` FROM `creature` s JOIN `creature_template` t ON t.`entry` = s.\(ce) WHERE \(box) AND (t.`flags_extra` & 128) = 0\(creatureEvents) LIMIT 800") {
                let rows = r.rows.filter { !(excludeKind == .creature && $0[0].int == excludeGUID) }
                let displays = await creatureDisplays(db: db, entries: Array(Set(rows.compactMap { $0[1].int })))
                for row in rows {
                    out.append(.init(kind: .creature, displayID: displays[row[1].int ?? 0] ?? 0,
                                     x: row[2].double ?? 0, y: row[3].double ?? 0, z: row[4].double ?? 0, orientation: row[5].double ?? 0))
                }
            }
            let objectEvents = includeEvents ? "" : " AND s.`guid` NOT IN (SELECT `guid` FROM `game_event_gameobject`)"
            if let r = try? await db.query("SELECT s.`guid`, s.`id`, s.`position_x`, s.`position_y`, s.`position_z`, s.`orientation`, s.`rotation0`, s.`rotation1`, s.`rotation2`, s.`rotation3` FROM `gameobject` s WHERE \(box)\(objectEvents) LIMIT 800") {
                let rows = r.rows.filter { !(excludeKind == .gameObject && $0[0].int == excludeGUID) }
                let ids = Array(Set(rows.compactMap { $0[1].int })).map(String.init).joined(separator: ",")
                var displays: [Int64: Int64] = [:]
                if !ids.isEmpty, let d = try? await db.query("SELECT `entry`, `displayId` FROM `gameobject_template` WHERE `entry` IN (\(ids))") {
                    for row in d.rows { if let e = row[0].int { displays[e] = row[1].int ?? 0 } }
                }
                for row in rows {
                    let q = SIMD4(row[6].double ?? 0, row[7].double ?? 0, row[8].double ?? 0, row[9].double ?? 0)
                    out.append(.init(kind: .gameObject, displayID: displays[row[1].int ?? 0] ?? 0,
                                     x: row[2].double ?? 0, y: row[3].double ?? 0, z: row[4].double ?? 0,
                                     orientation: row[5].double ?? 0, rotation: q))
                }
            }
            return out
        }
    }
}
