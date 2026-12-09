import Foundation
import CoreGraphics

/// World coordinate helpers. A map is a 64×64 grid of tiles, 533.333 yards each, centered on 0,0.
/// +X points north, +Y points west.
enum WorldGrid {
    static let tileSize = 533.33333
    /// Minimap / ADT tile column (from world Y) and row (from world X).
    static func tile(x: Double, y: Double) -> (col: Int, row: Int) {
        (Int((32 - y / tileSize).rounded(.down)), Int((32 - x / tileSize).rounded(.down)))
    }
    /// North-west corner of a tile in world coordinates.
    static func tileOrigin(col: Int, row: Int) -> (x: Double, y: Double) {
        ((32 - Double(row)) * tileSize, (32 - Double(col)) * tileSize)
    }
}

// MARK: - BLP2 textures

enum BLPImage {
    /// The same pixels with the alpha channel ignored (for opaque materials).
    static func opaque(_ img: CGImage) -> CGImage {
        guard img.alphaInfo != .noneSkipLast, let provider = img.dataProvider else { return img }
        return CGImage(width: img.width, height: img.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: img.bytesPerRow,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) ?? img
    }

    /// Decodes the top mip level of a BLP2 texture (palettized, DXT1/3/5 or raw BGRA).
    static func decode(_ d: Data) -> CGImage? {
        guard d.count > 148, d.prefix(4) == Data("BLP2".utf8) else { return nil }
        let compression = d[d.startIndex + 8], alphaDepth = d[d.startIndex + 9], alphaType = d[d.startIndex + 10]
        let w = Int(d.u32(d.startIndex + 12)), h = Int(d.u32(d.startIndex + 16))
        let mipOffset = Int(d.u32(d.startIndex + 20)), mipSize = Int(d.u32(d.startIndex + 84))
        guard w > 0, h > 0, w <= 4096, h <= 4096, mipOffset + mipSize <= d.count else { return nil }
        let src = [UInt8](d[(d.startIndex + mipOffset)..<(d.startIndex + mipOffset + mipSize)])
        var rgba = [UInt8](repeating: 255, count: w * h * 4)

        switch compression {
        case 1: // palette
            let pal = [UInt8](d[(d.startIndex + 148)..<(d.startIndex + 148 + 1024)])
            for i in 0..<(w * h) where i < src.count {
                let p = Int(src[i]) * 4
                rgba[i * 4] = pal[p + 2]; rgba[i * 4 + 1] = pal[p + 1]; rgba[i * 4 + 2] = pal[p]
                let aBase = w * h
                switch alphaDepth {
                case 8: if aBase + i < src.count { rgba[i * 4 + 3] = src[aBase + i] }
                case 4: if aBase + i / 2 < src.count { rgba[i * 4 + 3] = ((src[aBase + i / 2] >> UInt8((i & 1) * 4)) & 0xF) * 17 }
                case 1: if aBase + i / 8 < src.count { rgba[i * 4 + 3] = (src[aBase + i / 8] >> UInt8(i & 7)) & 1 == 1 ? 255 : 0 }
                default: break
                }
            }
        case 2: // DXT
            let mode = alphaDepth == 0 ? 1 : (alphaType == 7 ? 5 : (alphaType == 1 ? 3 : 1))
            decodeDXT(src, w: w, h: h, mode: mode, out: &rgba)
        case 3: // BGRA
            for i in 0..<min(w * h, src.count / 4) {
                rgba[i * 4] = src[i * 4 + 2]; rgba[i * 4 + 1] = src[i * 4 + 1]; rgba[i * 4 + 2] = src[i * 4]; rgba[i * 4 + 3] = src[i * 4 + 3]
            }
        default:
            return nil
        }
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func decodeDXT(_ s: [UInt8], w: Int, h: Int, mode: Int, out: inout [UInt8]) {
        let blockBytes = mode == 1 ? 8 : 16
        var p = 0
        for by in stride(from: 0, to: h, by: 4) {
            for bx in stride(from: 0, to: w, by: 4) {
                guard p + blockBytes <= s.count else { return }
                var alpha = [UInt8](repeating: 255, count: 16)
                var cp = p
                if mode == 3 {
                    for i in 0..<16 { alpha[i] = ((s[p + i / 2] >> UInt8((i & 1) * 4)) & 0xF) * 17 }
                    cp = p + 8
                } else if mode == 5 {
                    let a0 = Int(s[p]), a1 = Int(s[p + 1])
                    var bits: UInt64 = 0
                    for i in 0..<6 { bits |= UInt64(s[p + 2 + i]) << UInt64(8 * i) }
                    for i in 0..<16 {
                        let code = Int((bits >> UInt64(3 * i)) & 7)
                        let a: Int
                        if code == 0 { a = a0 } else if code == 1 { a = a1 }
                        else if a0 > a1 { a = ((8 - code) * a0 + (code - 1) * a1) / 7 }
                        else if code == 6 { a = 0 } else if code == 7 { a = 255 }
                        else { a = ((6 - code) * a0 + (code - 1) * a1) / 5 }
                        alpha[i] = UInt8(a)
                    }
                    cp = p + 8
                }
                let c0 = Int(s[cp]) | Int(s[cp + 1]) << 8, c1 = Int(s[cp + 2]) | Int(s[cp + 3]) << 8
                func rgb(_ c: Int) -> (Int, Int, Int) { ((c >> 11 & 31) * 255 / 31, (c >> 5 & 63) * 255 / 63, (c & 31) * 255 / 31) }
                let r0 = rgb(c0), r1 = rgb(c1)
                var pal = [(r0.0, r0.1, r0.2, 255), (r1.0, r1.1, r1.2, 255), (0, 0, 0, 255), (0, 0, 0, 255)]
                if c0 > c1 || mode != 1 {
                    pal[2] = ((2 * r0.0 + r1.0) / 3, (2 * r0.1 + r1.1) / 3, (2 * r0.2 + r1.2) / 3, 255)
                    pal[3] = ((r0.0 + 2 * r1.0) / 3, (r0.1 + 2 * r1.1) / 3, (r0.2 + 2 * r1.2) / 3, 255)
                } else {
                    pal[2] = ((r0.0 + r1.0) / 2, (r0.1 + r1.1) / 2, (r0.2 + r1.2) / 2, 255)
                    pal[3] = (0, 0, 0, 0)
                }
                let idx = UInt32(s[cp + 4]) | UInt32(s[cp + 5]) << 8 | UInt32(s[cp + 6]) << 16 | UInt32(s[cp + 7]) << 24
                for i in 0..<16 {
                    let x = bx + i % 4, y = by + i / 4
                    guard x < w, y < h else { continue }
                    let c = pal[Int((idx >> UInt32(2 * i)) & 3)]
                    let o = (y * w + x) * 4
                    let a = mode == 1 ? c.3 : Int(alpha[i])
                    // Straight (non-premultiplied) alpha: opaque materials use the alpha channel for
                    // other data (specular / glow masks) and must keep their full colour.
                    out[o] = UInt8(c.0); out[o + 1] = UInt8(c.1); out[o + 2] = UInt8(c.2); out[o + 3] = UInt8(a)
                }
                p += blockBytes
            }
        }
    }
}

// MARK: - Minimap tiles from the client

final class MinimapStore: @unchecked Sendable {
    let chain: MPQChain
    /// lowercased map directory → "col_row" → hashed file name
    private var index: [String: [String: String]] = [:]
    /// map id → directory (from Map.dbc)
    private(set) var directories: [Int64: String] = [:]
    private var cache: [String: CGImage] = [:]
    private var missing: Set<String> = []
    private let lock = NSLock()

