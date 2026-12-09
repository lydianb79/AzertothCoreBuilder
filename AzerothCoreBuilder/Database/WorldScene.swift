import Foundation
import SceneKit
import AppKit

/// Builds a 3D scene of the world around a point from the client's data: terrain (textured with
/// the minimap), buildings (WMO), doodads (trees, rocks, fences) and the server's spawns.
///
/// Scene coordinates are relative to `center` with the same axis mapping the model previews use:
/// scene = (world Y, world Z, world X) — Y is up, +Z is north, +X is west.
final class WorldSceneBuilder: @unchecked Sendable {
    struct Spawn: Sendable {
        enum Kind: Sendable { case creature, gameObject }
        var kind: Kind
        var displayID: Int64
        var x: Double, y: Double, z: Double
        var orientation: Double
        /// GameObject rotation quaternion (world axes), if set
        var rotation: SIMD4<Double>?
    }

    struct Layers: Sendable {
        var buildings = true
        var doodads = true
        var spawns = true
        /// Holiday decorations and other spawns that only exist during game events
        var events = false
    }

    /// Category masks: what a click can land on, and what is just shown.
    static let groundMask = 1 << 1
    static let spawnMask = 1 << 2
    static let ghostMask = 1 << 3
    /// Water: drawn, but clicks go through it to the ground below
    static let waterMask = 1 << 4

    let library: ModelLibrary
    let minimap: MinimapStore
    let map: Int64
    let center: SIMD3<Double>
    private let directory: String?
    private var meshCache: [String: SCNNode?] = [:]
    private var meshData: [String: ModelMesh?] = [:]
    private let lock = NSLock()

    init(library: ModelLibrary, minimap: MinimapStore, map: Int64, center: SIMD3<Double>) {
        self.library = library
        self.minimap = minimap
        self.map = map
        self.center = center
        directory = minimap.directories[map]
    }

    // MARK: Coordinates

    func scenePoint(x: Double, y: Double, z: Double) -> SCNVector3 {
        SCNVector3(y - center.y, z - center.z, x - center.x)
    }

    func worldPoint(_ p: SCNVector3) -> (x: Double, y: Double, z: Double) {
        (center.x + Double(p.z), center.y + Double(p.x), center.z + Double(p.y))
    }

    // MARK: Build

    /// What `prepare` produces on a background thread: plain data only (no SceneKit objects).
    struct Prepared: @unchecked Sendable {
        var terrain: [TerrainPiece] = []
        var water: [WaterPiece] = []
        var placements: [ADTTile.Placement] = []
        var spawns: [Spawn] = []
    }
    struct TerrainPiece: @unchecked Sendable {
        var positions: [SCNVector3]
        var normals: [SCNVector3]
        var uvs: [CGPoint]
        var indices: [UInt32]
        var base: CGImage?
        var layers: [CGImage?]
        var alpha: CGImage?
        var minimap: CGImage?
    }
    struct WaterPiece: @unchecked Sendable {
        var points: [SCNVector3]
        var type: Int
    }

