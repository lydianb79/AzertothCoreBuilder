import Foundation

/// Read-only reader for Blizzard MPQ archives (format v1/v2, as used by WoW 3.3.5a).
/// Supports encrypted tables/files and zlib / bzip2 / PKWARE-implode sector compression.
final class MPQArchive: @unchecked Sendable {
    let url: URL
    private let data: Data
    private let base: Int
    private let sectorSize: Int
    private var hashTable: [UInt32] = []   // 4 × UInt32 per entry
    private var blockTable: [UInt32] = []  // 4 × UInt32 per entry
    private var hiBlock: [UInt16] = []
    private let lock = NSLock()

    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    init(url: URL) throws {
        self.url = url
        data = try Data(contentsOf: url, options: .alwaysMapped)
        // Header may be preceded by user data; search 512-byte aligned.
        var off = 0
        var found = -1
        while off + 32 <= data.count && off < 64 * 1024 * 1024 {
            let magic = data.u32(off)
            if magic == 0x1A51504D { found = off; break }           // 'MPQ\x1A'
            if magic == 0x1B51504D { off = Int(data.u32(off + 8)); continue } // user data → header offset
            off += 512
        }
        guard found >= 0 else { throw Failure(message: "Not an MPQ archive: \(url.lastPathComponent)") }
        base = found
        let version = Int(data.u16(base + 12))
        sectorSize = 512 << Int(data.u16(base + 14))
        var hashOffset = Int(data.u32(base + 16))
        var blockOffset = Int(data.u32(base + 20))
        let hashCount = Int(data.u32(base + 24))
        let blockCount = Int(data.u32(base + 28))
        var hiBlockOffset = 0
        if version >= 1 {
            hiBlockOffset = Int(data.u64(base + 32))
            hashOffset |= Int(data.u16(base + 40)) << 32
            blockOffset |= Int(data.u16(base + 42)) << 32
        }
        hashTable = Self.readTable(data, at: base + hashOffset, count: hashCount * 4, key: MPQCrypto.hash("(hash table)", 3))
        blockTable = Self.readTable(data, at: base + blockOffset, count: blockCount * 4, key: MPQCrypto.hash("(block table)", 3))
        if hiBlockOffset > 0 {
            hiBlock = (0..<blockCount).map { data.u16(base + hiBlockOffset + $0 * 2) }
        }
    }

    private static func readTable(_ d: Data, at off: Int, count: Int, key: UInt32) -> [UInt32] {
        guard off >= 0, off + count * 4 <= d.count else { return [] }
        var t = (0..<count).map { d.u32(off + $0 * 4) }
        MPQCrypto.decrypt(&t, key: key)
        return t
    }

    /// Block index for a file name, or nil.
    func blockIndex(_ name: String) -> Int? {
        let n = hashTable.count / 4
        guard n > 0 else { return nil }
        let start = Int(MPQCrypto.hash(name, 0)) & (n - 1)
        let a = MPQCrypto.hash(name, 1), b = MPQCrypto.hash(name, 2)
        var i = start
        repeat {
            let e = i * 4
            let block = hashTable[e + 3]
            if block == 0xFFFFFFFF { return nil }
            if hashTable[e] == a && hashTable[e + 1] == b && block != 0xFFFFFFFE { return Int(block) }
            i = (i + 1) & (n - 1)
        } while i != start
        return nil
    }

    func contains(_ name: String) -> Bool { blockIndex(name).map(exists) ?? false }

    private func exists(_ block: Int) -> Bool {
        guard block * 4 + 3 < blockTable.count else { return false }
        let flags = blockTable[block * 4 + 3]
        return flags & 0x80000000 != 0 && flags & 0x02000000 == 0
    }

    /// Whether the archive holds a deletion marker for this file (hides it in lower archives).
    func isDeleted(_ name: String) -> Bool {
        guard let b = blockIndex(name), b * 4 + 3 < blockTable.count else { return false }
        return blockTable[b * 4 + 3] & 0x02000000 != 0
    }

