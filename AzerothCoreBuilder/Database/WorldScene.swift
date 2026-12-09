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

    let library: ModelLibrary
    let minimap: MinimapStore
    let map: Int64
    let center: SIMD3<Double>
    private let directory: String?
    private var meshCache: [String: SCNNode?] = [:]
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

    /// Builds everything within `radius` yards. `progress` is called from the building thread.
    func build(radius: Double, layers: Layers, spawns: [Spawn], progress: @escaping @Sendable (String) -> Void) -> SCNNode {
        let root = SCNNode()
        guard let directory else { return root }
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
        // Terrain
        for (col, row, t) in adts {
            if let n = terrainNode(t, col: col, row: row, radius: radius + 40, tile: T) { root.addChildNode(n) }
        }
        // Buildings (a building spanning several tiles is listed on each; uniqueID dedupes)
        if layers.buildings {
            var seen = Set<UInt32>()
            let wmos = adts.flatMap(\.2.wmos).filter { w in
                guard seen.insert(w.uniqueID).inserted else { return false }
                // extents (file space) → world box; keep if it touches the circle
                let xMin = Double(ADTTile.mapOrigin - w.extentsMax.z), xMax = Double(ADTTile.mapOrigin - w.extentsMin.z)
                let yMin = Double(ADTTile.mapOrigin - w.extentsMax.x), yMax = Double(ADTTile.mapOrigin - w.extentsMin.x)
                let dx = max(xMin - center.x, 0, center.x - xMax), dy = max(yMin - center.y, 0, center.y - yMax)
                return dx * dx + dy * dy <= radius * radius
            }
            for (i, w) in wmos.enumerated() {
                progress("Building \(i + 1) of \(wmos.count): \((w.path as NSString).lastPathComponent.lowercased())")
                if let n = placed(w) { root.addChildNode(n) }
            }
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
            progress("Placing \(doodads.count) trees, rocks and props…")
            for (d, _) in doodads {
                if let n = placed(d) { root.addChildNode(n) }
            }
        }
        // Server spawns
        if layers.spawns {
            progress("Placing \(spawns.count) creatures and objects…")
            for s in spawns { if let n = spawnNode(s) { root.addChildNode(n) } }
        }
        return root
    }

    // MARK: Terrain

    private func terrainNode(_ t: ADTTile, col: Int, row: Int, radius: Double, tile T: Double) -> SCNNode? {
        let unit = T / 16 / 8
        var positions: [SCNVector3] = [], uvs: [CGPoint] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        for c in t.chunks {
            let px = Double(c.position.x), py = Double(c.position.y), pz = Double(c.position.z)
            // skip chunks far outside the circle
            let mx = px - T / 32, my = py - T / 32
            guard hypot(mx - center.x, my - center.y) <= radius + T / 16 else { continue }
            let base = UInt32(positions.count)
            func add(_ wx: Double, _ wy: Double, _ h: Float) {
                positions.append(scenePoint(x: wx, y: wy, z: pz + Double(h)))
                uvs.append(CGPoint(x: (32 - wy / T) - Double(col), y: (32 - wx / T) - Double(row)))
                normals.append(.zero)
            }
            // 9×9 outer then 8×8 inner (interleaved rows of 17 in the file)
            for r in 0..<9 { for k in 0..<9 { add(px - Double(r) * unit, py - Double(k) * unit, c.heights[r * 17 + k]) } }
            for r in 0..<8 { for k in 0..<8 { add(px - (Double(r) + 0.5) * unit, py - (Double(k) + 0.5) * unit, c.heights[r * 17 + 9 + k]) } }
            for r in 0..<8 {
                for k in 0..<8 {
                    if c.holes != 0, c.holes & (1 << ((r / 2) * 4 + k / 2)) != 0 { continue }   // cave / building entrance
                    let a = base + UInt32(r * 9 + k), b = a + 1, d = a + 9, e = d + 1
                    let m = base + 81 + UInt32(r * 8 + k)
                    indices += [m, b, a, m, e, b, m, d, e, m, a, d]
                }
            }
        }
        guard !indices.isEmpty else { return nil }
        // Smooth normals from the triangles
        for i in stride(from: 0, to: indices.count, by: 3) {
            let ia = Int(indices[i]), ib = Int(indices[i + 1]), ic = Int(indices[i + 2])
            let a = SIMD3<Float>(Float(positions[ia].x), Float(positions[ia].y), Float(positions[ia].z))
            let b = SIMD3<Float>(Float(positions[ib].x), Float(positions[ib].y), Float(positions[ib].z))
            let c = SIMD3<Float>(Float(positions[ic].x), Float(positions[ic].y), Float(positions[ic].z))
            var n = simd_cross(b - a, c - a)
            if n.y < 0 { n = -n }
            normals[ia] += n; normals[ib] += n; normals[ic] += n
        }
        let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: positions),
                                        SCNGeometrySource(normals: normals.map { let v = simd_normalize($0 == .zero ? SIMD3(0, 1, 0) : $0); return SCNVector3(v.x, v.y, v.z) }),
                                        SCNGeometrySource(textureCoordinates: uvs)],
                              elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        let m = SCNMaterial()
        if let img = minimap.load(map: map, col: col, row: row) {
            m.diffuse.contents = img
        } else {
            m.diffuse.contents = NSColor(calibratedRed: 0.32, green: 0.38, blue: 0.22, alpha: 1)
        }
        m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp
        m.diffuse.mipFilter = .linear
        m.lightingModel = .lambert
        m.isDoubleSided = true
        geo.materials = [m]
        let node = SCNNode(geometry: geo)
        node.categoryBitMask = Self.groundMask
        node.name = "terrain"
        return node
    }

    // MARK: Models

    /// A shared, cached copy of a model (geometry is shared between clones).
    private func template(_ key: String, _ make: () -> ModelMesh?) -> SCNNode? {
        lock.lock()
        if let t = meshCache[key] { lock.unlock(); return t?.clone() }
        lock.unlock()
        // Collision helpers are invisible in the game
        let node = make().flatMap { $0.name.lowercased().contains("\\collision") ? nil : ModelScene.node($0) }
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
        let key = "\(s.kind == .creature ? "c" : "g")\(s.displayID)"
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
