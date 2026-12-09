import SwiftUI
import SceneKit

/// Interactive SceneKit view: drag to orbit, scroll / pinch to zoom. Plays an animation when given one.
struct SceneView3D: NSViewRepresentable {
    let mesh: ModelMesh
    var sequence: Skeleton.Sequence? = nil
    var playing = true

    func makeNSView(context: Context) -> SCNView {
        let v = SCNView()
        v.allowsCameraControl = true
        v.antialiasingMode = .multisampling4X
        v.backgroundColor = .clear
        v.defaultCameraController.interactionMode = .orbitTurntable
        v.defaultCameraController.inertiaEnabled = true
        v.delegate = context.coordinator
        configure(v, context.coordinator)
        return v
    }

    func updateNSView(_ v: SCNView, context: Context) {
        let c = context.coordinator
        if c.key != key { configure(v, c) }
        c.update(sequence: sequence, playing: playing)
        v.rendersContinuously = sequence != nil && playing
        v.isPlaying = sequence != nil && playing
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private var key: String { "\(mesh.name)|\(mesh.positions.count)|\(mesh.scale)|\(mesh.batches.count)" }

    private func configure(_ v: SCNView, _ c: Coordinator) {
        c.key = key
        let (scene, cam) = ModelScene.scene(mesh)
        scene.background.contents = NSColor.clear
        // SceneKit may be drawing the previous scene on its render thread right now
        SCNTransaction.lock()
        v.scene = scene
        v.pointOfView = cam
        SCNTransaction.unlock()
        let center = (mesh.boundsMax + mesh.boundsMin) / 2 * mesh.scale
        v.defaultCameraController.target = SCNVector3(center.x, center.y, center.z)
        c.attach(node: scene.rootNode.childNode(withName: "model", recursively: false), skeleton: mesh.skeleton)
    }

    /// Skins the mesh on SceneKit's render thread (~30 fps) and swaps in the new vertex data.
    final class Coordinator: NSObject, SCNSceneRendererDelegate {
        var key = ""
        private let lock = NSLock()
        private var node: SCNNode?
        private var skeleton: Skeleton?
        private var elements: [SCNGeometryElement] = []
        private var materials: [SCNMaterial] = []
        private var uvs: SCNGeometrySource?
        private var sequence: Skeleton.Sequence?
        private var playing = true
        private var clock: Double = 0          // animation time in ms
        private var lastRender: TimeInterval?
        private var lastSkin: TimeInterval = 0
        private var dirty = true

        func attach(node: SCNNode?, skeleton: Skeleton?) {
            // Read the geometry BEFORE taking our lock: these calls take SceneKit's scene lock,
            // which the render thread holds while it waits for our lock in renderer(_:updateAtTime:).
            // Taking them in the other order deadlocks the main thread.
            let els = node?.geometry?.elements ?? []
            let mats = node?.geometry?.materials ?? []
            let tex = node?.geometry?.sources(for: .texcoord).first
            lock.lock(); defer { lock.unlock() }
            self.node = node
            self.skeleton = skeleton
            elements = els
            materials = mats
            uvs = tex
            clock = 0; lastRender = nil; dirty = true
        }

        func update(sequence: Skeleton.Sequence?, playing: Bool) {
            lock.lock(); defer { lock.unlock() }
            if sequence?.index != self.sequence?.index { clock = 0; dirty = true }
            self.sequence = sequence
            self.playing = playing
            dirty = true
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            lock.lock()
            guard let node, let skeleton, let seq = sequence, let uvs else { lock.unlock(); return }
            if playing, let last = lastRender { clock += (time - last) * 1000 }
            lastRender = time
            let needs = dirty || (playing && time - lastSkin >= 1.0 / 30)
            let t = clock, els = elements, mats = materials
            dirty = false
            lock.unlock()
            guard needs else { return }
            lastSkin = time
            let (p, n) = skeleton.skin(skeleton.pose(seq, timeMs: t))
            let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: p.map { SCNVector3($0.x, $0.y, $0.z) }),
                                            SCNGeometrySource(normals: n.map { SCNVector3($0.x, $0.y, $0.z) }), uvs],
                                  elements: els)
            geo.materials = mats
            node.geometry = geo
        }
    }
}

