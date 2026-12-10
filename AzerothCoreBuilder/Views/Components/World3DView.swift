import SwiftUI
import SceneKit

/// Something drawn on top of the world: a model being placed, or a path point.
struct WorldMarker: Identifiable, Equatable {
    enum Style: Equatable {
        case model(PlacementRequest.Kind, displayID: Int64)
        case pathPoint(number: Int)
        case pin
    }
    let id: UUID
    var x: Double, y: Double, z: Double, o: Double
    var style: Style
}

/// State of a 3D world view (shared between the SceneKit view and the SwiftUI controls around it).
@MainActor
@Observable
final class World3DModel {
    let map: Int64
    /// Point the surroundings are loaded around
    var center: SIMD3<Double>
    var radius: Double = 180
    var layers = WorldSceneBuilder.Layers()
    var status = "Loading…"
    var loading = true
    var reloadToken = 0
    var markers: [WorldMarker] = []
    var selected: UUID?
    /// Draw lines between consecutive path points
    var connectPoints = false
    /// Spawn hidden from the surroundings (the one being moved)
    var exclude: (guid: Int64, kind: PlacementRequest.Kind)?
    /// After the next load, point the camera at the new center instead of keeping where it was
    @ObservationIgnored var refocusOnLoad = false

    @ObservationIgnored var onGround: ((Double, Double, Double) -> Void)?
    @ObservationIgnored var onMarker: ((UUID) -> Void)?
    @ObservationIgnored var cameraWorld: (() -> (x: Double, y: Double)?)?
    @ObservationIgnored var focusOn: ((Double, Double, Double) -> Void)?

    init(map: Int64, center: SIMD3<Double>) {
        self.map = map
        self.center = center
    }

    /// Reload the surroundings around a new point (after placing far from where it started).
    func recenter(_ x: Double, _ y: Double, _ z: Double) {
        center = SIMD3(x, y, z)
        refocusOnLoad = true
        reloadToken += 1
    }

    func isFarFromCenter(_ x: Double, _ y: Double) -> Bool {
        hypot(x - center.x, y - center.y) > radius * 0.65
    }
}

/// Compact version of the layer controls: one menu plus reload (fits narrow windows).
struct World3DLayerMenu: View {
    @Bindable var model: World3DModel
    var body: some View {
        HStack(spacing: 6) {
            Menu {
                Picker("Area", selection: $model.radius) {
                    Text("100 yd").tag(100.0); Text("180 yd").tag(180.0); Text("300 yd").tag(300.0); Text("450 yd").tag(450.0)
                }
                Divider()
                Toggle("Buildings", isOn: $model.layers.buildings)
                Toggle("Props", isOn: $model.layers.doodads)
                Toggle("Spawns", isOn: $model.layers.spawns)
                Toggle("Holiday Decor", isOn: $model.layers.events).disabled(!model.layers.spawns)
            } label: {
                Label("\(Int(model.radius)) yd · Layers", systemImage: "square.3.layers.3d")
            }
            .fixedSize()
            .help("How much of the surroundings to load, and what to show")
            Button { model.reloadToken += 1 } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(WowSecondaryButtonStyle())
                .help("Reload the surroundings")
        }
        .onChange(of: model.radius) { model.reloadToken += 1 }
        .onChange(of: model.layers.buildings) { model.reloadToken += 1 }
        .onChange(of: model.layers.doodads) { model.reloadToken += 1 }
        .onChange(of: model.layers.spawns) { model.reloadToken += 1 }
        .onChange(of: model.layers.events) { model.reloadToken += 1 }
    }
}