    func read(_ name: String) throws -> Data? {
        guard let b = blockIndex(name), exists(b) else { return nil }
        let e = b * 4
        var offset = Int(blockTable[e])
        if b < hiBlock.count { offset |= Int(hiBlock[b]) << 32 }
        let packed = Int(blockTable[e + 1]), size = Int(blockTable[e + 2]), flags = blockTable[e + 3]
        let start = base + offset
        guard start + packed <= data.count else { throw Failure(message: "Corrupt block for \(name)") }
        let compressed = flags & 0x200 != 0, imploded = flags & 0x100 != 0
        let encrypted = flags & 0x10000 != 0
        var key: UInt32 = 0
        if encrypted {
            let fileName = name.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? name
            key = MPQCrypto.hash(fileName, 3)
            if flags & 0x20000 != 0 { key = (key &+ UInt32(truncatingIfNeeded: offset)) ^ UInt32(truncatingIfNeeded: size) }
        }

        // Single unit or uncompressed contiguous file
        if flags & 0x01000000 != 0 {
            var raw = data.subdata(in: start..<(start + packed))
            if encrypted { MPQCrypto.decrypt(&raw, key: key) }
            if (compressed || imploded) && packed < size { return try decompress(raw, size: size, imploded: imploded && !compressed) }
            return raw
        }
        if !compressed && !imploded {
            var raw = data.subdata(in: start..<(start + size))
            if encrypted { MPQCrypto.decryptSectors(&raw, key: key, sectorSize: sectorSize) }
            return raw
        }

        let sectors = (size + sectorSize - 1) / sectorSize
        var table = (0...sectors).map { data.u32(start + $0 * 4) }
        if encrypted { MPQCrypto.decrypt(&table, key: key &- 1) }
        var out = Data(capacity: size)
        for s in 0..<sectors {
            let from = start + Int(table[s]), to = start + Int(table[s + 1])
            guard from <= to, to <= data.count else { throw Failure(message: "Corrupt sector table for \(name)") }
            var chunk = data.subdata(in: from..<to)
            if encrypted { MPQCrypto.decrypt(&chunk, key: key &+ UInt32(s)) }
            let expected = min(sectorSize, size - s * sectorSize)
            if chunk.count < expected {
                out.append(try decompress(chunk, size: expected, imploded: imploded && !compressed))
            } else {
                out.append(chunk)
            }
        }
        return out
    }

    private func decompress(_ d: Data, size: Int, imploded: Bool) throws -> Data {
        if imploded { return try PKWareExplode.explode(d, size: size) }
        guard let mask = d.first else { return d }
        var payload = d.dropFirst()
        // Only the codecs WoW 3.3.5a uses for game assets
        if mask & 0x10 != 0 { payload = try Codecs.bzip2(Data(payload), size: size)[...] }
        if mask & 0x08 != 0 { payload = try PKWareExplode.explode(Data(payload), size: size)[...] }
        if mask & 0x02 != 0 { payload = try Codecs.zlib(Data(payload), size: size)[...] }
        if mask & ~UInt8(0x1A) != 0 { throw Failure(message: "Unsupported MPQ compression 0x\(String(mask, radix: 16))") }
        return Data(payload)
    }
}

/// An ordered set of archives where later (patch) archives override earlier ones.
final class MPQChain: @unchecked Sendable {
    let archives: [MPQArchive]   // lowest priority first
    let folder: URL
    /// Files in memory that win over every archive (patch previews); keys lowercased with backslashes
    let overlay: [String: Data]

    init(archives: [MPQArchive], folder: URL, overlay: [String: Data] = [:]) {
        self.archives = archives
        self.folder = folder
        self.overlay = overlay
    }

    private static func key(_ name: String) -> String { name.replacingOccurrences(of: "/", with: "\\").lowercased() }

    /// The same archives with some files replaced in memory.
    func withOverlay(_ files: [String: Data]) -> MPQChain {
        var o = overlay
        for (k, v) in files { o[Self.key(k)] = v }
        return MPQChain(archives: archives, folder: folder, overlay: o)
    }

    /// Reads a file ignoring one archive (e.g. our own installed patch, to get the original).
    func read(_ name: String, excluding fileName: String) -> Data? {
        for a in archives.reversed() where a.url.lastPathComponent.caseInsensitiveCompare(fileName) != .orderedSame {
            if a.isDeleted(name) { return nil }
            if a.contains(name) { return try? a.read(name) }
        }
        return nil
    }