/// Loads and shows the 3D model for a display ID, with a selector when there are several.
struct ModelPreviewCard: View {
    @Environment(AppModel.self) private var app
    let kind: ModelLibrary.Kind
    let displayIDs: [Int64]
    var height: CGFloat = 300
    /// item_template entries held by the creature: main hand, off hand, ranged (0 = none).
    var equipItemIDs: [Int64] = []

    @State private var index = 0
    @State private var mesh: ModelMesh?
    @State private var sequence: Skeleton.Sequence?
    @State private var playing = true
    @State private var error: String?
    @State private var loading = false

    private var displayID: Int64 { displayIDs.indices.contains(index) ? displayIDs[index] : 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(RadialGradient(colors: [Color(red: 0.2, green: 0.22, blue: 0.28), Color(red: 0.08, green: 0.09, blue: 0.12)],
                                         center: .center, startRadius: 10, endRadius: 260))
                if app.models == nil {
                    placeholder("cube.transparent", "Add your WoW client in Settings → Client Data to see 3D models")
                } else if displayID == 0 {
                    placeholder("cube.transparent", "No display ID set")
                } else if let error {
                    placeholder("exclamationmark.triangle", error)
                } else if let mesh {
                    SceneView3D(mesh: mesh, sequence: sequence, playing: playing)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else if loading {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: height)
            .environment(\.colorScheme, .dark)
            HStack(spacing: 6) {
                if displayIDs.count > 1 {
                    Button { index = (index - 1 + displayIDs.count) % displayIDs.count } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.borderless)
                    Text("Model \(index + 1) of \(displayIDs.count)").font(.caption)
                    Button { index = (index + 1) % displayIDs.count } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(.borderless)
                }
                Text(verbatim: displayID == 0 ? "" : "Display \(displayID)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if let mesh { Text(mesh.name).font(.caption).foregroundStyle(.tertiary).lineLimit(1).help(mesh.notes.joined(separator: "\n")) }
            }
            if let sk = mesh?.skeleton, !sk.playable.isEmpty {
                HStack(spacing: 6) {
                    Button { playing.toggle() } label: { Image(systemName: playing ? "pause.fill" : "play.fill") }
                        .buttonStyle(.borderless)
                        .disabled(sequence == nil)
                        .help(playing ? "Pause" : "Play")
                    Picker("", selection: Binding(get: { sequence?.index ?? -1 },
                                                  set: { i in sequence = sk.playable.first { $0.index == i } })) {
                        Text("No animation (bind pose)").tag(-1)
                        Divider()
                        ForEach(Self.sorted(sk.playable)) { s in Text(s.label).tag(s.index) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
            }
            if let note = mesh?.notes.first {
                Text(note).font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: "\(kind)-\(displayID)-\(app.models != nil)-\(equipItemIDs)") { await load() }
        .onChange(of: displayIDs) { index = 0 }
    }

    /// Common animations first (Stand, Walk, Run, attacks, emotes …), then the rest alphabetically.
    static func sorted(_ list: [Skeleton.Sequence]) -> [Skeleton.Sequence] {
        let preferred = [0, 4, 5, 26, 17, 18, 16, 1, 60, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78]
        return list.sorted { a, b in
            let ia = preferred.firstIndex(of: a.id) ?? Int.max, ib = preferred.firstIndex(of: b.id) ?? Int.max
            return ia != ib ? ia < ib : a.label < b.label
        }
    }

    private func placeholder(_ icon: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.title).foregroundStyle(.secondary)
            Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 16)
        }
    }

    /// Looks up display IDs and slots of the held items.
    private func resolveEquipment() async -> [EquipItem] {
        guard let db = app.db, equipItemIDs.contains(where: { $0 > 0 }) else { return [] }
        let ids = equipItemIDs.filter { $0 > 0 }.map(String.init).joined(separator: ",")
        guard let r = try? await db.query("SELECT entry, displayid, InventoryType FROM item_template WHERE entry IN (\(ids))") else { return [] }
        var byEntry: [Int64: (Int64, Int64)] = [:]
        for row in r.rows { if let e = row[0].int { byEntry[e] = (row[1].int ?? 0, row[2].int ?? 0) } }
        let slots: [EquipItem.Slot] = [.mainHand, .offHand, .ranged]
        return equipItemIDs.enumerated().compactMap { i, entry in
            guard i < 3, entry > 0, let d = byEntry[entry] else { return nil }
            return EquipItem(displayID: d.0, inventoryType: d.1, slot: slots[i])
        }
    }

    private func load() async {
        guard let lib = app.models, displayID > 0 else { mesh = nil; return }
        loading = true; error = nil
        defer { loading = false }
        let k = kind, id = displayID
        let equip = await resolveEquipment()
        let result: Result<ModelMesh, Error> = await Task.detached(priority: .userInitiated) {
            Result { try lib.mesh(kind: k, displayID: id, equipment: equip) }
        }.value
        switch result {
        case .success(let m):
            // Keep the chosen animation when switching models if it exists, otherwise start with Stand.
            let wanted = sequence?.id ?? 0
            sequence = m.skeleton?.playable.first { $0.id == wanted } ?? m.skeleton?.playable.first { $0.id == 0 }
            mesh = m
        case .failure(let e): mesh = nil; sequence = nil; error = e.localizedDescription
        }
    }
}


/// Armor shown on a mannequin, with a race / gender picker that is remembered.
struct ArmorPreviewCard: View {
    let inventoryType: Int64
    let displayID: Int64
    @AppStorage("mannequin.race") private var race = 1
    @AppStorage("mannequin.sex") private var sex = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("", selection: $race) {
                    ForEach(ModelLibrary.races, id: \.id) { Text($0.name).tag(Int($0.id)) }
                }
                .labelsHidden().frame(minWidth: 90, maxWidth: .infinity)
                Picker("", selection: $sex) {
                    Text("Male").tag(0); Text("Female").tag(1)
                }
                .pickerStyle(.segmented).labelsHidden().frame(minWidth: 110, maxWidth: .infinity)
                Spacer()
            }
            ModelPreviewCard(kind: .armor(inventoryType: inventoryType, race: UInt32(race), sex: UInt32(sex)), displayIDs: [displayID], height: 320)
        }
    }
}

