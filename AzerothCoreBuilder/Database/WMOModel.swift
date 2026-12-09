import Foundation
import CoreGraphics
import simd

/// Reader for WoW 3.3.5a world map objects (buildings, ships, zeppelins …): root + group files.
/// Produces the same ModelMesh used for M2 previews. Doodads (decorations placed inside) are not loaded.
enum WMOParser {
    struct Chunk { let magic: String; let range: Range<Int> }

    /// Chunks in a byte range. Magic is stored reversed in the file ("REVM" → "MVER").
    static func chunks(_ d: Data, in range: Range<Int>) -> [Chunk] {
        var out: [Chunk] = []
        var o = range.lowerBound
        while o + 8 <= range.upperBound {
            let magic = String(String(decoding: d[o..<(o + 4)], as: UTF8.self).reversed())
            let n = Int(d.u32(o + 4))
            let start = o + 8, end = min(range.upperBound, start + n)
            out.append(Chunk(magic: magic, range: start..<end))
            o = start + n
        }
        return out
    }

    struct Material { let flags: UInt32; let blend: Int; let texture: String }


    static func build(path: String, chain: MPQChain, texture: (String) -> CGImage?, doodad: (String) -> ModelMesh? = { _ in nil },
                      maxGroups: Int = 400, maxDoodads: Int = 1500) throws -> ModelMesh {
        guard let root = chain.read(path) else { throw M2Parser.Failure(message: "Building not found in client: \(path)") }
        var nGroups = 0
        var textureBlob = Data()
        var materials: [Material] = []
        var rawMaterials: [(flags: UInt32, blend: Int, tex: Int)] = []
        var doodadNames = Data()
        var doodadSets: [(name: String, start: Int, count: Int)] = []
        var doodadDefs: [(nameIndex: Int, pos: SIMD3<Float>, rot: SIMD4<Float>, scale: Float)] = []
        for c in chunks(root, in: 0..<root.count) {
            switch c.magic {
            case "MOHD": nGroups = Int(root.u32(c.range.lowerBound + 4))
            case "MOTX": textureBlob = root.subdata(in: c.range)
            case "MOMT":
                let n = c.range.count / 64
                for i in 0..<n {
                    let o = c.range.lowerBound + i * 64
                    rawMaterials.append((root.u32(o), Int(root.u32(o + 8)), Int(root.u32(o + 12))))
                }
            case "MODS":
                for i in 0..<(c.range.count / 32) {
                    let o = c.range.lowerBound + i * 32
                    let n = String(decoding: root[o..<(o + 20)].prefix { $0 != 0 }, as: UTF8.self)
                    doodadSets.append((n, Int(root.u32(o + 20)), Int(root.u32(o + 24))))
                }
            case "MODN": doodadNames = root.subdata(in: c.range)
            case "MODD":
                for i in 0..<(c.range.count / 40) {
                    let o = c.range.lowerBound + i * 40
                    doodadDefs.append((Int(root.u32(o) & 0xFFFFFF),
                                       SIMD3(root.f32(o + 4), root.f32(o + 8), root.f32(o + 12)),
                                       SIMD4(root.f32(o + 16), root.f32(o + 20), root.f32(o + 24), root.f32(o + 28)),
                                       root.f32(o + 32)))
                }
            default: break
            }
        }
        func name(_ off: Int) -> String {
            guard off >= 0, off < textureBlob.count else { return "" }
            var e = off
            while e < textureBlob.count && textureBlob[e] != 0 { e += 1 }
            return String(decoding: textureBlob[off..<e], as: UTF8.self)
        }
        materials = rawMaterials.map { Material(flags: $0.flags, blend: $0.blend, texture: name($0.tex)) }
        var images: [Int: CGImage] = [:]

        var mesh = ModelMesh()
        mesh.name = (path as NSString).lastPathComponent
        let base = String(path.dropLast(4))
        func conv(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.y, v.z, v.x) }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var loaded = 0