    /// Opens a WoW 3.3.5a `Data` folder (or the client folder containing it) in the client's load order.
    static func open(_ folder: URL) throws -> MPQChain {
        let fm = FileManager.default
        var dataDir = folder
        if fm.fileExists(atPath: folder.appendingPathComponent("Data").path) { dataDir = folder.appendingPathComponent("Data") }
        let files = (try? fm.contentsOfDirectory(atPath: dataDir.path)) ?? []
        let mpqs = files.filter { $0.lowercased().hasSuffix(".mpq") }
        guard !mpqs.isEmpty else { throw MPQArchive.Failure(message: "No .MPQ files in \(dataDir.path)") }
        // Client load order (lowest → highest priority):
        //   base (common, common-2, expansion, lichking) → locale base → patch, patch-2, patch-3
        //   → locale patches (patch-xxXX, -2, -3) → custom patches (patch-4…9, patch-a…z).
        // Note: plain alphabetical order is wrong ("patch-enUS.MPQ" would sort after "patch-enUS-3.MPQ").
        func patchIndex(_ file: String, prefix: String) -> Int? {
            let l = file.lowercased()
            guard l.hasPrefix(prefix), l.hasSuffix(".mpq") else { return nil }
            let mid = l.dropFirst(prefix.count).dropLast(4)          // "", "-2", "-a"
            if mid.isEmpty { return 1 }
            guard mid.hasPrefix("-"), mid.count == 2, let c = mid.last else { return nil }
            if let n = c.wholeNumberValue { return n }
            return 10 + Int(c.asciiValue ?? 0) - 97                  // letters after digits
        }
        let baseOrder = ["common.mpq", "common-2.mpq", "expansion.mpq", "lichking.mpq"]
        let base = baseOrder.compactMap { b in mpqs.first { $0.lowercased() == b } }.map { dataDir.appendingPathComponent($0) }
        let patches = mpqs.compactMap { f in patchIndex(f, prefix: "patch").map { ($0, f) } }.sorted { $0.0 < $1.0 }
        let standardPatches = patches.filter { $0.0 <= 3 }.map { dataDir.appendingPathComponent($0.1) }
        let customPatches = patches.filter { $0.0 > 3 }.map { dataDir.appendingPathComponent($0.1) }
        var localeBase: [URL] = [], localePatches: [URL] = []
        if let locale = files.first(where: { $0.count == 4 && fm.fileExists(atPath: dataDir.appendingPathComponent($0).appendingPathComponent("locale-\($0).MPQ").path) }) {
            let ld = dataDir.appendingPathComponent(locale)
            let lf = ((try? fm.contentsOfDirectory(atPath: ld.path)) ?? []).filter { $0.lowercased().hasSuffix(".mpq") && !$0.lowercased().hasPrefix("backup") }
            localeBase = lf.filter { !$0.lowercased().hasPrefix("patch") }.sorted().map { ld.appendingPathComponent($0) }
            localePatches = lf.compactMap { f in patchIndex(f, prefix: "patch-\(locale.lowercased())").map { ($0, f) } }
                .sorted { $0.0 < $1.0 }.map { ld.appendingPathComponent($0.1) }
        }
        let others = mpqs.filter { f in !baseOrder.contains(f.lowercased()) && patchIndex(f, prefix: "patch") == nil }.sorted().map { dataDir.appendingPathComponent($0) }
        let paths = base + others + localeBase + standardPatches + localePatches + customPatches
        let opened = paths.compactMap { try? MPQArchive(url: $0) }
        guard !opened.isEmpty else { throw MPQArchive.Failure(message: "Could not open any MPQ archive in \(dataDir.path)") }
        return MPQChain(archives: opened, folder: dataDir)
    }

    func read(_ name: String) -> Data? {
        if !overlay.isEmpty, let d = overlay[Self.key(name)] { return d }
        for a in archives.reversed() {
            if a.isDeleted(name) { return nil }
            if a.contains(name) { return try? a.read(name) }
        }
        return nil
    }

    func contains(_ name: String) -> Bool {
        if !overlay.isEmpty, overlay[Self.key(name)] != nil { return true }
        return archives.reversed().contains { $0.contains(name) }
    }
}

// MARK: - Crypto