// MARK: - Thumbnails

/// Small rendered pictures of models (cached), used where WoW has no icon — e.g. game objects.
actor ModelThumbnails {
    static let shared = ModelThumbnails()
    private var cache: [String: NSImage] = [:]
    private var failed: Set<String> = []

    func image(_ lib: ModelLibrary, kind: ModelLibrary.Kind, displayID: Int64, key: String) async -> NSImage? {
        if let i = cache[key] { return i }
        if failed.contains(key) { return nil }
        // Model data in the background; the SceneKit render on the main thread (SceneKit off the main thread crashes)
        let mesh = await Task.detached(priority: .utility) { () -> ModelMesh? in
            guard let m = try? lib.mesh(kind: kind, displayID: displayID), !m.positions.isEmpty else { return nil }
            return m
        }.value
        let img = await MainActor.run { mesh.flatMap { ModelScene.snapshot($0, size: CGSize(width: 128, height: 128)) } }
        if let img { cache[key] = img } else { failed.insert(key) }
        return img
    }
}

/// A rendered model picture in an icon slot, with a fallback while it renders or when there is no model.
struct ModelThumbnail<Fallback: View>: View {
    @Environment(AppModel.self) private var envApp: AppModel?
    let kind: ModelLibrary.Kind
    let kindKey: String
    let displayID: Int64
    var size: CGFloat = 46
    @ViewBuilder let fallback: () -> Fallback
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image { WowIconSlot(image: image, symbol: "cube.fill", tint: .teal, size: size) }
            else if failed { WowIconSlot(image: nil, symbol: "questionmark.square.dashed", tint: .secondary, size: size).help("This model isn't in your client") }
            else { fallback() }
        }
        .task(id: "\(kindKey)-\(displayID)-\((envApp ?? AppModel.current)?.models != nil)") {
            image = nil; failed = false
            guard displayID > 0, let lib = (envApp ?? AppModel.current)?.models else { return }
            image = await ModelThumbnails.shared.image(lib, kind: kind, displayID: displayID, key: "\(kindKey)\(displayID)")
            failed = image == nil
        }
    }
}