/// Header controls: area size, layers and reload.
struct World3DLayerControls: View {
    @Bindable var model: World3DModel
    var body: some View {
        HStack(spacing: 10) {
            Picker("Area", selection: $model.radius) {
                Text("100 yd").tag(100.0); Text("180 yd").tag(180.0); Text("300 yd").tag(300.0); Text("450 yd").tag(450.0)
            }
            .pickerStyle(.segmented).frame(width: 250)
            .help("How much of the surroundings to load")
            Toggle("Buildings", isOn: $model.layers.buildings).toggleStyle(.checkbox)
            Toggle("Props", isOn: $model.layers.doodads).toggleStyle(.checkbox)
            Toggle("Spawns", isOn: $model.layers.spawns).toggleStyle(.checkbox)
            Toggle("Holiday Decor", isOn: $model.layers.events).toggleStyle(.checkbox)
                .disabled(!model.layers.spawns)
                .help("Show spawns that only appear during events (Hallow's End, Winter Veil, Brewfest …)")
            Button { model.reloadToken += 1 } label: { Image(systemName: "arrow.clockwise") }
                .help("Reload the surroundings")
        }
        .onChange(of: model.radius) { model.reloadToken += 1 }
        .onChange(of: model.layers.buildings) { model.reloadToken += 1 }
        .onChange(of: model.layers.doodads) { model.reloadToken += 1 }
        .onChange(of: model.layers.spawns) { model.reloadToken += 1 }
        .onChange(of: model.layers.events) { model.reloadToken += 1 }
    }
}

/// The 3D world with loading overlay and a hint line.
struct World3DContainer: View {
    let model: World3DModel
    var hint = "Click the ground or a floor  ·  drag to orbit  ·  scroll / pinch to zoom  ·  ⌥-drag to pan"
    var body: some View {
        ZStack {
            World3DView(model: model)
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
                    Text(hint).font(.caption).foregroundStyle(Wow.cream.opacity(0.85))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.55)))
                    Spacer()
                }
                .padding(10)
            }
        }
    }
}

