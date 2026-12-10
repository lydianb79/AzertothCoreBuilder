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
}

struct PlacedSpot { var x, y, z, o: Double }

/// Places one spawn (move) or several new ones (add) in the 3D world.
struct PlacementView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: PlacementRequest
    let apply: ([PlacedSpot]) -> Void
    @State private var world: World3DModel
    @State private var display: Int64 = 0
    /// Add mode: clicking the ground adds (true) or moves the selected one (false)
    @State private var addTool = true
    /// Place on the flat zone map instead of in 3D (remembered)
    @AppStorage("placement.view2D") private var view2D = false

    init(request: PlacementRequest, apply: @escaping ([PlacedSpot]) -> Void) {
        self.request = request
        self.apply = apply
        let w = World3DModel(map: request.map, center: SIMD3(request.x, request.y, request.z))
        if request.mode == .move { w.exclude = (request.guid, request.kind) }
        _world = State(initialValue: w)
    }

    private var selectedIndex: Int? { world.markers.firstIndex { $0.id == world.selected } }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                // The 3D world stays loaded underneath, so switching back is instant
                World3DContainer(model: world, hint: request.mode == .add
                    ? (addTool ? "Click to add a spawn  ·  click a ring to select it" : "Click to move the selected spawn") + "  ·  drag to orbit  ·  scroll to zoom  ·  ⌥-drag to pan"
                    : "Click the ground or a floor to place  ·  drag to orbit  ·  scroll / pinch to zoom  ·  ⌥-drag to pan")
                if view2D { map2D }
            }
            controls
        }
        .frame(minWidth: 1040, idealWidth: 1280, minHeight: 680, idealHeight: 820)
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

    /// The zone map: drag a marker to move it, click empty ground to add (add mode) or move the selection.
    /// Height is taken from the terrain at the new spot.
    private var map2D: some View {
        VStack(spacing: 0) {
            SpawnMapView(map: request.map,
                         markers: world.markers.enumerated().map { i, m in
                             .init(id: m.id, x: m.x, y: m.y, label: request.mode == .add ? "\(i + 1)" : request.title) },
                         selection: Binding(get: { world.selected }, set: { world.selected = $0 }),
                         onMove: { id, x, y in
                             guard let i = world.markers.firstIndex(where: { $0.id == id }) else { return }
                             world.markers[i].x = x; world.markers[i].y = y
                             world.markers[i].z = PathCanvas.snappedZ(app: app, map: request.map, x: x, y: y, near: world.markers[i].z)
                         },
                         onEmptyClick: { x, y in
                             let near = selectedIndex.map { world.markers[$0].z } ?? request.z
                             groundClicked(x, y, PathCanvas.snappedZ(app: app, map: request.map, x: x, y: y, near: near))
                         },
                         home: (request.x, request.y))
            Text(request.mode == .add
                 ? (addTool ? "Click the map to add a spawn  ·  drag a marker to move it  ·  scroll / pinch to zoom" : "Click the map to move the selected spawn  ·  drag a marker to move it")
                 : "Drag the marker or click the map to place  ·  height follows the terrain  ·  use 3D for buildings, caves and bridges")
                .font(.caption).foregroundStyle(Wow.muted).padding(6)
        }
        .padding(8)
        .background(WowBackground())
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
                Text(app.dbcName(.map, request.map) ?? "Map \(request.map)").font(.caption).foregroundStyle(Wow.muted)
            }
            Spacer()
            Picker("", selection: $view2D) {
                Label("3D", systemImage: "cube").tag(false)
                Label("2D Map", systemImage: "map").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Place in the 3D world, or on the flat zone map")
            if !view2D { World3DLayerControls(model: world) }
        }
        .padding(12)
    }

    private var controls: some View {
        HStack(spacing: 16) {
            if request.mode == .add {
                VStack(alignment: .leading, spacing: 4) {
                    Text("CLICK TO").font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    Picker("", selection: $addTool) {
                        Text("Add").tag(true); Text("Move Selected").tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 190)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("NEW SPAWNS: \(world.markers.count)").font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    Button("Remove Selected") {
                        if let i = selectedIndex { world.markers.remove(at: i); world.selected = world.markers.last?.id }
                    }
                    .disabled(selectedIndex == nil)
                    .keyboardShortcut(.delete, modifiers: [])
                    .controlSize(.small)
                }
            }
            if let i = selectedIndex {
                let m = world.markers[i]
                VStack(alignment: .leading, spacing: 4) {
                    Text("POSITION").font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    Text(String(format: "X %.2f  Y %.2f  Z %.2f", m.x, m.y, m.z))
                        .font(.system(.callout, design: .monospaced)).foregroundStyle(Wow.cream).textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("HEIGHT").font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    HStack(spacing: 4) {
                        Button("−1") { world.markers[i].z -= 1 }
                        Button("−0.1") { world.markers[i].z -= 0.1 }.keyboardShortcut(.downArrow, modifiers: [.option])
                        Button("+0.1") { world.markers[i].z += 0.1 }.keyboardShortcut(.upArrow, modifiers: [.option])
                        Button("+1") { world.markers[i].z += 1 }
                    }
                    .controlSize(.small).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("FACING  \(Int(Self.degrees(m.o).rounded()))°  (Q / E)").font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    HStack(spacing: 6) {
                        Button { turn(i, 5) } label: { Image(systemName: "arrow.counterclockwise") }.keyboardShortcut("q", modifiers: [])
                        Slider(value: Binding(get: { Self.degrees(world.markers[i].o) }, set: { world.markers[i].o = $0 * .pi / 180 }), in: 0...359.9)
                            .frame(width: 150)
                        Button { turn(i, -5) } label: { Image(systemName: "arrow.clockwise") }.keyboardShortcut("e", modifiers: [])
                        if !view2D { Button("Face Camera") {
                            if let c = world.cameraWorld?() {
                                var a = atan2(c.y - world.markers[i].y, c.x - world.markers[i].x)
                                if a < 0 { a += 2 * .pi }
                                world.markers[i].o = a
                            }
                        } }
                    }
                    .controlSize(.small).fixedSize()
                }
                if world.isFarFromCenter(m.x, m.y) {
                    Button("Load Here") { world.recenter(m.x, m.y, m.z) }
                        .help("You placed near the edge of the loaded area — reload the surroundings around this spot")
                }
                TeleportButton(map: request.map, x: m.x, y: m.y, z: m.z, o: m.o)
            }
            Spacer()
            Button("Focus") {
                if let i = selectedIndex { world.focusOn?(world.markers[i].x, world.markers[i].y, world.markers[i].z) }
                else { world.focusOn?(world.center.x, world.center.y, world.center.z) }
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