enum MPQCrypto {
    static let table: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 0x500)
        var seed: UInt32 = 0x00100001
        for i1 in 0..<0x100 {
            var i2 = i1
            for _ in 0..<5 {
                seed = (seed &* 125 &+ 3) % 0x2AAAAB
                let t1 = (seed & 0xFFFF) << 16
                seed = (seed &* 125 &+ 3) % 0x2AAAAB
                let t2 = seed & 0xFFFF
                t[i2] = t1 | t2
                i2 += 0x100
            }
        }
        return t
    }()

    static func hash(_ s: String, _ type: UInt32) -> UInt32 {
        var seed1: UInt32 = 0x7FED7FED, seed2: UInt32 = 0xEEEEEEEE
        for c in s.uppercased().replacingOccurrences(of: "/", with: "\\").utf8 {
            let v = table[Int(type << 8) + Int(c)]
            seed1 = v ^ (seed1 &+ seed2)
            seed2 = UInt32(c) &+ seed1 &+ seed2 &+ (seed2 << 5) &+ 3
        }
        return seed1
    }

    static func decrypt(_ d: inout [UInt32], key: UInt32) {
        var seed1 = key, seed2: UInt32 = 0xEEEEEEEE
        for i in d.indices {
            seed2 = seed2 &+ table[0x400 + Int(seed1 & 0xFF)]
            let ch = d[i] ^ (seed1 &+ seed2)
            seed1 = ((~seed1 << 0x15) &+ 0x11111111) | (seed1 >> 0x0B)
            seed2 = ch &+ seed2 &+ (seed2 << 5) &+ 3
            d[i] = ch
        }
    }

    static func decrypt(_ d: inout Data, key: UInt32) {
        let n = d.count / 4
        guard n > 0 else { return }
        var words = (0..<n).map { d.u32(d.startIndex + $0 * 4) }
        decrypt(&words, key: key)
        d.withUnsafeMutableBytes { raw in
            for i in 0..<n { raw.storeBytes(of: words[i].littleEndian, toByteOffset: i * 4, as: UInt32.self) }
        }
    }

    static func decryptSectors(_ d: inout Data, key: UInt32, sectorSize: Int) {
        var out = Data()
        var s = 0
        while s * sectorSize < d.count {
            var chunk = d.subdata(in: (d.startIndex + s * sectorSize)..<min(d.endIndex, d.startIndex + (s + 1) * sectorSize))
            decrypt(&chunk, key: key &+ UInt32(s))
            out.append(chunk)
            s += 1
        }
        d = out
    }
}

// MARK: - Codecs (system zlib / bzip2 loaded dynamically, no bridging header needed)

enum Codecs {
    private typealias ZUncompress = @convention(c) (UnsafeMutablePointer<UInt8>, UnsafeMutablePointer<UInt>, UnsafePointer<UInt8>, UInt) -> Int32
    private typealias BZDecompress = @convention(c) (UnsafeMutablePointer<CChar>, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<CChar>, UInt32, Int32, Int32) -> Int32

    private static let zUncompress: ZUncompress? = {
        guard let h = dlopen("/usr/lib/libz.1.dylib", RTLD_NOW), let s = dlsym(h, "uncompress") else { return nil }
        return unsafeBitCast(s, to: ZUncompress.self)
    }()
    private static let bzDecompress: BZDecompress? = {
        guard let h = dlopen("/usr/lib/libbz2.1.0.dylib", RTLD_NOW), let s = dlsym(h, "BZ2_bzBuffToBuffDecompress") else { return nil }
        return unsafeBitCast(s, to: BZDecompress.self)
    }()

    static func zlib(_ d: Data, size: Int) throws -> Data {
        guard let f = zUncompress else { throw MPQArchive.Failure(message: "zlib unavailable") }
        var out = Data(count: size)
        var len = UInt(size)
        let rc = out.withUnsafeMutableBytes { o in
            d.withUnsafeBytes { i in f(o.bindMemory(to: UInt8.self).baseAddress!, &len, i.bindMemory(to: UInt8.self).baseAddress!, UInt(d.count)) }
        }
        guard rc == 0 else { throw MPQArchive.Failure(message: "zlib error \(rc)") }
        return out.prefix(Int(len))
    }

    static func bzip2(_ d: Data, size: Int) throws -> Data {
        guard let f = bzDecompress else { throw MPQArchive.Failure(message: "bzip2 unavailable") }
        var out = Data(count: size)
        var len = UInt32(size)
        var input = d
        let rc = out.withUnsafeMutableBytes { o in
            input.withUnsafeMutableBytes { i in
                f(o.bindMemory(to: CChar.self).baseAddress!, &len, i.bindMemory(to: CChar.self).baseAddress!, UInt32(d.count), 0, 0)
            }
        }
        guard rc == 0 else { throw MPQArchive.Failure(message: "bzip2 error \(rc)") }
        return out.prefix(Int(len))
    }
}

// MARK: - PKWARE Data Compression Library "explode"