struct World3DView: NSViewRepresentable {
    @Environment(AppModel.self) private var app
    let model: World3DModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> SCNView {
        let v = FlySCNView()
        v.allowsCameraControl = true
        v.defaultCameraController.interactionMode = .orbitTurntable
        v.defaultCameraController.inertiaEnabled = true
        v.antialiasingMode = .multisampling4X
        v.backgroundColor = OverlayRenderer.sky
        v.addGestureRecognizer(NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.clicked(_:))))
        context.coordinator.view = v
        context.coordinator.app = app
        // Marker changes and world swaps are applied in SceneKit's per-frame callback, right before drawing
        v.delegate = context.coordinator.overlayRenderer
        v.rendersContinuously = true
        model.cameraWorld = { [weak c = context.coordinator] in c?.cameraWorld() }
        model.focusOn = { [weak c = context.coordinator] x, y, z in c?.focus(x, y, z) }
        return v
    }

    func updateNSView(_ v: SCNView, context: Context) {
        let c = context.coordinator
        // Read what the overlay depends on, so SwiftUI calls us when it changes
        _ = (model.markers, model.selected, model.connectPoints)
        c.updateOverlay()
        if c.loadedToken != model.reloadToken {
            c.loadedToken = model.reloadToken
            c.reload()
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        static let sky = NSColor(calibratedRed: 0.42, green: 0.55, blue: 0.70, alpha: 1)
        static let gold = NSColor(calibratedRed: 1, green: 0.82, blue: 0.1, alpha: 1)
        let model: World3DModel
        weak var view: SCNView?
        weak var app: AppModel?
        var builder: WorldSceneBuilder?
        var camera: SCNNode?
        /// Builds and updates marker nodes on SceneKit's render thread (see OverlayRenderer)
        let overlayRenderer = OverlayRenderer()
        var loadedToken = -1
        private var loadTask: Task<Void, Never>?

        init(model: World3DModel) { self.model = model }

        // MARK: Loading

        func reload() {
            guard let app, let lib = app.models, let mm = app.minimap, let db = app.db else {
                model.status = "Add your WoW client in Settings → Client Data to use the 3D view"
                return
            }
            loadTask?.cancel()
            model.loading = true
            model.status = "Loading…"
            let center = model.center, radius = model.radius, layers = model.layers, map = model.map, exclude = model.exclude
            let builder = WorldSceneBuilder(library: lib, minimap: mm, map: map, center: center)
            loadTask = Task {
                let spawns = layers.spawns ? await World3DData.nearbySpawns(db: db, map: map, center: center, radius: radius,
                                                                            excludeGUID: exclude?.guid ?? 0, excludeKind: exclude?.kind ?? .creature,
                                                                            includeEvents: layers.events) : []
                let model = self.model
                // One world preparation at a time (they share the client readers); outdated requests are skipped
                let ticket = WorldPrepareQueue.newTicket()
                let prepared: WorldSceneBuilder.Prepared? = await withCheckedContinuation { cont in
                    WorldPrepareQueue.queue.async {
                        guard WorldPrepareQueue.isCurrent(ticket) else { cont.resume(returning: nil); return }
                        cont.resume(returning: builder.prepare(radius: radius, layers: layers, spawns: spawns) { text in Task { @MainActor in model.status = text } })
                    }
                }
                guard let prepared else { return }
                guard !Task.isCancelled else { return }
                model.status = "Building the scene…"
                await Task.yield()
                let root = builder.assemble(prepared)   // SceneKit objects only on the main thread
                self.install(root, builder: builder, radius: radius)
            }
        }

        /// The view keeps one scene for its whole life; reloads only exchange the world inside it (on the render
        /// thread, see OverlayRenderer). Swapping whole scenes left SceneKit drawing freed materials.
        private func install(_ root: SCNNode, builder: WorldSceneBuilder, radius: Double) {
            let old = self.builder
            let keep = camera.flatMap { cam in old.map { ($0.worldPoint(cam.worldPosition), cam.orientation) } }
            if let cam = camera, view?.scene != nil {
                overlayRenderer.swapWorld(root, builder: builder, radius: radius)
                cam.camera?.zFar = radius * 3
            } else {
                let s = SCNScene()
                s.background.contents = OverlayRenderer.sky
                s.fogColor = OverlayRenderer.sky
                s.fogStartDistance = CGFloat(radius * 0.7)
                s.fogEndDistance = CGFloat(radius * 1.5)
                let sun = SCNNode(); sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 950
                sun.eulerAngles = SCNVector3(-1.0, 2.5, 0)
                let amb = SCNNode(); amb.light = SCNLight(); amb.light!.type = .ambient; amb.light!.intensity = 520
                s.rootNode.addChildNode(sun); s.rootNode.addChildNode(amb)
                s.rootNode.addChildNode(root)
                let overlay = SCNNode()
                s.rootNode.addChildNode(overlay)
                overlayRenderer.attach(overlay, world: root, builder: builder)
                let cam = SCNNode(); cam.camera = SCNCamera()
                cam.camera!.fieldOfView = 55; cam.camera!.zNear = 0.3; cam.camera!.zFar = radius * 3
                s.rootNode.addChildNode(cam)
                camera = cam
                view?.scene = s
                view?.pointOfView = cam
            }
            // markers are rebuilt with the new builder's models
            made = [:]; linesKey = "-"; linesNode = nil
            self.builder = builder
            updateOverlay()
            if model.refocusOnLoad {
                model.refocusOnLoad = false
                focus(model.center.x, model.center.y, model.center.z)
            } else if let keep, let cam = camera {
                SCNTransaction.lock()
                cam.worldPosition = builder.scenePoint(x: keep.0.x, y: keep.0.y, z: keep.0.z)
                cam.orientation = keep.1
                view?.defaultCameraController.target = builder.scenePoint(x: model.center.x, y: model.center.y, z: model.center.z + 1)
                SCNTransaction.unlock()
            } else {
                focus(model.center.x, model.center.y, model.center.z)
            }
            model.loading = false
        }

        // MARK: Overlay

        /// Marker nodes made here on the main thread, per scene
        private var made: [UUID: (node: SCNNode, style: WorldMarker.Style)] = [:]
        private var linesKey = ""
        private var linesNode: SCNNode?

        /// Creates marker nodes here (main thread) and hands them to the render thread, which puts them into the
        /// scene right before drawing.
        func updateOverlay() {
            guard let builder else { return }
            let ids = Set(model.markers.map(\.id))
            made = made.filter { ids.contains($0.key) }
            for m in model.markers where made[m.id]?.style != m.style {
                made[m.id] = (OverlayRenderer.makeMarker(m, builder), m.style)
            }
            let key = model.connectPoints ? model.markers.map { "\($0.x),\($0.y),\($0.z)" }.joined(separator: ";") : ""
            if key != linesKey {
                linesKey = key
                linesNode = model.connectPoints ? OverlayRenderer.makeLines(model.markers, builder) : nil
            }
            overlayRenderer.set(.init(markers: model.markers, selected: model.selected,
                                      nodes: made.mapValues(\.node), lines: linesNode))
        }

        // MARK: Camera

        /// Camera south of the point looking north (north = away from you, east = right — like the map).
        func focus(_ x: Double, _ y: Double, _ z: Double) {
            guard let cam = camera, let builder else { return }
            SCNTransaction.lock()
            defer { SCNTransaction.unlock() }
            let p = builder.scenePoint(x: x, y: y, z: z)
            cam.position = SCNVector3(p.x, p.y + 14, p.z - 26)
            cam.look(at: SCNVector3(p.x, p.y + 1, p.z))
            view?.defaultCameraController.target = SCNVector3(p.x, p.y + 1, p.z)
        }

        func cameraWorld() -> (x: Double, y: Double)? {
            guard let cam = view?.pointOfView, let builder else { return nil }
            let w = builder.worldPoint(cam.worldPosition)
            return (w.x, w.y)
        }

        // MARK: Clicks

        @objc func clicked(_ g: NSClickGestureRecognizer) {
            guard let v = view, let builder else { return }
            let p = g.location(in: v)
            let hits = v.hitTest(p, options: [.categoryBitMask: WorldSceneBuilder.groundMask | WorldSceneBuilder.ghostMask,
                                              .searchMode: SCNHitTestSearchMode.closest.rawValue])
            guard let hit = hits.first else { return }
            if hit.node.categoryBitMask & WorldSceneBuilder.ghostMask != 0 {
                // the marker's top node carries its ID
                var n: SCNNode? = hit.node
                while let cur = n, cur.name.flatMap(UUID.init(uuidString:)) == nil { n = cur.parent }
                if let name = n?.name, let id = UUID(uuidString: name) { model.onMarker?(id); return }
            }
            let w = builder.worldPoint(hit.worldCoordinates)
            model.onGround?(w.x, w.y, w.z)
        }
    }
}