    /// Reads terrain, buildings, props and models within `radius` yards. Runs on a background thread and creates
    /// no SceneKit objects — SceneKit objects made off the main thread race with SceneKit's own rendering and crash.
    func prepare(radius: Double, layers: Layers, spawns: [Spawn], progress: @escaping @Sendable (String) -> Void) -> Prepared {
        var out = Prepared()
        guard let directory else { return out }
        let T = WorldGrid.tileSize
        // Tiles touching the circle
        var tiles: [(Int, Int)] = []
        let (c0, r0) = WorldGrid.tile(x: center.x + radius, y: center.y + radius)
        let (c1, r1) = WorldGrid.tile(x: center.x - radius, y: center.y - radius)
        for col in min(c0, c1)...max(c0, c1) where (0..<64).contains(col) {
            for row in min(r0, r1)...max(r0, r1) where (0..<64).contains(row) { tiles.append((col, row)) }
        }
        var adts: [(Int, Int, ADTTile)] = []
        for (col, row) in tiles {
            progress("Loading terrain \(col)_\(row)…")
            if let d = library.chain.read(ADTTile.path(directory: directory, col: col, row: row)), let t = ADTTile.parse(d) {
                adts.append((col, row, t))
            }
        }
        for (col, row, t) in adts {
            let (pieces, water) = terrainData(t, col: col, row: row, radius: radius + 40, tile: T)
            out.terrain += pieces; out.water += water
        }
        // Buildings (a building spanning several tiles is listed on each; uniqueID dedupes)
        if layers.buildings {
            var seen = Set<UInt32>()
            let wmos = adts.flatMap(\.2.wmos).filter { w in
                guard seen.insert(w.uniqueID).inserted else { return false }
                let xMin = Double(ADTTile.mapOrigin - w.extentsMax.z), xMax = Double(ADTTile.mapOrigin - w.extentsMin.z)
                let yMin = Double(ADTTile.mapOrigin - w.extentsMax.x), yMax = Double(ADTTile.mapOrigin - w.extentsMin.x)
                let dx = max(xMin - center.x, 0, center.x - xMax), dy = max(yMin - center.y, 0, center.y - yMax)
                return dx * dx + dy * dy <= radius * radius
            }
            for (i, w) in wmos.enumerated() {
                progress("Building \(i + 1) of \(wmos.count): \((w.path as NSString).lastPathComponent.lowercased())")
                preload(w.path.lowercased()) { try? self.library.worldModel(path: w.path) }
            }
            out.placements += wmos
        }
        // Doodads, nearest first
        if layers.doodads {
            var seen = Set<UInt32>()
            let doodads = adts.flatMap(\.2.doodads)
                .filter { seen.insert($0.uniqueID).inserted }
                .map { d -> (ADTTile.Placement, Double) in
                    let x = Double(ADTTile.mapOrigin - d.position.z), y = Double(ADTTile.mapOrigin - d.position.x)
                    return (d, hypot(x - center.x, y - center.y))
                }
                .filter { $0.1 <= radius }
                .sorted { $0.1 < $1.1 }
                .prefix(1500)
                .map(\.0)
            progress("Loading \(doodads.count) trees, rocks and props…")
            for d in doodads { preload(d.path.lowercased()) { try? self.library.worldModel(path: d.path) } }
            out.placements += doodads
        }
        if layers.spawns {
            progress("Loading \(spawns.count) creatures and objects…")
            for sp in spawns where sp.displayID > 0 {
                preload(spawnKey(sp)) { try? self.library.mesh(kind: sp.kind == .creature ? .creature : .gameObject, displayID: sp.displayID) }
            }
            out.spawns = spawns
        }
        return out
    }

    /// Turns prepared data into SceneKit nodes. Call on the main thread.
    func assemble(_ p: Prepared) -> SCNNode {
        let root = SCNNode()
        let terrain = SCNNode()
        for t in p.terrain { terrain.addChildNode(terrainNode(t)) }
        for w in p.water { terrain.addChildNode(waterNode(w)) }
        root.addChildNode(terrain)
        for pl in p.placements { if let n = placed(pl) { root.addChildNode(n) } }
        for sp in p.spawns { if let n = spawnNode(sp) { root.addChildNode(n) } }
        return root
    }

    // MARK: Terrain