    init(chain: MPQChain) {
        self.chain = chain
        if let trs = chain.read("textures\\Minimap\\md5translate.trs") {
            var current = ""
            for line in String(decoding: trs, as: UTF8.self).split(whereSeparator: \.isNewline) {
                if line.hasPrefix("dir:") { current = line.dropFirst(4).trimmingCharacters(in: .whitespaces).lowercased(); continue }
                let parts = line.split(separator: "\t")
                guard parts.count == 2 else { continue }
                // "Azeroth\map34_41.blp"
                let left = parts[0].lowercased()
                guard let slash = left.lastIndex(of: "\\"), let m = left.range(of: "map", range: slash..<left.endIndex) else { continue }
                let dir = String(left[..<slash])
                let key = left[m.upperBound...].replacingOccurrences(of: ".blp", with: "")
                index[dir.isEmpty ? current : dir, default: [:]][key] = String(parts[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        if let mapDBC = chain.read("DBFilesClient\\Map.dbc"), let f = try? DBCFile(data: mapDBC) {
            for r in 0..<f.recordCount { directories[Int64(f.uint(r, 0))] = f.string(r, 1) }
        }
    }

    var isEmpty: Bool { index.isEmpty }

    func hasTiles(map: Int64) -> Bool {
        guard let d = directories[map]?.lowercased() else { return false }
        return !(index[d]?.isEmpty ?? true)
    }

    func cached(map: Int64, col: Int, row: Int) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        return cache["\(map):\(col)_\(row)"]
    }

    func isMissing(map: Int64, col: Int, row: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return missing.contains("\(map):\(col)_\(row)")
    }

    /// Loads (and caches) a tile. Safe to call from any thread.
    func load(map: Int64, col: Int, row: Int) -> CGImage? {
        let key = "\(map):\(col)_\(row)"
        if let c = cached(map: map, col: col, row: row) { return c }
        guard let dir = directories[map]?.lowercased(),
              let file = index[dir]?["\(col)_\(row)"],
              let data = chain.read("textures\\Minimap\\" + file),
              let img = BLPImage.decode(data) else {
            lock.lock(); missing.insert(key); lock.unlock()
            return nil
        }
        lock.lock(); cache[key] = img; lock.unlock()
        return img
    }
}

// MARK: - Terrain heights from the server's extracted .map files

final class TerrainStore: @unchecked Sendable {
    let folder: URL
    private var grids: [String: Grid?] = [:]
    private let lock = NSLock()

    struct Grid {
        let v9: [Float]   // 129 × 129
        let v8: [Float]   // 128 × 128
        let flat: Float?
    }

    init(folder: URL) { self.folder = folder }

    var fileCount: Int { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".map") }.count }

    /// Ground height at a world position, using the same interpolation as the AzerothCore server.
    /// Returns nil when there is no terrain data (e.g. instances without terrain, or missing files).
    func height(map: Int64, x: Double, y: Double) -> Double? {
        let gx = Int((32 - x / WorldGrid.tileSize).rounded(.down)), gy = Int((32 - y / WorldGrid.tileSize).rounded(.down))
        guard (0..<64).contains(gx), (0..<64).contains(gy), let grid = grid(map: map, gx: gx, gy: gy) else { return nil }
        if let f = grid.flat { return Double(f) }
        var fx = 128 * (32 - x / WorldGrid.tileSize), fy = 128 * (32 - y / WorldGrid.tileSize)
        var xi = Int(fx.rounded(.down)), yi = Int(fy.rounded(.down))
        fx -= Double(xi); fy -= Double(yi)
        xi &= 127; yi &= 127
        let v9 = grid.v9, v8 = grid.v8
        let h1 = Double(v9[xi * 129 + yi]), h2 = Double(v9[(xi + 1) * 129 + yi])
        let h3 = Double(v9[xi * 129 + yi + 1]), h4 = Double(v9[(xi + 1) * 129 + yi + 1])
        let h5 = 2 * Double(v8[xi * 128 + yi])
        let a, b, c: Double
        if fx + fy < 1 {
            if fx > fy { a = h2 - h1; b = h5 - h1 - h2; c = h1 }
            else { a = h5 - h1 - h3; b = h3 - h1; c = h1 }
        } else {
            if fx > fy { a = h2 + h4 - h5; b = h4 - h2; c = h5 - h4 }
            else { a = h4 - h3; b = h3 + h4 - h5; c = h5 - h4 }
        }
        return a * fx + b * fy + c
    }

    private func grid(map: Int64, gx: Int, gy: Int) -> Grid? {
        let name = String(format: "%03d%02d%02d.map", Int(map), gx, gy)
        lock.lock()
        if let g = grids[name] { lock.unlock(); return g }
        lock.unlock()
        let g = Self.parse(folder.appendingPathComponent(name))
        lock.lock(); grids[name] = g; lock.unlock()
        return g
    }

    static func parse(_ url: URL) -> Grid? {
        guard let d = try? Data(contentsOf: url), d.count >= 44, d.prefix(4) == Data("MAPS".utf8), d.u32(4) == 9 else { return nil }
        let off = Int(d.u32(20))
        guard off > 0, off + 16 <= d.count, d.prefix(off + 4).suffix(4) == Data("MHGT".utf8) else { return nil }
        let flags = d.u32(off + 4)
        let base = d.f32(off + 8), maxH = d.f32(off + 12)
        if flags & 1 != 0 { return Grid(v9: [], v8: [], flat: base) }
        var p = off + 16
        func read(_ n: Int) -> [Float] {
            var out = [Float](repeating: 0, count: n)
            if flags & 2 != 0 {
                let m = (maxH - base) / 65535
                for i in 0..<n { out[i] = Float(d.u16(p + i * 2)) * m + base }
                p += n * 2
            } else if flags & 4 != 0 {
                let m = (maxH - base) / 255
                for i in 0..<n { out[i] = Float(d[p + i]) * m + base }
                p += n
            } else {
                for i in 0..<n { out[i] = d.f32(p + i * 4) }
                p += n * 4
            }
            return out
        }
        let need = flags & 2 != 0 ? (129 * 129 + 128 * 128) * 2 : (flags & 4 != 0 ? 129 * 129 + 128 * 128 : (129 * 129 + 128 * 128) * 4)
        guard p + need <= d.count else { return nil }
        let v9 = read(129 * 129), v8 = read(128 * 128)
        return Grid(v9: v9, v8: v8, flat: nil)
    }
}
