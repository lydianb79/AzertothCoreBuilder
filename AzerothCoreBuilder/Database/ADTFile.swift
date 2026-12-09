import Foundation

/// One map tile (533⅓ yards square) from the client: terrain heights and the buildings / doodads placed on it.
struct ADTTile: Sendable {
    struct Chunk: Sendable {
        var ix: Int, iy: Int
        /// MCNK header position (see `ADTTile.chunkOrigin`)
        var position: SIMD3<Float>
        /// 145 heights: rows of 9 outer and 8 inner vertices, interleaved
        var heights: [Float]
        /// 4×4 low-resolution hole mask (each bit = 2×2 cells)
        var holes: UInt16
        var areaID: UInt32
        var flags: UInt32 = 0
        /// Texture layers: index into `textures`, MCLY flags, offset into `alpha`
        var layers: [(texture: Int, flags: UInt32, alphaOffset: Int)] = []
        /// Raw MCAL data
        var alpha = Data()
    }
    struct Liquid: Sendable {
        var chunk: Int          // 0…255 = iy * 16 + ix
        var type: Int
        var minHeight: Float, maxHeight: Float
        var x: Int, y: Int, width: Int, height: Int   // in cells (8 per chunk)
    }
    struct Placement: Sendable {
        var path: String
        var uniqueID: UInt32
        /// File-space position: world X = 17066⅔ − pos.z, world Y = 17066⅔ − pos.x, world Z = pos.y
        var position: SIMD3<Float>
        /// Degrees
        var rotation: SIMD3<Float>
        var scale: Float
        var extentsMin = SIMD3<Float>(repeating: 0)
        var extentsMax = SIMD3<Float>(repeating: 0)
        var doodadSet = 0
    }
    var chunks: [Chunk] = []
    var textures: [String] = []
    var liquids: [Liquid] = []
    var doodads: [Placement] = []
    var wmos: [Placement] = []

    static let mapOrigin: Float = 32 * 533.33333

    static func parse(_ data: Data) -> ADTTile? {
        var tile = ADTTile()
        var m2Names: [String] = [], m2Offsets: [UInt32] = []
        var wmoNames: [String] = [], wmoOffsets: [UInt32] = []
        var m2Blob = Data(), wmoBlob = Data()
        var rawDoodads: [(UInt32, UInt32, SIMD3<Float>, SIMD3<Float>, UInt16)] = []
        var rawWMOs: [(UInt32, UInt32, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, UInt16)] = []

        data.withUnsafeBytes { raw in
            func u32(_ o: Int) -> UInt32 { raw.loadUnaligned(fromByteOffset: o, as: UInt32.self) }
            func u16(_ o: Int) -> UInt16 { raw.loadUnaligned(fromByteOffset: o, as: UInt16.self) }
            func f32(_ o: Int) -> Float { raw.loadUnaligned(fromByteOffset: o, as: Float.self) }
            func v3(_ o: Int) -> SIMD3<Float> { SIMD3(f32(o), f32(o + 4), f32(o + 8)) }
            var off = 0
            while off + 8 <= raw.count {
                let magic = u32(off), size = Int(u32(off + 4)), body = off + 8
                guard size >= 0, body + size <= raw.count else { break }
                switch magic {
                case 0x4D54_4558:                                                         // MTEX
                    tile.textures = Data(raw[body..<body + size]).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
                case 0x4D48_324F:                                                         // MH2O
                    for i in 0..<256 {
                        let h = body + i * 12
                        guard h + 12 <= body + size else { break }
                        let instOff = Int(u32(h)), count = Int(u32(h + 4))
                        guard count > 0, instOff > 0 else { continue }
                        for k in 0..<count {
                            let b = body + instOff + k * 24
                            guard b + 24 <= body + size else { break }
                            let w = Int(raw[b + 14]), hh = Int(raw[b + 15])
                            tile.liquids.append(Liquid(chunk: i, type: Int(u16(b)), minHeight: f32(b + 4), maxHeight: f32(b + 8),
                                                       x: Int(raw[b + 12]), y: Int(raw[b + 13]), width: w == 0 ? 8 : w, height: hh == 0 ? 8 : hh))
                        }
                    }
                case 0x4D4D_4458: m2Blob = Data(raw[body..<body + size])                 // MMDX
                case 0x4D4D_4944: m2Offsets = (0..<size / 4).map { u32(body + $0 * 4) }    // MMID
                case 0x4D57_4D4F: wmoBlob = Data(raw[body..<body + size])                // MWMO
                case 0x4D57_4944: wmoOffsets = (0..<size / 4).map { u32(body + $0 * 4) }   // MWID
                case 0x4D44_4446:                                                         // MDDF
                    for i in 0..<(size / 36) {
                        let b = body + i * 36
                        rawDoodads.append((u32(b), u32(b + 4), v3(b + 8), v3(b + 20), u16(b + 32)))
                    }
                case 0x4D4F_4446:                                                         // MODF
                    for i in 0..<(size / 64) {
                        let b = body + i * 64
                        rawWMOs.append((u32(b), u32(b + 4), v3(b + 8), v3(b + 20), v3(b + 32), v3(b + 44), u16(b + 58)))
                    }
                case 0x4D43_4E4B:                                                         // MCNK
                    guard size >= 128 else { break }
                    var c = Chunk(ix: Int(u32(body + 4)), iy: Int(u32(body + 8)), position: v3(body + 0x68),
                                  heights: [], holes: u16(body + 0x3C), areaID: u32(body + 0x34), flags: u32(body))
                    // Sub-chunks are found through the header offsets (relative to the MCNK start). Walking them in
                    // sequence doesn't work: MCNR declares 435 bytes but is padded to 448.
                    func sub(_ headerField: Int, _ magic: UInt32) -> (start: Int, size: Int)? {
                        let ofs = Int(u32(body + headerField))
                        guard ofs > 0 else { return nil }
                        for base in [off, body] {
                            let p = base + ofs
                            if p + 8 <= raw.count, u32(p) == magic { return (p + 8, Int(u32(p + 4))) }
                        }
                        return nil
                    }
                    if let h = sub(0x14, 0x4D43_5654), h.size >= 145 * 4, h.start + 580 <= raw.count {            // MCVT
                        c.heights = (0..<145).map { f32(h.start + $0 * 4) }
                    }
                    if let l = sub(0x1C, 0x4D43_4C59) {                                                           // MCLY
                        c.layers = (0..<min(4, l.size / 16)).map { (Int(u32(l.start + $0 * 16)), u32(l.start + 4 + $0 * 16), Int(u32(l.start + 8 + $0 * 16))) }
                    }
                    if let a = sub(0x24, 0x4D43_414C), a.start + a.size <= raw.count {                           // MCAL
                        c.alpha = Data(raw[a.start..<(a.start + a.size)])
                    }
                    if c.heights.count == 145 { tile.chunks.append(c) }
                default: break
                }
                off = body + size
            }
        }
        func name(_ blob: Data, _ offset: UInt32) -> String {
            let start = Int(offset)
            guard start < blob.count else { return "" }
            let end = blob[start...].firstIndex(of: 0) ?? blob.endIndex
            return String(decoding: blob[start..<end], as: UTF8.self)
        }
        m2Names = m2Offsets.map { name(m2Blob, $0) }
        wmoNames = wmoOffsets.map { name(wmoBlob, $0) }
        for d in rawDoodads where Int(d.0) < m2Names.count {
            tile.doodads.append(Placement(path: m2Names[Int(d.0)], uniqueID: d.1, position: d.2, rotation: d.3, scale: Float(d.4) / 1024))
        }
        for w in rawWMOs where Int(w.0) < wmoNames.count {
            tile.wmos.append(Placement(path: wmoNames[Int(w.0)], uniqueID: w.1, position: w.2, rotation: w.3, scale: 1,
                                       extentsMin: w.4, extentsMax: w.5, doodadSet: Int(w.6)))
        }
        return tile.chunks.isEmpty && tile.wmos.isEmpty ? nil : tile
    }

