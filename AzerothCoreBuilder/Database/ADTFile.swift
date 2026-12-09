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
                                  heights: [], holes: u16(body + 0x3C), areaID: u32(body + 0x34))
                    // sub-chunks follow the 128-byte header
                    var s = body + 128
                    while s + 8 <= body + size {
                        let sm = u32(s), ss = Int(u32(s + 4))
                        if sm == 0x4D43_5654, ss >= 145 * 4 {                              // MCVT
                            c.heights = (0..<145).map { f32(s + 8 + $0 * 4) }
                            break
                        }
                        guard ss >= 0 else { break }
                        s += 8 + ss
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