    /// Blends up to three more ground textures over the base one using the chunk's alpha mask.
    static let splat: [SCNShaderModifierEntryPoint: String] = [.surface: """
    #pragma arguments
    texture2d<float> layer1;
    texture2d<float> layer2;
    texture2d<float> layer3;
    texture2d<float> alphaMask;
    #pragma body
    constexpr sampler rep(filter::linear, mip_filter::linear, address::repeat);
    constexpr sampler edge(filter::linear, address::clamp_to_edge);
    float2 t = _surface.diffuseTexcoord;
    float4 m = alphaMask.sample(edge, t / 8.0);
    float3 c = _surface.diffuse.rgb;
    c = mix(c, layer1.sample(rep, t).rgb, m.r);
    c = mix(c, layer2.sample(rep, t).rgb, m.g);
    c = mix(c, layer3.sample(rep, t).rgb, m.b);
    _surface.diffuse = float4(c, 1.0);
    """]

    private lazy var bigAlpha: Bool = {
        guard let directory else { return false }
        return WDTFile.usesBigAlpha(library.chain.read("World\\Maps\\\(directory)\\\(directory).wdt"))
    }()

    private static let blank: CGImage = {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }()

    private func property(_ image: CGImage?) -> SCNMaterialProperty {
        let p = SCNMaterialProperty(contents: image ?? Self.blank)
        p.wrapS = .repeat; p.wrapT = .repeat
        p.mipFilter = .linear
        return p
    }