// MARK: - Database lookups

enum World3DData {
    static func display(db: WorldDatabase, kind: PlacementRequest.Kind, entry: Int64) async -> Int64 {
        if kind == .gameObject {
            return (try? await db.query("SELECT `displayId` FROM `gameobject_template` WHERE `entry` = \(entry)").rows.first?.first?.int) ?? 0
        }
        return await creatureDisplays(db: db, entries: [entry])[entry] ?? 0
    }

    static func creatureDisplays(db: WorldDatabase, entries: [Int64]) async -> [Int64: Int64] {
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

    static func nearbySpawns(db: WorldDatabase, map: Int64, center: SIMD3<Double>, radius: Double,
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


struct OverlayState {
    var markers: [WorldMarker]
    var selected: UUID?
    /// Marker nodes, created on the main thread; the render thread only adds, moves and removes them
    var nodes: [UUID: SCNNode]
    /// Path lines (created on the main thread), nil when not shown
    var lines: SCNNode?
}

/// Owns the marker nodes and changes them only inside SceneKit's per-frame callback, right before drawing.
/// Nodes taken out of the scene (and replaced builders with their models) are kept alive for a while:
/// SceneKit's renderer still refers to them for a few frames, and freeing them at once crashed it.
final class OverlayRenderer: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    static let sky = NSColor(calibratedRed: 0.42, green: 0.55, blue: 0.70, alpha: 1)
    static let gold = NSColor(calibratedRed: 1, green: 0.82, blue: 0.1, alpha: 1)
    private let lock = NSLock()
    private var pending: OverlayState?
    private var pendingRoot: (SCNNode, WorldSceneBuilder)?
    private var pendingWorld: (root: SCNNode, builder: WorldSceneBuilder, radius: Double)?
    private var world: SCNNode?
    /// Removed nodes and replaced builders, released `graveFrames` frames later
    private var graveyard: [(frame: Int, item: AnyObject)] = []
    private var frame = 0
    private static let graveFrames = 120
    private func bury(_ item: AnyObject?) { if let item { graveyard.append((frame, item)) } }
    // render-thread state
    private var overlay: SCNNode?
    private var builder: WorldSceneBuilder?
    private var last: OverlayState?
    private var markerNodes: [UUID: (node: SCNNode, style: WorldMarker.Style)] = [:]
    private var lines: SCNNode?

    func set(_ st: OverlayState) { lock.lock(); pending = st; lock.unlock() }
    /// The first scene: overlay root and world are already in it (not yet on screen).
    func attach(_ root: SCNNode, world: SCNNode, builder: WorldSceneBuilder) {
        lock.lock(); pendingRoot = (root, builder); self.world = world; lock.unlock()
    }

    /// A reloaded world: exchanged right before the next frame.
    func swapWorld(_ root: SCNNode, builder: WorldSceneBuilder, radius: Double) {
        lock.lock(); pendingWorld = (root, builder, radius); lock.unlock()
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        lock.lock()
        let root = pendingRoot, st = pending, newWorld = pendingWorld
        pendingRoot = nil; pending = nil; pendingWorld = nil
        let oldWorld = world
        if newWorld != nil { world = newWorld?.root }
        lock.unlock()
        frame += 1
        if let first = graveyard.first, frame - first.frame > Self.graveFrames {
            graveyard.removeAll { frame - $0.frame > Self.graveFrames }
        }
        if let nw = newWorld, let parent = oldWorld?.parent ?? overlay?.parent {
            oldWorld?.removeFromParentNode()
            bury(oldWorld); bury(builder)
            parent.addChildNode(nw.root)
            builder = nw.builder
            renderer.scene?.fogStartDistance = CGFloat(nw.radius * 0.7)
            renderer.scene?.fogEndDistance = CGFloat(nw.radius * 1.5)
        }
        if let root {
            bury(builder); bury(overlay); markerNodes.values.forEach { bury($0.node) }; bury(lines)
            overlay = root.0; builder = root.1
            markerNodes = [:]; lines = nil
        }
        if let st { last = st }   // kept until a scene is there to show it
        guard let builder, let overlay, let state = last, st != nil || root != nil || newWorld != nil else { return }
        apply(state, builder, overlay)
    }


        private func apply(_ st: OverlayState, _ builder: WorldSceneBuilder, _ overlay: SCNNode) {
            let ids = Set(st.markers.map(\.id))
            for (id, entry) in markerNodes where !ids.contains(id) { entry.node.removeFromParentNode(); bury(entry.node); markerNodes[id] = nil }
            for m in st.markers {
                guard let made = st.nodes[m.id] else { continue }
                if markerNodes[m.id]?.node !== made {
                    markerNodes[m.id]?.node.removeFromParentNode(); bury(markerNodes[m.id]?.node)
                    overlay.addChildNode(made)
                    markerNodes[m.id] = (made, m.style)
                }
                let n = made
                n.position = builder.scenePoint(x: m.x, y: m.y, z: m.z)
                n.eulerAngles.y = CGFloat(m.o)
                let selected = m.id == st.selected
                n.childNode(withName: "highlight", recursively: true)?.isHidden = !selected
            }
            // Lines between consecutive points
            if lines !== st.lines {
                lines?.removeFromParentNode(); bury(lines)
                if let l = st.lines { overlay.addChildNode(l) }
                lines = st.lines
            }
        }

        /// Builds a marker node (main thread).
        static func makeMarker(_ m: WorldMarker, _ builder: WorldSceneBuilder) -> SCNNode {
            let g = SCNNode()
            switch m.style {
            case .model(let kind, let display):
                if let model = builder.spawnNode(.init(kind: kind == .creature ? .creature : .gameObject, displayID: display,
                                                       x: builder.center.x, y: builder.center.y, z: builder.center.z, orientation: 0),
                                                 mask: WorldSceneBuilder.ghostMask) {
                    model.position = SCNVector3(0, 0, 0); model.eulerAngles = SCNVector3(0, 0, 0)
                    g.addChildNode(model)
                } else {
                    let c = SCNCylinder(radius: 0.4, height: 2); c.firstMaterial?.diffuse.contents = Self.gold
                    let n = SCNNode(geometry: c); n.position.y = 1; g.addChildNode(n)
                }
                let (bmin, bmax) = g.boundingBox
                let r = max(0.8, Double(max(bmax.x - bmin.x, bmax.z - bmin.z)) * 0.6)
                g.addChildNode(Self.ring(r, color: Self.gold, name: nil))
                g.addChildNode(Self.ring(r + 0.25, color: .white, name: "highlight"))
                let arrow = SCNCone(topRadius: 0, bottomRadius: 0.18, height: 0.6)
                arrow.firstMaterial?.diffuse.contents = Self.gold; arrow.firstMaterial?.lightingModel = .constant
                let a = SCNNode(geometry: arrow); a.eulerAngles.x = .pi / 2; a.position = SCNVector3(0, 0.1, CGFloat(r + 0.35))
                g.addChildNode(a)
            case .pathPoint(let number):
                let s = SCNSphere(radius: 0.45)
                s.firstMaterial?.diffuse.contents = number == 1 ? NSColor.systemGreen : Self.gold
                s.firstMaterial?.lightingModel = .constant
                let n = SCNNode(geometry: s); n.position.y = 0.45; g.addChildNode(n)
                let pole = SCNCylinder(radius: 0.05, height: 0.45)
                pole.firstMaterial?.diffuse.contents = NSColor.black.withAlphaComponent(0.6)
                let p = SCNNode(geometry: pole); p.position.y = 0.22; g.addChildNode(p)
                let t = SCNText(string: "\(number)", extrusionDepth: 0.02)
                t.font = NSFont.boldSystemFont(ofSize: 1)
                t.firstMaterial?.diffuse.contents = NSColor.white; t.firstMaterial?.lightingModel = .constant
                let tn = SCNNode(geometry: t)
                let (tmin, tmax) = tn.boundingBox
                tn.pivot = SCNMatrix4MakeTranslation((tmax.x - tmin.x) / 2 + tmin.x, 0, 0)
                tn.position.y = 1.1
                tn.constraints = [SCNBillboardConstraint()]
                g.addChildNode(tn)
                let h = SCNSphere(radius: 0.7)
                h.firstMaterial?.diffuse.contents = NSColor.white.withAlphaComponent(0.35); h.firstMaterial?.lightingModel = .constant
                let hn = SCNNode(geometry: h); hn.position.y = 0.45; hn.name = "highlight"; g.addChildNode(hn)
            case .pin:
                let c = SCNCone(topRadius: 0.5, bottomRadius: 0, height: 1.4)
                c.firstMaterial?.diffuse.contents = NSColor.systemOrange; c.firstMaterial?.lightingModel = .constant
                let n = SCNNode(geometry: c); n.position.y = 0.7; g.addChildNode(n)
                g.addChildNode(Self.ring(0.9, color: .white, name: "highlight"))
            }
            g.name = m.id.uuidString
            g.enumerateHierarchy { c, _ in c.categoryBitMask = WorldSceneBuilder.ghostMask }
            return g
        }

        /// Path lines between consecutive points (main thread).
        static func makeLines(_ markers: [WorldMarker], _ builder: WorldSceneBuilder) -> SCNNode? {
            let pts = markers.filter { if case .pathPoint = $0.style { return true }; return false }
            guard pts.count > 1 else { return nil }
            let l = SCNNode()
            for (a, b) in zip(pts, pts.dropFirst()) {
                l.addChildNode(segment(builder.scenePoint(x: a.x, y: a.y, z: a.z + 0.4), builder.scenePoint(x: b.x, y: b.y, z: b.z + 0.4)))
            }
            l.enumerateHierarchy { c, _ in c.categoryBitMask = WorldSceneBuilder.spawnMask }
            return l
        }

        static func ring(_ r: Double, color: NSColor, name: String?) -> SCNNode {
            let t = SCNTorus(ringRadius: CGFloat(r), pipeRadius: 0.06)
            t.firstMaterial?.diffuse.contents = color; t.firstMaterial?.lightingModel = .constant
            let n = SCNNode(geometry: t); n.position.y = 0.05; n.name = name
            return n
        }

        static func segment(_ a: SCNVector3, _ b: SCNVector3) -> SCNNode {
            let d = SCNVector3(b.x - a.x, b.y - a.y, b.z - a.z)
            let len = sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
            let c = SCNCylinder(radius: 0.08, height: len)
            c.firstMaterial?.diffuse.contents = gold; c.firstMaterial?.lightingModel = .constant
            let n = SCNNode(geometry: c)
            n.position = SCNVector3((a.x + b.x) / 2, (a.y + b.y) / 2, (a.z + b.z) / 2)
            n.look(at: b, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 1, 0))
            return n
        }

}


/// Serial queue for world preparation; a newer request makes older waiting ones skip.
enum WorldPrepareQueue {
    static let queue = DispatchQueue(label: "ch.azerothcore.builder.world-prepare", qos: .userInitiated)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var latest = 0