enum PKWareExplode {
    private static let lenBits: [UInt8] = [3, 2, 3, 3, 4, 4, 4, 5, 5, 5, 5, 6, 6, 6, 7, 7]
    private static let lenCode: [UInt8] = [5, 3, 1, 6, 10, 2, 12, 20, 4, 24, 8, 48, 16, 32, 64, 0]
    private static let exLenBits: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8]
    private static let lenBase: [UInt16] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 14, 22, 38, 70, 134, 262]
    private static let distBits: [UInt8] = [2, 4, 4, 5, 5, 5, 5, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
                                            7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8]
    private static let distCode: [UInt8] = [0x03, 0x0D, 0x05, 0x19, 0x09, 0x11, 0x01, 0x3E, 0x1E, 0x2E, 0x0E, 0x36, 0x16, 0x26, 0x06, 0x3A,
                                            0x1A, 0x2A, 0x0A, 0x32, 0x12, 0x22, 0x42, 0x02, 0x7C, 0x3C, 0x5C, 0x1C, 0x6C, 0x2C, 0x4C, 0x0C,
                                            0x74, 0x34, 0x54, 0x14, 0x64, 0x24, 0x44, 0x04, 0x78, 0x38, 0x58, 0x18, 0x68, 0x28, 0x48, 0x08,
                                            0xF0, 0x70, 0xB0, 0x30, 0xD0, 0x50, 0x90, 0x10, 0xE0, 0x60, 0xA0, 0x20, 0xC0, 0x40, 0x80, 0x00]

    private struct Bits {
        let d: [UInt8]; var pos = 0; var buf: UInt32 = 0; var cnt = 0
        init(_ d: [UInt8], start: Int) { self.d = d; pos = start }
        mutating func need(_ n: Int) -> Bool {
            while cnt < n { guard pos < d.count else { return false }; buf |= UInt32(d[pos]) << cnt; pos += 1; cnt += 8 }
            return true
        }
        mutating func get(_ n: Int) -> UInt32? {
            guard need(n) else { return nil }
            let v = buf & ((1 << n) - 1); buf >>= n; cnt -= n; return v
        }
        /// Reads a code of up to `max` bits matching one of `codes` (LSB-first) with given lengths.
        mutating func decode(_ codes: [UInt8], _ lens: [UInt8]) -> Int? {
            let maxLen = Int(lens.max() ?? 8)
            _ = need(maxLen)
            for (i, l) in lens.enumerated() {
                let mask = UInt32((1 << Int(l)) - 1)
                if Int(l) <= cnt && (buf & mask) == UInt32(codes[i]) { buf >>= UInt32(l); cnt -= Int(l); return i }
            }
            return nil
        }
    }

    static func explode(_ data: Data, size: Int) throws -> Data {
        let d = [UInt8](data)
        guard d.count > 2 else { throw MPQArchive.Failure(message: "implode: too short") }
        let literalCoded = d[0] != 0
        let dictBits = Int(d[1])
        guard !literalCoded, (4...6).contains(dictBits) else { throw MPQArchive.Failure(message: "implode: unsupported mode") }
        var bits = Bits(d, start: 2)
        var out = [UInt8](); out.reserveCapacity(size)
        while out.count < size {
            guard let flag = bits.get(1) else { break }
            if flag == 0 {
                guard let b = bits.get(8) else { break }
                out.append(UInt8(b))
            } else {
                guard let li = bits.decode(lenCode, lenBits) else { break }
                var len = Int(lenBase[li])
                if exLenBits[li] > 0 { guard let e = bits.get(Int(exLenBits[li])) else { break }; len += Int(e) }
                len += 2
                if len == 519 { break }
                guard let di = bits.decode(distCode, distBits) else { break }
                let low = len == 2 ? 2 : dictBits
                guard let lo = bits.get(low) else { break }
                let dist = (di << low) + Int(lo) + 1
                guard dist <= out.count else { throw MPQArchive.Failure(message: "implode: bad distance") }
                for _ in 0..<len { out.append(out[out.count - dist]) }
            }
        }
        return Data(out.prefix(size))
    }
}

// MARK: - Little-endian helpers

extension Data {
    @inline(__always) func u16(_ o: Int) -> UInt16 {
        withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: o - startIndex, as: UInt16.self)) }
    }
    @inline(__always) func u32(_ o: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: o - startIndex, as: UInt32.self)) }
    }
    @inline(__always) func u64(_ o: Int) -> UInt64 {
        withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: o - startIndex, as: UInt64.self)) }
    }
    @inline(__always) func f32(_ o: Int) -> Float { Float(bitPattern: u32(o)) }
}
