import SwiftUI
import SceneKit

/// What is being placed, and where it starts.
struct PlacementRequest: Identifiable {
    enum Kind { case creature, gameObject }
    enum Mode { case move, add }
    let id = UUID()
    var kind: Kind
    var mode: Mode = .move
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
    /// Open straight in 3D (skip the map step)
    var startIn3D = false
}

struct PlacedSpot { var x, y, z, o: Double }

/// Places one spawn (move) or several new ones (add) in the 3D world.
struct PlacementView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: PlacementRequest
    let apply: ([PlacedSpot]) -> Void
    /// Size of the sheet (fits the window it opens from)
    var fit: CGSize? = nil
    @State private var world: World3DModel
    @State private var display: Int64 = 0
    /// Add mode: clicking the ground adds (true) or moves the selected one (false)
    @State private var addTool = true
    /// Step 1 is the zone map (rough spot), step 2 the 3D world (exact spot)
    @State private var view2D = true
    /// The 3D world is only loaded once it is first shown
    @State private var visited3D = false
    /// Add mode: rough spot chosen on the map, where the 3D view opens
    @State private var rough: SIMD3<Double>?
    private static let roughID = UUID()

    init(request: PlacementRequest, fit: CGSize? = nil, apply: @escaping ([PlacedSpot]) -> Void) {
        self.request = request
        self.fit = fit
        self.apply = apply
        let w = World3DModel(map: request.map, center: SIMD3(request.x, request.y, request.z))
        if request.mode == .move { w.exclude = (request.guid, request.kind) }
        _world = State(initialValue: w)
        _view2D = State(initialValue: !request.startIn3D)
        _visited3D = State(initialValue: request.startIn3D)
    }

    private var selectedIndex: Int? { world.markers.firstIndex { $0.id == world.selected } }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                // Once loaded, the 3D world stays underneath, so switching back and forth is instant
                if visited3D {
                    World3DContainer(model: world, hint: (request.mode == .add
                        ? (addTool ? "Click to add a spawn  ·  click a ring to select it" : "Click to move the selected spawn")
                        : "Click the ground or a floor to place") + "  ·  WASD to move, R / F up and down, Shift faster  ·  drag to orbit  ·  scroll to zoom")
                }
                if view2D { map2D }
            }
            controls
        }
        .frame(minWidth: 720, idealWidth: fit?.width ?? 1200, maxWidth: fit?.width, minHeight: 520, idealHeight: fit?.height ?? 800, maxHeight: fit?.height)
        .background(WowBackground())
        .task {
            guard let db = app.db else { return }
            display = await World3DData.display(db: db, kind: request.kind, entry: request.entry)
            if request.mode == .move {
                let m = WorldMarker(id: UUID(), x: request.x, y: request.y, z: request.z, o: request.o, style: .model(request.kind, displayID: display))
                world.markers = [m]
                world.selected = m.id
            }
            world.onGround = { x, y, z in groundClicked(x, y, z) }
            world.onMarker = { id in world.selected = id }
        }
    }

    /// Step 1, the zone map: click where it should roughly go (move mode moves the spawn there; add mode marks
    /// where to start), then refine in 3D. Height follows the terrain.
    private var map2D: some View {
        var markers = world.markers.enumerated().map { i, m in
            SpawnMapView.Marker(id: m.id, x: m.x, y: m.y, label: request.mode == .add ? "\(i + 1)" : request.title)
        }
        if request.mode == .add, let r = rough { markers.append(.init(id: Self.roughID, x: r.x, y: r.y, label: "Start here")) }
        return VStack(spacing: 0) {
            SpawnMapView(map: request.map, markers: markers,
                         selection: Binding(get: { rough != nil && request.mode == .add && world.markers.isEmpty ? Self.roughID : world.selected },
                                            set: { if $0 != Self.roughID { world.selected = $0 } }),
                         onMove: { id, x, y in roughClick(id: id, x, y) },
                         onEmptyClick: { x, y in roughClick(id: nil, x, y) },
                         home: (request.x, request.y), span: 500)
            HStack(spacing: 12) {
                Text(request.mode == .add
                     ? "Step 1: click the map where the new spawns should go, roughly. Then refine in 3D and click to add them there."
                     : "Step 1: click the map (or drag the marker) where it should go, roughly. Then refine the exact spot in 3D.")
                    .font(.caption).foregroundStyle(Wow.muted)
                Spacer()
                Button { show3D() } label: { Label("Refine in 3D", systemImage: "cube") }
                    .buttonStyle(WowButtonStyle())
                    .keyboardShortcut("3", modifiers: [.command])
            }
            .padding(.horizontal, 6).padding(.top, 8)
        }
        .padding(8)
        .background(WowBackground())
    }

    /// A click or drag on the map: sets the rough spot (add mode) or moves the spawn there (move mode).
    private func roughClick(id: UUID?, _ x: Double, _ y: Double) {
        if request.mode == .add && (id == nil || id == Self.roughID) {
            let z = PathCanvas.snappedZ(app: app, map: request.map, x: x, y: y, near: rough?.z ?? request.z)
            rough = SIMD3(x, y, z)
            return
        }
        guard let i = id.flatMap({ id in world.markers.firstIndex { $0.id == id } }) ?? selectedIndex else { return }
        world.markers[i].x = x; world.markers[i].y = y
        world.markers[i].z = PathCanvas.snappedZ(app: app, map: request.map, x: x, y: y, near: world.markers[i].z)
    }

    /// Step 2: the 3D world around the rough spot (loaded there, or the camera moved there).
    private func show3D() {
        let target: SIMD3<Double> = selectedIndex.map { SIMD3(world.markers[$0].x, world.markers[$0].y, world.markers[$0].z) }
            ?? rough ?? SIMD3(request.x, request.y, request.z)
        if !visited3D {
            world.center = target
            visited3D = true
        } else if hypot(target.x - world.center.x, target.y - world.center.y) > world.radius * 0.5 {
            world.recenter(target.x, target.y, target.z)
        } else {
            world.focusOn?(target.x, target.y, target.z)
        }
        view2D = false
    }

    private func groundClicked(_ x: Double, _ y: Double, _ z: Double) {
        if request.mode == .add && addTool {
            let o = world.markers.last?.o ?? request.o
            let m = WorldMarker(id: UUID(), x: x, y: y, z: z, o: o, style: .model(request.kind, displayID: display))
            world.markers.append(m)
            world.selected = m.id
        } else if let i = selectedIndex {
            world.markers[i].x = x; world.markers[i].y = y; world.markers[i].z = z
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            IconTile(symbol: request.kind == .creature ? EntityKind.creature.icon : EntityKind.gameObject.icon,
                     color: request.kind == .creature ? EntityKind.creature.tint : EntityKind.gameObject.tint, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(request.mode == .add ? "Add \(request.title)" : "Place \(request.title)").font(Wow.font(18)).foregroundStyle(Wow.gold)
                    .lineLimit(1)
                Text(app.dbcName(.map, request.map) ?? "Map \(request.map)").font(.caption).foregroundStyle(Wow.muted)
            }
            .layoutPriority(-1)
            Spacer(minLength: 8)
            if !view2D { World3DLayerMenu(model: world) }
            Picker("", selection: Binding(get: { view2D }, set: { if $0 { view2D = true } else { show3D() } })) {
                Label("1 · Map", systemImage: "map").tag(true)
                Label("2 · 3D", systemImage: "cube").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Choose the rough spot on the map, then the exact spot in 3D")
        }
        .padding(12)
    }

    private func caption(_ t: String) -> some View {
        Text(t).font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim).lineLimit(1).fixedSize()
    }

    private var controls: some View {
        HStack(alignment: .bottom, spacing: 12) {
            FlowLayout(spacing: 16, lineSpacing: 10) {
                if request.mode == .add && !view2D {
                    VStack(alignment: .leading, spacing: 4) {
                        caption("CLICK TO")
                        Picker("", selection: $addTool) {
                            Text("Add").tag(true); Text("Move Selected").tag(false)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        caption("NEW SPAWNS: \(world.markers.count)")
                        Button("Remove Selected") {
                            if let i = selectedIndex { world.markers.remove(at: i); world.selected = world.markers.last?.id }
                        }
                        .disabled(selectedIndex == nil)
                        .keyboardShortcut(.delete, modifiers: [])
                    }
                }
                if let i = selectedIndex {
                    let m = world.markers[i]
                    VStack(alignment: .leading, spacing: 4) {
                        caption("POSITION")
                        Text(String(format: "X %.2f  Y %.2f  Z %.2f", m.x, m.y, m.z))
                            .font(.system(.callout, design: .monospaced)).foregroundStyle(Wow.cream).textSelection(.enabled)
                            .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        caption("HEIGHT")
                        HStack(spacing: 4) {
                            Button("−1") { world.markers[i].z -= 1 }
                            Button("−0.1") { world.markers[i].z -= 0.1 }.keyboardShortcut(.downArrow, modifiers: [.option])
                            Button("+0.1") { world.markers[i].z += 0.1 }.keyboardShortcut(.upArrow, modifiers: [.option])
                            Button("+1") { world.markers[i].z += 1 }
                        }
                        .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        caption("FACING  \(Int(Self.degrees(m.o).rounded()))°  (Q / E)")
                        HStack(spacing: 6) {
                            Button { turn(i, 5) } label: { Image(systemName: "arrow.counterclockwise") }.keyboardShortcut("q", modifiers: [])
                            Slider(value: Binding(get: { Self.degrees(world.markers[i].o) }, set: { world.markers[i].o = $0 * .pi / 180 }), in: 0...359.9)
                                .frame(width: 130)
                            Button { turn(i, -5) } label: { Image(systemName: "arrow.clockwise") }.keyboardShortcut("e", modifiers: [])
                            if !view2D {
                                Button("Face Camera") {
                                    if let c = world.cameraWorld?() {
                                        var a = atan2(c.y - world.markers[i].y, c.x - world.markers[i].x)
                                        if a < 0 { a += 2 * .pi }
                                        world.markers[i].o = a
                                    }
                                }
                            }
                        }
                        .fixedSize()
                    }
                    if !view2D && world.isFarFromCenter(m.x, m.y) {
                        Button("Load Here") { world.recenter(m.x, m.y, m.z) }
                            .help("You placed near the edge of the loaded area — reload the surroundings around this spot")
                    }
                    TeleportButton(map: request.map, x: m.x, y: m.y, z: m.z, o: m.o)
                }
            }
            .controlSize(.small)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if !view2D {
                    Button("Focus") {
                        if let i = selectedIndex { world.focusOn?(world.markers[i].x, world.markers[i].y, world.markers[i].z) }
                        else { world.focusOn?(world.center.x, world.center.y, world.center.z) }
                    }
                    .help("Point the camera at the selected spawn")
                }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.mode == .add ? "Add \(world.markers.count) Spawn\(world.markers.count == 1 ? "" : "s")" : "Apply Position") {
                    func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
                    apply(world.markers.map { PlacedSpot(x: r($0.x), y: r($0.y), z: r($0.z), o: r($0.o)) })
                    dismiss()
                }
                .buttonStyle(WowButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(world.markers.isEmpty)
            }
            .fixedSize()
        }
        .buttonStyle(WowSecondaryButtonStyle())
        .padding(12)
        .background(.black.opacity(0.35))
        .overlay(alignment: .top) { Rectangle().fill(Wow.goldDark).frame(height: 1) }
    }

    static func degrees(_ o: Double) -> Double {
        var d = (o * 180 / .pi).truncatingRemainder(dividingBy: 360)
        if d < 0 { d += 360 }
        return d
    }

    private func turn(_ i: Int, _ deg: Double) {
        var d = Self.degrees(world.markers[i].o) + deg
        d = d.truncatingRemainder(dividingBy: 360); if d < 0 { d += 360 }
        world.markers[i].o = d * .pi / 180
    }
}
