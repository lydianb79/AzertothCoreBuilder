import Foundation
import CoreGraphics

// Writers for the three client file formats a patch needs: BLP2 textures, DBC tables and MPQ archives.
// Everything they produce is read back by the app's own readers in the tests.

// MARK: - BLP2

enum BLPWriter {
    /// BLP2 with uncompressed 32-bit pixels (BGRA, encoding 3) and a full mip chain. Sizes are rounded to
    /// powers of two (the client needs them), at most `maxSize`.
    static func encode(_ image: CGImage, maxSize: Int = 512, size: (Int, Int)? = nil) -> Data? {
        func pow2(_ v: Int) -> Int { var p = 1; while p < v && p < maxSize { p <<= 1 }; return max(1, min(p, maxSize)) }
        let w = size?.0 ?? pow2(image.width), h = size?.1 ?? pow2(image.height)
        var mips: [Data] = []
        var mw = w, mh = h
        while true {
            guard let px = pixels(image, mw, mh) else { return nil }
            mips.append(px)
            if mw == 1 && mh == 1 || mips.count == 16 { break }
            mw = max(1, mw / 2); mh = max(1, mh / 2)
        }
        var out = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("BLP2".utf8))
        u32(1)                                   // type: BLP
        out.append(contentsOf: [3, 8, 8, 1])     // encoding ARGB8888, alpha depth 8, alpha type, has mips
        u32(w); u32(h)
        let headerSize = 148 + 1024
        var offset = headerSize
        for i in 0..<16 { if i < mips.count { u32(offset); offset += mips[i].count } else { u32(0) } }
        for i in 0..<16 { u32(i < mips.count ? mips[i].count : 0) }
        out.append(Data(count: 1024))            // palette (unused for this encoding)
        for m in mips { out.append(m) }
        return out
    }

    /// BGRA bytes of the image drawn at w × h (straight alpha).
    private static func pixels(_ image: CGImage, _ w: Int, _ h: Int) -> Data? {
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let a = rgba[i * 4 + 3]
            func un(_ c: UInt8) -> UInt8 { a == 0 ? 0 : UInt8(min(255, Int(c) * 255 / Int(a))) }
            out[i * 4] = un(rgba[i * 4 + 2]); out[i * 4 + 1] = un(rgba[i * 4 + 1]); out[i * 4 + 2] = un(rgba[i * 4]); out[i * 4 + 3] = a
        }
        return Data(out)
    }
}

// MARK: - DBC

/// A copy of a DBC table with records added or replaced. New strings go at the end of the string block, so the
/// original records keep their string offsets.
struct DBCWriter {
    let fieldCount: Int
    let recordSize: Int
    private(set) var records: [Data]
    private(set) var strings: Data
    private var index: [UInt32: Int] = [:]

    init(_ f: DBCFile) {
        fieldCount = f.fieldCount
        recordSize = f.recordSize
        let raw = f.recordData
        records = (0..<f.recordCount).map { raw.subdata(in: (raw.startIndex + $0 * f.recordSize)..<(raw.startIndex + ($0 + 1) * f.recordSize)) }
        strings = f.stringData.isEmpty ? Data([0]) : f.stringData
        if recordSize >= 4 { for (i, r) in records.enumerated() { index[Self.u32(r, 0)] = i } }
    }

    static func u32(_ d: Data, _ field: Int) -> UInt32 {
        let o = d.startIndex + field * 4
        return UInt32(d[o]) | UInt32(d[o + 1]) << 8 | UInt32(d[o + 2]) << 16 | UInt32(d[o + 3]) << 24
    }

    func record(id: UInt32) -> Data? { index[id].map { records[$0] } }

    /// Adds a string to the string block and returns its offset.
    mutating func string(_ s: String) -> UInt32 {
        if s.isEmpty { return 0 }
        let o = UInt32(strings.count)
        strings.append(contentsOf: Array(s.utf8)); strings.append(0)
        return o
    }

    static func set(_ d: inout Data, _ field: Int, _ v: UInt32) {
        let o = d.startIndex + field * 4
        d[o] = UInt8(v & 0xFF); d[o + 1] = UInt8((v >> 8) & 0xFF); d[o + 2] = UInt8((v >> 16) & 0xFF); d[o + 3] = UInt8(v >> 24)
    }

    /// Adds a record, or replaces the one with the same ID (field 0).
    mutating func put(_ record: Data) {
        let id = Self.u32(record, 0)
        if let i = index[id] { records[i] = record } else { index[id] = records.count; records.append(record) }
    }