    private func alphaImage(_ c: ADTTile.Chunk) -> CGImage? {
        var px = [UInt8](repeating: 0, count: 64 * 64 * 4)
        for layer in 1..<min(4, c.layers.count) {
            let a = c.alphaMap(layer: layer, bigAlpha: bigAlpha)
            guard a.count == 4096 else { continue }
            for i in 0..<4096 { px[i * 4 + layer - 1] = a[i] }
        }
        for i in 0..<4096 { px[i * 4 + 3] = 255 }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: 64, height: 64, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    private func terrainData(_ t: ADTTile, col: Int, row: Int, radius: Double, tile T: Double) -> ([TerrainPiece], [WaterPiece]) {
        let unit = T / 16 / 8
        var pieces: [TerrainPiece] = [], water: [WaterPiece] = []
        let minimapImage = minimap.load(map: map, col: col, row: row)
        let textures = t.textures.map { library.textureImage($0) }
        for c in t.chunks {
            let px = Double(c.position.x), py = Double(c.position.y), pz = Double(c.position.z)
            let mx = px - T / 32, my = py - T / 32
            guard hypot(mx - center.x, my - center.y) <= radius + T / 16 else { continue }
            var positions: [SCNVector3] = [], uvs: [CGPoint] = [], mapUVs: [CGPoint] = []
            var normals = [SIMD3<Float>](repeating: .zero, count: 145)
            var indices: [UInt32] = []
            func add(_ r: Double, _ k: Double, _ h: Float) {
                let wx = px - r * unit, wy = py - k * unit
                positions.append(scenePoint(x: wx, y: wy, z: pz + Double(h)))
                uvs.append(CGPoint(x: k, y: r))   // 0…8 across the chunk: ground textures repeat 8×
                mapUVs.append(CGPoint(x: (32 - wy / T) - Double(col), y: (32 - wx / T) - Double(row)))
            }
            for r in 0..<9 { for k in 0..<9 { add(Double(r), Double(k), c.heights[r * 17 + k]) } }
            for r in 0..<8 { for k in 0..<8 { add(Double(r) + 0.5, Double(k) + 0.5, c.heights[r * 17 + 9 + k]) } }
            for r in 0..<8 {
                for k in 0..<8 {
                    if c.holes != 0, c.holes & (1 << ((r / 2) * 4 + k / 2)) != 0 { continue }   // cave / building entrance
                    let a = UInt32(r * 9 + k), b = a + 1, d = a + 9, e = d + 1
                    let m = 81 + UInt32(r * 8 + k)
                    indices += [m, b, a, m, e, b, m, d, e, m, a, d]
                }
            }
            guard !indices.isEmpty else { continue }
            for i in stride(from: 0, to: indices.count, by: 3) {
                let ia = Int(indices[i]), ib = Int(indices[i + 1]), ic = Int(indices[i + 2])
                func v(_ i: Int) -> SIMD3<Float> { SIMD3(Float(positions[i].x), Float(positions[i].y), Float(positions[i].z)) }
                var n = simd_cross(v(ib) - v(ia), v(ic) - v(ia))
                if n.y < 0 { n = -n }
                normals[ia] += n; normals[ib] += n; normals[ic] += n
            }
            let base = c.layers.first.flatMap { $0.texture < textures.count ? textures[$0.texture] : nil }
            let layerImages: [CGImage?] = (1..<4).map { i in
                let l = i < c.layers.count ? c.layers[i].texture : -1
                return l >= 0 && l < textures.count ? textures[l] : nil
            }
            pieces.append(TerrainPiece(positions: positions,
                                       normals: normals.map { let v = simd_normalize($0 == .zero ? SIMD3(0, 1, 0) : $0); return SCNVector3(v.x, v.y, v.z) },
                                       uvs: base != nil ? uvs : mapUVs, indices: indices, base: base,
                                       layers: c.layers.count > 1 ? layerImages : [],
                                       alpha: base != nil && c.layers.count > 1 ? alphaImage(c) : nil,
                                       minimap: base == nil ? minimapImage : nil))
        }
        // Water, lava, slime
        for l in t.liquids {
            let ix = l.chunk % 16, iy = l.chunk / 16
            let origin = WorldGrid.tileOrigin(col: col, row: row)
            let x0 = origin.x - Double(iy) * T / 16 - Double(l.y) * unit, y0 = origin.y - Double(ix) * T / 16 - Double(l.x) * unit
            let x1 = x0 - Double(l.height) * unit, y1 = y0 - Double(l.width) * unit
            guard hypot((x0 + x1) / 2 - center.x, (y0 + y1) / 2 - center.y) <= radius + 40 else { continue }
            let h = Double(max(l.minHeight, l.maxHeight))
            water.append(WaterPiece(points: [scenePoint(x: x0, y: y0, z: h), scenePoint(x: x0, y: y1, z: h), scenePoint(x: x1, y: y1, z: h), scenePoint(x: x1, y: y0, z: h)],
                                    type: l.type))
        }
        return (pieces, water)
    }

    private func terrainNode(_ t: TerrainPiece) -> SCNNode {
        let m = SCNMaterial()
        m.lightingModel = .lambert
        m.isDoubleSided = true
        if let base = t.base {
            m.diffuse.contents = base
            m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat
            m.diffuse.mipFilter = .linear
            if !t.layers.isEmpty {
                for (i, key) in ["layer1", "layer2", "layer3"].enumerated() { m.setValue(property(t.layers[i]), forKey: key) }
                m.setValue(property(t.alpha), forKey: "alphaMask")
                m.shaderModifiers = Self.splat
            }
        } else if let mm = t.minimap {
            m.diffuse.contents = mm
            m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp
        } else {
            m.diffuse.contents = NSColor(calibratedRed: 0.32, green: 0.38, blue: 0.22, alpha: 1)
        }
        let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: t.positions), SCNGeometrySource(normals: t.normals), SCNGeometrySource(textureCoordinates: t.uvs)],
                              elements: [SCNGeometryElement(indices: t.indices, primitiveType: .triangles)])
        geo.materials = [m]
        let node = SCNNode(geometry: geo)
        node.categoryBitMask = Self.groundMask
        node.name = "terrain"
        return node
    }

    private func waterNode(_ w: WaterPiece) -> SCNNode {
        let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: w.points)],
                              elements: [SCNGeometryElement(indices: [UInt16(0), 1, 2, 0, 2, 3], primitiveType: .triangles)])
        let m = SCNMaterial()
        switch w.type {
        case 3, 7, 11, 19: m.diffuse.contents = NSColor(calibratedRed: 1, green: 0.42, blue: 0.08, alpha: 0.9)
        case 4, 8, 12, 20: m.diffuse.contents = NSColor(calibratedRed: 0.35, green: 0.75, blue: 0.2, alpha: 0.75)
        default: m.diffuse.contents = NSColor(calibratedRed: 0.08, green: 0.30, blue: 0.52, alpha: 0.72)
        }
        m.lightingModel = .constant
        m.isDoubleSided = true
        m.writesToDepthBuffer = false
        m.blendMode = .alpha
        geo.materials = [m]
        let n = SCNNode(geometry: geo)
        n.renderingOrder = 10
        n.categoryBitMask = Self.waterMask   // not in the click masks: clicks reach the ground below
        return n
    }

    // MARK: Models

    /// Model data loaded in the background (by `prepare`), turned into nodes later.
    private func preload(_ key: String, _ make: () -> ModelMesh?) {
        lock.lock()
        let have = meshData[key] != nil
        lock.unlock()
        guard !have else { return }
        var m = make()
        m?.skeleton = nil   // the world shows models in their rest pose
        lock.lock(); meshData[key] = .some(m); lock.unlock()
    }

    private func spawnKey(_ s: Spawn) -> String { "\(s.kind == .creature ? "c" : "g")\(s.displayID)" }

    /// A shared, cached copy of a model (geometry is shared between clones). Creates SceneKit objects, so it runs
    /// on the main thread (assemble) or in SceneKit's per-frame callback (markers).
    private func template(_ key: String, _ make: () -> ModelMesh?) -> SCNNode? {
        lock.lock()
        if let t = meshCache[key] { lock.unlock(); return t?.clone() }
        let pre = meshData[key]
        lock.unlock()
        var mesh = pre ?? make()
        mesh?.skeleton = nil
        // Collision helpers are invisible in the game
        let node = mesh.flatMap { $0.name.lowercased().contains("\\collision") ? nil : ModelScene.node($0) }
        lock.lock(); meshCache[key] = node; lock.unlock()
        return node?.clone()
    }

    private func placed(_ p: ADTTile.Placement) -> SCNNode? {
        guard let model = template(p.path.lowercased(), { try? library.worldModel(path: p.path) }) else { return nil }
        let holder = SCNNode()
        holder.addChildNode(model)
        let x = Double(ADTTile.mapOrigin - p.position.z), y = Double(ADTTile.mapOrigin - p.position.x), z = Double(p.position.y)
        holder.position = scenePoint(x: x, y: y, z: z)
        let deg = Float.pi / 180
        // Heading verified against the buildings' bounding boxes stored in the map: rotation.y + 180°
        holder.eulerAngles = SCNVector3(-p.rotation.z * deg, (p.rotation.y + 180) * deg, -p.rotation.x * deg)
        if p.scale != 1 { holder.scale = SCNVector3(p.scale, p.scale, p.scale) }
        holder.categoryBitMask = Self.groundMask
        holder.enumerateHierarchy { n, _ in n.categoryBitMask = Self.groundMask }
        return holder
    }

    func spawnNode(_ s: Spawn, mask: Int = WorldSceneBuilder.spawnMask) -> SCNNode? {
        let key = spawnKey(s)
        guard s.displayID > 0, let model = template(key, {
            try? library.mesh(kind: s.kind == .creature ? .creature : .gameObject, displayID: s.displayID)
        }) else { return nil }
        let holder = SCNNode()
        holder.addChildNode(model)
        holder.position = scenePoint(x: s.x, y: s.y, z: s.z)
        if let q = s.rotation, q != SIMD4(0, 0, 0, 0) {
            // world quaternion (x north, y west, z up) → scene axes (y, z, x)
            holder.orientation = SCNQuaternion(Float(q.y), Float(q.z), Float(q.x), Float(q.w))
        } else {
            holder.eulerAngles.y = CGFloat(s.orientation)
        }
        holder.enumerateHierarchy { n, _ in n.categoryBitMask = mask }
        return holder
    }
}