    static func path(directory: String, col: Int, row: Int) -> String {
        "World\\Maps\\\(directory)\\\(directory)_\(col)_\(row).adt"
    }
}


extension ADTTile.Chunk {
    /// 64×64 alpha mask of a layer (1…3), 0…255.
    func alphaMap(layer: Int, bigAlpha: Bool) -> [UInt8] {
        guard layer < layers.count else { return [] }
        let l = layers[layer], off = l.alphaOffset
        var out = [UInt8](repeating: 0, count: 4096)
        let a = [UInt8](alpha)
        guard off < a.count else { return out }
        if l.flags & 0x200 != 0 {
            // RLE compressed: high bit = fill, low 7 bits = count
            var i = off, o = 0
            while o < 4096, i < a.count {
                let b = a[i]; i += 1
                let n = Int(b & 0x7F)
                if b & 0x80 != 0 {
                    guard i < a.count else { break }
                    let v = a[i]; i += 1
                    for _ in 0..<n where o < 4096 { out[o] = v; o += 1 }
                } else {
                    for _ in 0..<n where o < 4096 && i < a.count { out[o] = a[i]; o += 1; i += 1 }
                }
            }
        } else if bigAlpha {
            for i in 0..<min(4096, a.count - off) { out[i] = a[off + i] }
        } else {
            // 4-bit, two pixels per byte (low nibble first)
            for i in 0..<min(2048, a.count - off) {
                let b = a[off + i]
                out[i * 2] = (b & 0x0F) &* 17
                out[i * 2 + 1] = (b >> 4) &* 17
            }
            if flags & 0x8000 == 0 {   // "fix alpha map": last row/column repeat the previous one
                for r in 0..<64 { out[r * 64 + 63] = out[r * 64 + 62] }
                for c in 0..<64 { out[63 * 64 + c] = out[62 * 64 + c] }
            }
        }
        return out
    }
}

enum WDTFile {
    /// MPHD flags of a map: 0x4 / 0x80 mean 8-bit ("big") alpha maps.
    static func usesBigAlpha(_ data: Data?) -> Bool {
        guard let data else { return false }
        return data.withUnsafeBytes { raw -> Bool in
            var off = 0
            while off + 8 <= raw.count {
                let magic = raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)
                let size = Int(raw.loadUnaligned(fromByteOffset: off + 4, as: UInt32.self))
                if magic == 0x4D50_4844, off + 12 <= raw.count {   // MPHD
                    return raw.loadUnaligned(fromByteOffset: off + 8, as: UInt32.self) & 0x84 != 0
                }
                off += 8 + max(0, size)
            }
            return false
        }
    }
}