    /// The string at an offset of the string block.
    func string(at offset: UInt32) -> String {
        let o = Int(offset)
        guard o > 0, o < strings.count else { return "" }
        var end = strings.startIndex + o
        while end < strings.endIndex && strings[end] != 0 { end += 1 }
        return String(decoding: strings[(strings.startIndex + o)..<end], as: UTF8.self)
    }

    /// The record as a server table row (the *_dbc tables have one column per DBC field, in order).
    func serverRow(_ record: Data, schema: TableSchema) -> [String: SQLValue] {
        var row: [String: SQLValue] = [:]
        for (i, c) in schema.columns.enumerated() where i < fieldCount {
            let v = Self.u32(record, i)
            if ["varchar", "char", "text", "mediumtext", "tinytext"].contains(c.dataType) { row[c.name] = .text(string(at: v)) }
            else if c.isDecimal { row[c.name] = .double(Double(Float(bitPattern: v))) }
            else if c.isUnsigned { row[c.name] = .integer(Int64(v)) }
            else { row[c.name] = .integer(Int64(Int32(bitPattern: v))) }
        }
        return row
    }

    /// Appends a record as is (tables without an ID column, like CharBaseInfo).
    mutating func append(raw record: Data) { records.append(record) }

    var allRecords: [Data] { records }
    var maxID: UInt32 { records.map { recordSize >= 4 ? Self.u32($0, 0) : 0 }.max() ?? 0 }

    func data() -> Data {
        var out = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("WDBC".utf8))
        u32(records.count); u32(fieldCount); u32(recordSize); u32(strings.count)
        for r in records { out.append(r) }
        out.append(strings)
        return out
    }
}

// MARK: - MPQ

/// Writes an MPQ v1 archive with uncompressed files (the 3.3.5a client reads these like any patch).
enum MPQWriter {
    static func archive(_ files: [(name: String, data: Data)]) -> Data {
        var all = files.map { (name: $0.name.replacingOccurrences(of: "/", with: "\\"), data: $0.data) }
        let listfile = all.map(\.name).joined(separator: "\r\n") + "\r\n(listfile)\r\n"
        all.append(("(listfile)", Data(listfile.utf8)))

        var hashSize = 16
        while hashSize < all.count * 2 { hashSize <<= 1 }
        var body = Data()
        var blocks: [UInt32] = []
        let headerSize = 32
        for f in all {
            let offset = headerSize + body.count
            body.append(f.data)
            blocks += [UInt32(offset), UInt32(f.data.count), UInt32(f.data.count), 0x8000_0000]   // exists, stored
        }
        var hash = [UInt32](repeating: 0xFFFF_FFFF, count: hashSize * 4)
        for (i, f) in all.enumerated() {
            var slot = Int(MPQCrypto.hash(f.name, 0)) & (hashSize - 1)
            while hash[slot * 4 + 3] != 0xFFFF_FFFF { slot = (slot + 1) & (hashSize - 1) }
            hash[slot * 4] = MPQCrypto.hash(f.name, 1)
            hash[slot * 4 + 1] = MPQCrypto.hash(f.name, 2)
            hash[slot * 4 + 2] = 0                       // locale neutral, platform 0
            hash[slot * 4 + 3] = UInt32(i)
        }
        MPQCrypto.encrypt(&hash, key: MPQCrypto.hash("(hash table)", 3))
        MPQCrypto.encrypt(&blocks, key: MPQCrypto.hash("(block table)", 3))

        let hashPos = headerSize + body.count, blockPos = hashPos + hash.count * 4
        let total = blockPos + blocks.count * 4
        var out = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
        u32(0x1A51_504D); u32(UInt32(headerSize)); u32(UInt32(total))
        u16(0); u16(3)                                   // format v1, sector size 512 << 3
        u32(UInt32(hashPos)); u32(UInt32(blockPos)); u32(UInt32(hashSize)); u32(UInt32(all.count))
        out.append(body)
        for v in hash { u32(v) }
        for v in blocks { u32(v) }
        return out
    }
}

extension MPQCrypto {
    /// The inverse of `decrypt`.
    static func encrypt(_ d: inout [UInt32], key: UInt32) {
        var seed1 = key, seed2: UInt32 = 0xEEEEEEEE
        for i in d.indices {
            seed2 = seed2 &+ table[0x400 + Int(seed1 & 0xFF)]
            let plain = d[i]
            d[i] = plain ^ (seed1 &+ seed2)
            seed1 = ((~seed1 << 0x15) &+ 0x11111111) | (seed1 >> 0x0B)
            seed2 = plain &+ seed2 &+ (seed2 << 5) &+ 3
        }
    }
}