        for g in 0..<min(nGroups, maxGroups) {
            guard let gd = chain.read(base + String(format: "_%03d.wmo", g)) else { continue }
            guard let mogp = chunks(gd, in: 0..<gd.count).first(where: { $0.magic == "MOGP" }) else { continue }
            let sub = chunks(gd, in: (mogp.range.lowerBound + 68)..<mogp.range.upperBound)
            var mopy = Data(), movi: [UInt16] = [], movt: [SIMD3<Float>] = [], monr: [SIMD3<Float>] = [], motv: [SIMD2<Float>] = []
            for c in sub {
                switch c.magic {
                case "MOPY": mopy = gd.subdata(in: c.range)
                case "MOVI": movi = stride(from: c.range.lowerBound, to: c.range.upperBound - 1, by: 2).map { gd.u16($0) }
                case "MOVT": movt = stride(from: c.range.lowerBound, to: c.range.upperBound - 11, by: 12).map { SIMD3(gd.f32($0), gd.f32($0 + 4), gd.f32($0 + 8)) }
                case "MONR": monr = stride(from: c.range.lowerBound, to: c.range.upperBound - 11, by: 12).map { SIMD3(gd.f32($0), gd.f32($0 + 4), gd.f32($0 + 8)) }
                case "MOTV" where motv.isEmpty: motv = stride(from: c.range.lowerBound, to: c.range.upperBound - 7, by: 8).map { SIMD2(gd.f32($0), gd.f32($0 + 4)) }
                default: break
                }
            }
            guard !movt.isEmpty, movi.count >= 3 else { continue }
            let baseIndex = UInt32(mesh.positions.count)
            for v in movt {
                let p = conv(v)
                mesh.positions.append(p)
                lo = simd_min(lo, p); hi = simd_max(hi, p)
            }
            mesh.normals += monr.count == movt.count ? monr.map(conv) : Array(repeating: SIMD3(0, 1, 0), count: movt.count)
            mesh.uvs += motv.count == movt.count ? motv : Array(repeating: SIMD2(0, 0), count: movt.count)

            // Triangles grouped by material; material 0xFF = collision only (not drawn).
            var byMaterial: [Int: [UInt32]] = [:]
            let triCount = movi.count / 3
            for t in 0..<triCount {
                let mat = t * 2 + 1 < mopy.count ? Int(mopy[t * 2 + 1]) : 0
                if mat == 0xFF { continue }
                byMaterial[mat, default: []] += [UInt32(movi[t * 3]) + baseIndex, UInt32(movi[t * 3 + 1]) + baseIndex, UInt32(movi[t * 3 + 2]) + baseIndex]
            }
            for (mat, idx) in byMaterial.sorted(by: { $0.key < $1.key }) {
                let m = mat < materials.count ? materials[mat] : Material(flags: 0, blend: 0, texture: "")
                if images[mat] == nil, let img = texture(m.texture) { images[mat] = img }
                mesh.batches.append(.init(indices: idx, texture: images[mat], blend: m.blend, twoSided: m.flags & 0x4 != 0, priority: 0))
            }
            loaded += 1
        }
        guard loaded > 0 else { throw M2Parser.Failure(message: "No geometry found for \(mesh.name)") }

        // Decorations: the default set plus the first optional set (the "furnished" look used in the world).
        var placed = 0, skipped = 0
        var cache: [String: ModelMesh?] = [:]
        let sets = doodadSets.prefix(2)
        for set in sets {
            for i in set.start..<min(set.start + set.count, doodadDefs.count) {
                guard placed < maxDoodads else { skipped += 1; continue }
                let def = doodadDefs[i]
                var e = def.nameIndex
                while e < doodadNames.count && doodadNames[e] != 0 { e += 1 }
                guard def.nameIndex < e else { continue }
                var file = String(decoding: doodadNames[def.nameIndex..<e], as: UTF8.self)
                for ext in [".mdx", ".mdl", ".MDX", ".MDL"] where file.hasSuffix(ext) { file = String(file.dropLast(4)) + ".m2" }
                let key = file.lowercased()
                if cache[key] == nil { cache[key] = .some(doodad(file)) }
                guard let part = cache[key] ?? nil else { skipped += 1; continue }
                // WMO space → scene space: rotate the quaternion's axis with the same permutation as positions.
                let q = simd_quatf(ix: def.rot.y, iy: def.rot.z, iz: def.rot.x, r: def.rot.w)
                var placedPart = part
                placedPart.positions = part.positions.map { q.act($0 * def.scale) }
                placedPart.normals = part.normals.map { q.act($0) }
                let corners = [part.boundsMin, part.boundsMax].map { q.act($0 * def.scale) }
                placedPart.boundsMin = simd_min(corners[0], corners[1]); placedPart.boundsMax = simd_max(corners[0], corners[1])
                mesh.append(placedPart, offset: conv(def.pos))
                placed += 1
            }
        }
        if lo.x <= hi.x { mesh.boundsMin = lo; mesh.boundsMax = hi }
        if nGroups > maxGroups { mesh.notes.append("Showing \(maxGroups) of \(nGroups) parts") }
        mesh.notes.append("Building (WMO): \(loaded) part\(loaded == 1 ? "" : "s"), \(placed) decoration\(placed == 1 ? "" : "s")" + (skipped > 0 ? " (\(skipped) skipped)" : "") + ".")
        return mesh
    }
}