    static func newTicket() -> Int { lock.lock(); defer { lock.unlock() }; latest += 1; return latest }
    static func isCurrent(_ t: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return t == latest }
}


/// SCNView that also flies the camera with the keyboard: W/S forward and back, A/D sideways, R/F up and down,
/// Shift for faster. The orbit point moves along, so dragging afterwards still orbits around what's in front.
final class FlySCNView: SCNView {
    private var held: Set<UInt16> = []
    private var fast = false
    private var timer: Timer?
    private var lastTick = CACurrentMediaTime()
    private static let keys: Set<UInt16> = [13, 0, 1, 2, 15, 3]   // W A S D R F

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Keys work right away, without clicking into the view first
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window, !(w.firstResponder is NSTextView) else { return }
            w.makeFirstResponder(self)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard Self.keys.contains(event.keyCode), event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else {
            super.keyDown(with: event); return
        }
        fast = event.modifierFlags.contains(.shift)
        if held.insert(event.keyCode).inserted, timer == nil {
            lastTick = CACurrentMediaTime()
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    override func keyUp(with event: NSEvent) {
        guard held.remove(event.keyCode) != nil else { super.keyUp(with: event); return }
        if held.isEmpty { stop() }
    }

    override func flagsChanged(with event: NSEvent) {
        fast = event.modifierFlags.contains(.shift)
        super.flagsChanged(with: event)
    }

    override func resignFirstResponder() -> Bool { stop(); return super.resignFirstResponder() }

    private func stop() { held.removeAll(); timer?.invalidate(); timer = nil }

    private func tick() {
        guard let cam = pointOfView, !held.isEmpty else { stop(); return }
        let now = CACurrentMediaTime()
        let dt = min(0.05, now - lastTick); lastTick = now
        // Ground directions from where the camera looks (scene up is +Y)
        let m = cam.presentation.worldTransform
        var fwd = SIMD3<Double>(-Double(m.m31), 0, -Double(m.m33))
        if simd_length(fwd) < 1e-4 { fwd = SIMD3(-Double(m.m21), 0, -Double(m.m23)) }   // looking straight down
        fwd = simd_normalize(fwd)
        let right = SIMD3<Double>(-fwd.z, 0, fwd.x)
        var dir = SIMD3<Double>(0, 0, 0)
        if held.contains(13) { dir += fwd }
        if held.contains(1) { dir -= fwd }
        if held.contains(2) { dir += right }
        if held.contains(0) { dir -= right }
        if held.contains(15) { dir.y += 1 }
        if held.contains(3) { dir.y -= 1 }
        guard simd_length(dir) > 0 else { return }
        let speed = fast ? 60.0 : 18.0   // yards per second
        let d = simd_normalize(dir) * speed * dt
        let delta = SCNVector3(CGFloat(d.x), CGFloat(d.y), CGFloat(d.z))
        SCNTransaction.lock()
        let p = cam.worldPosition
        cam.worldPosition = SCNVector3(p.x + delta.x, p.y + delta.y, p.z + delta.z)
        let t = defaultCameraController.target
        defaultCameraController.target = SCNVector3(t.x + delta.x, t.y + delta.y, t.z + delta.z)
        SCNTransaction.unlock()
    }
}
