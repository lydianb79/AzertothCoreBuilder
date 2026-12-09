import Foundation
import Network
import CryptoKit
import Security

/// A small, dependency-free MySQL / MariaDB client implementing the text protocol.
/// Supports mysql_native_password and caching_sha2_password (fast + full auth via RSA).
actor MySQLConnection {
    struct Config: Sendable, Hashable {
        var host: String
        var port: Int
        var user: String
        var password: String
        var database: String?
        var timeout: TimeInterval = 10
    }

    private let config: Config
    private var connection: NWConnection?
    private var buffer = Data()
    private var sequence: UInt8 = 0
    private let queue = DispatchQueue(label: "mysql.connection")
    private(set) var serverVersion = ""
    private(set) var isOpen = false

    // Serializes commands so concurrent callers never interleave packets.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    // Capability flags
    private static let CLIENT_LONG_PASSWORD: UInt32 = 0x1
    private static let CLIENT_LONG_FLAG: UInt32 = 0x4
    private static let CLIENT_CONNECT_WITH_DB: UInt32 = 0x8
    private static let CLIENT_PROTOCOL_41: UInt32 = 0x200
    private static let CLIENT_TRANSACTIONS: UInt32 = 0x2000
    private static let CLIENT_SECURE_CONNECTION: UInt32 = 0x8000
    private static let CLIENT_MULTI_STATEMENTS: UInt32 = 0x10000
    private static let CLIENT_MULTI_RESULTS: UInt32 = 0x20000
    private static let CLIENT_PLUGIN_AUTH: UInt32 = 0x80000
    private static let CLIENT_PLUGIN_AUTH_LENENC: UInt32 = 0x200000

    private static let SERVER_MORE_RESULTS_EXISTS: UInt16 = 0x0008

    init(config: Config) { self.config = config }

    // MARK: - Public API

    func open() async throws {
        let conn = NWConnection(host: NWEndpoint.Host(config.host),
                                port: NWEndpoint.Port(integerLiteral: UInt16(clamping: config.port)),
                                using: .tcp)
        connection = conn
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let resumed = ResumeOnce()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.claim() { cont.resume() }
                case .failed(let err):
                    if resumed.claim() { cont.resume(throwing: err) }
                case .waiting(let err):
                    if resumed.claim() { conn.cancel(); cont.resume(throwing: err) }
                case .cancelled:
                    if resumed.claim() { cont.resume(throwing: MySQLError(code: 0, sqlState: "", message: "Connection cancelled")) }
                default: break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + config.timeout) {
                if resumed.claim() {
                    conn.cancel()
                    cont.resume(throwing: MySQLError(code: 0, sqlState: "", message: "Timed out connecting to \(self.config.host):\(self.config.port)"))
                }
            }
        }
        do {
            try await handshake()
            isOpen = true
        } catch {
            close()
            throw error
        }
    }

    func close() {
        if isOpen, let connection {
            // COM_QUIT
            var p = Data([0x01]); _ = p.count
            sequence = 0
            let packet = framePacket(&p)
            connection.send(content: packet, completion: .idempotent)
        }
        connection?.cancel()
        connection = nil
        isOpen = false
    }

    /// Run one or more SQL statements. Returns all results (one per statement).
    @discardableResult
    func execute(_ sql: String) async throws -> [SQLResult] {
        await acquire()
        defer { release() }
        guard isOpen else { throw MySQLError(code: 0, sqlState: "", message: "Not connected") }
        sequence = 0
        var payload = Data([0x03])
        payload.append(Data(sql.utf8))
        try await sendPacket(payload)
        var results: [SQLResult] = []
        while true {
            let (result, more) = try await readResult()
            results.append(result)
            if !more { break }
        }
        return results
    }

    /// Convenience: the first result of a single statement.
    func query(_ sql: String) async throws -> SQLResult {
        try await execute(sql).first ?? SQLResult()
    }

    func ping() async -> Bool {
        do { _ = try await query("SELECT 1"); return true } catch { return false }
    }

    // MARK: - Serialization

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    // MARK: - Handshake / Auth

    private func handshake() async throws {
        sequence = 0
        let greeting = try await readPacket()
        guard let first = greeting.first else { throw protocolError("Empty greeting") }
        if first == 0xFF { throw parseError(greeting) }
        guard first == 10 else { throw protocolError("Unsupported protocol version \(first)") }

        var r = PacketReader(greeting)
        _ = r.u8()
        serverVersion = r.nulString()
        _ = r.u32() // connection id
        var nonce = r.bytes(8)
        _ = r.u8()
        let capLow = UInt32(r.u16())
        _ = r.u8() // charset
        _ = r.u16() // status
        let capHigh = UInt32(r.u16())
        let serverCaps = capLow | (capHigh << 16)
        let authDataLen = Int(r.u8())
        r.skip(10)
        if serverCaps & Self.CLIENT_SECURE_CONNECTION != 0 {
            let len = max(13, authDataLen - 8)
            var part2 = r.bytes(len)
            if part2.last == 0 { part2.removeLast() }
            nonce.append(part2)
        }
        var plugin = "mysql_native_password"
        if serverCaps & Self.CLIENT_PLUGIN_AUTH != 0 { plugin = r.nulString() }

        var caps = Self.CLIENT_LONG_PASSWORD | Self.CLIENT_LONG_FLAG | Self.CLIENT_PROTOCOL_41 |
            Self.CLIENT_TRANSACTIONS | Self.CLIENT_SECURE_CONNECTION | Self.CLIENT_MULTI_STATEMENTS |
            Self.CLIENT_MULTI_RESULTS | Self.CLIENT_PLUGIN_AUTH | Self.CLIENT_PLUGIN_AUTH_LENENC
        if let db = config.database, !db.isEmpty { caps |= Self.CLIENT_CONNECT_WITH_DB }
        caps &= serverCaps | Self.CLIENT_CONNECT_WITH_DB

        let authResponse = scramble(plugin: plugin, nonce: nonce)
        var out = Data()
        out.appendLE(caps)
        out.appendLE(UInt32(16 * 1024 * 1024))
        out.append(45) // utf8mb4_general_ci
        out.append(Data(count: 23))
        out.append(Data(config.user.utf8)); out.append(0)
        if caps & Self.CLIENT_PLUGIN_AUTH_LENENC != 0 {
            out.appendLenEnc(UInt64(authResponse.count))
        } else {
            out.append(UInt8(authResponse.count))
        }
        out.append(authResponse)
        if caps & Self.CLIENT_CONNECT_WITH_DB != 0, let db = config.database {
            out.append(Data(db.utf8)); out.append(0)
        }
        out.append(Data(plugin.utf8)); out.append(0)
        try await sendPacket(out)
        try await authLoop(plugin: plugin, nonce: nonce)
    }

    private func authLoop(plugin startPlugin: String, nonce startNonce: Data) async throws {
        var plugin = startPlugin
        var nonce = startNonce
        while true {
            let p = try await readPacket()
            guard let h = p.first else { throw protocolError("Empty auth packet") }
            switch h {
            case 0x00:
                return // OK
            case 0xFF:
                throw parseError(p)
            case 0xFE:
                // Auth switch request
                var r = PacketReader(p)
                _ = r.u8()
                plugin = r.nulString()
                var data = r.rest()
                if data.last == 0 { data.removeLast() }
                nonce = data
                try await sendPacket(scramble(plugin: plugin, nonce: nonce))
            case 0x01:
                // More auth data
                let data = p.dropFirst()
                if plugin == "caching_sha2_password", data.count == 1 {
                    if data.first == 0x03 { continue } // fast auth success; OK follows
                    if data.first == 0x04 {
                        // Full authentication: request server RSA public key.
                        try await sendPacket(Data([0x02]))
                        let keyPacket = try await readPacket()
                        if keyPacket.first == 0xFF { throw parseError(keyPacket) }
                        let pem = String(decoding: keyPacket.dropFirst(), as: UTF8.self)
                        let encrypted = try rsaEncryptPassword(pem: pem, nonce: nonce)
                        try await sendPacket(encrypted)
                        continue
                    }
                }
                if plugin == "sha256_password" || (data.count > 1 && String(decoding: data, as: UTF8.self).contains("PUBLIC KEY")) {
                    let pem = String(decoding: data, as: UTF8.self)
                    try await sendPacket(try rsaEncryptPassword(pem: pem, nonce: nonce))
                    continue
                }
                throw protocolError("Unexpected auth data for \(plugin)")
            default:
                throw protocolError("Unexpected auth response 0x\(String(h, radix: 16))")
            }
        }
    }

    private func scramble(plugin: String, nonce: Data) -> Data {
        let pw = Data(config.password.utf8)
        if pw.isEmpty { return Data() }
        switch plugin {
        case "caching_sha2_password":
            let h1 = Data(SHA256.hash(data: pw))
            let h2 = Data(SHA256.hash(data: h1))
            let h3 = Data(SHA256.hash(data: h2 + nonce))
            return Data(zip(h1, h3).map { $0 ^ $1 })
        case "mysql_clear_password":
            return pw + Data([0])
        case "sha256_password":
            return Data([0x01]) // request public key
        default: // mysql_native_password
            let h1 = Data(Insecure.SHA1.hash(data: pw))
            let h2 = Data(Insecure.SHA1.hash(data: h1))
            let h3 = Data(Insecure.SHA1.hash(data: nonce + h2))
            return Data(zip(h1, h3).map { $0 ^ $1 })
        }
    }

    private func rsaEncryptPassword(pem: String, nonce: Data) throws -> Data {
        var pw = Data(config.password.utf8); pw.append(0)
        let n = nonce.isEmpty ? Data([0]) : nonce
        for i in 0..<pw.count { pw[i] ^= n[i % n.count] }
        let b64 = pem.components(separatedBy: "\n")
            .filter { !$0.hasPrefix("-----") }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        guard let der = Data(base64Encoded: b64) else { throw protocolError("Invalid server public key") }
        let pkcs1 = DER.rsaPublicKeyFromSPKI(der) ?? der
        let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &err) else {
            throw protocolError("Could not load server RSA key: \(err?.takeRetainedValue().localizedDescription ?? "?")")
        }
        guard let enc = SecKeyCreateEncryptedData(key, .rsaEncryptionOAEPSHA1, pw as CFData, &err) as Data? else {
            throw protocolError("RSA encryption failed: \(err?.takeRetainedValue().localizedDescription ?? "?")")
        }
        return enc
    }

    // MARK: - Results

    private func readResult() async throws -> (SQLResult, Bool) {
        let first = try await readPacket()
        guard let h = first.first else { throw protocolError("Empty response") }
        if h == 0xFF { throw parseError(first) }
        if h == 0x00 {
            var r = PacketReader(first)
            _ = r.u8()
            var res = SQLResult()
            res.affectedRows = r.lenEnc()
            res.lastInsertID = r.lenEnc()
            let status = r.u16()
            _ = r.u16()
            res.info = String(decoding: r.rest(), as: UTF8.self)
            return (res, status & Self.SERVER_MORE_RESULTS_EXISTS != 0)
        }
        if h == 0xFB { throw protocolError("LOCAL INFILE is not supported") }

        var r = PacketReader(first)
        let count = Int(r.lenEnc())
        var res = SQLResult()
        res.columns.reserveCapacity(count)
        for _ in 0..<count {
            let p = try await readPacket()
            var c = PacketReader(p)
            _ = c.lenEncString() // catalog
            _ = c.lenEncString() // schema
            let table = c.lenEncString()
            _ = c.lenEncString() // org table
            let name = c.lenEncString()
            _ = c.lenEncString() // org name
            _ = c.lenEnc()
            _ = c.u16() // charset
            _ = c.u32() // length
            let type = c.u8()
            let flags = c.u16()
            res.columns.append(SQLColumn(name: name, table: table, type: type, flags: flags))
        }
        // EOF after column definitions
        let eof = try await readPacket()
        if eof.first == 0xFF { throw parseError(eof) }

        var more = false
        while true {
            let p = try await readPacket()
            if p.first == 0xFE && p.count < 9 {
                var e = PacketReader(p); _ = e.u8(); _ = e.u16()
                let status = e.u16()
                more = status & Self.SERVER_MORE_RESULTS_EXISTS != 0
                break
            }
            if p.first == 0xFF { throw parseError(p) }
            var row = PacketReader(p)
            var values: [SQLValue] = []
            values.reserveCapacity(count)
            for i in 0..<count {
                if row.peek() == 0xFB { _ = row.u8(); values.append(.null); continue }
                let bytes = row.lenEncBytes()
                values.append(Self.decode(bytes, column: res.columns[i]))
            }
            res.rows.append(values)
        }
        return (res, more)
    }

    private static func decode(_ bytes: Data, column: SQLColumn) -> SQLValue {
        let s = String(data: bytes, encoding: .utf8) ?? String(decoding: bytes, as: UTF8.self)
        switch column.type {
        case 1, 2, 3, 8, 9, 13, 16: // tiny, short, long, longlong, int24, year, bit
            if let v = Int64(s) { return .integer(v) }
            if let u = UInt64(s) { return .integer(Int64(bitPattern: u)) }
            return .text(s)
        case 0, 4, 5, 246: // decimal, float, double, newdecimal
            return Double(s).map(SQLValue.double) ?? .text(s)
        default:
            return .text(s)
        }
    }

    // MARK: - Packet IO

    private func framePacket(_ payload: inout Data) -> Data {
        var out = Data()
        var offset = 0
        repeat {
            let chunk = min(0xFFFFFF, payload.count - offset)
            out.append(UInt8(chunk & 0xFF)); out.append(UInt8((chunk >> 8) & 0xFF)); out.append(UInt8((chunk >> 16) & 0xFF))
            out.append(sequence); sequence &+= 1
            out.append(payload.subdata(in: offset..<(offset + chunk)))
            offset += chunk
            if chunk < 0xFFFFFF { break }
        } while true
        return out
    }

    private func sendPacket(_ payload: Data) async throws {
        guard let connection else { throw protocolError("Not connected") }
        var p = payload
        let data = framePacket(&p)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
    }

    private func readPacket() async throws -> Data {
        var payload = Data()
        while true {
            try await fill(4)
            let len = Int(buffer[buffer.startIndex]) | Int(buffer[buffer.startIndex + 1]) << 8 | Int(buffer[buffer.startIndex + 2]) << 16
            sequence = buffer[buffer.startIndex + 3] &+ 1
            try await fill(4 + len)
            payload.append(buffer.subdata(in: (buffer.startIndex + 4)..<(buffer.startIndex + 4 + len)))
            buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + 4 + len))
            if len < 0xFFFFFF { return payload }
        }
    }

    private func fill(_ count: Int) async throws {
        while buffer.count < count {
            guard let connection else { throw protocolError("Not connected") }
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
                    if let error { cont.resume(throwing: error); return }
                    if let data, !data.isEmpty { cont.resume(returning: data); return }
                    if isComplete { cont.resume(throwing: MySQLError(code: 0, sqlState: "", message: "Server closed the connection")); return }
                    cont.resume(returning: Data())
                }
            }
            if chunk.isEmpty { continue }
            buffer.append(chunk)
        }
    }

    private func protocolError(_ msg: String) -> MySQLError { MySQLError(code: 0, sqlState: "", message: msg) }

    private func parseError(_ p: Data) -> MySQLError {
        var r = PacketReader(p)
        _ = r.u8()
        let code = r.u16()
        var state = ""
        if r.peek() == UInt8(ascii: "#") { _ = r.u8(); state = String(decoding: r.bytes(5), as: UTF8.self) }
        return MySQLError(code: code, sqlState: state, message: String(decoding: r.rest(), as: UTF8.self))
    }
}

// MARK: - Helpers

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

struct PacketReader {
    private let data: Data
    private var pos: Int
    init(_ data: Data) { self.data = data; self.pos = data.startIndex }

    var isAtEnd: Bool { pos >= data.endIndex }
    func peek() -> UInt8? { pos < data.endIndex ? data[pos] : nil }
    mutating func skip(_ n: Int) { pos = min(data.endIndex, pos + n) }
    mutating func u8() -> UInt8 { guard pos < data.endIndex else { return 0 }; defer { pos += 1 }; return data[pos] }
    mutating func u16() -> UInt16 { UInt16(u8()) | UInt16(u8()) << 8 }
    mutating func u24() -> UInt32 { UInt32(u8()) | UInt32(u8()) << 8 | UInt32(u8()) << 16 }
    mutating func u32() -> UInt32 { UInt32(u16()) | UInt32(u16()) << 16 }
    mutating func u64() -> UInt64 { UInt64(u32()) | UInt64(u32()) << 32 }
    mutating func bytes(_ n: Int) -> Data {
        let end = min(data.endIndex, pos + n)
        defer { pos = end }
        return data.subdata(in: pos..<end)
    }
    mutating func rest() -> Data { bytes(data.endIndex - pos) }
    mutating func nulString() -> String {
        var end = pos
        while end < data.endIndex && data[end] != 0 { end += 1 }
        let s = String(decoding: data.subdata(in: pos..<end), as: UTF8.self)
        pos = min(data.endIndex, end + 1)
        return s
    }
    mutating func lenEnc() -> UInt64 {
        let b = u8()
        switch b {
        case 0xFC: return UInt64(u16())
        case 0xFD: return UInt64(u24())
        case 0xFE: return u64()
        default: return UInt64(b)
        }
    }
    mutating func lenEncBytes() -> Data { bytes(Int(lenEnc())) }
    mutating func lenEncString() -> String { String(decoding: lenEncBytes(), as: UTF8.self) }
}

extension Data {
    mutating func appendLE(_ v: UInt32) {
        append(UInt8(v & 0xFF)); append(UInt8((v >> 8) & 0xFF)); append(UInt8((v >> 16) & 0xFF)); append(UInt8((v >> 24) & 0xFF))
    }
    mutating func appendLenEnc(_ v: UInt64) {
        if v < 251 { append(UInt8(v)) }
        else if v < 1 << 16 { append(0xFC); append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
        else if v < 1 << 24 { append(0xFD); append(UInt8(v & 0xFF)); append(UInt8((v >> 8) & 0xFF)); append(UInt8(v >> 16)) }
        else { append(0xFE); for i in 0..<8 { append(UInt8((v >> (8 * UInt64(i))) & 0xFF)) } }
    }
}

/// Minimal DER walker to extract a PKCS#1 RSAPublicKey from a SubjectPublicKeyInfo.
enum DER {
    static func rsaPublicKeyFromSPKI(_ der: Data) -> Data? {
        var idx = der.startIndex
        func readTL() -> (tag: UInt8, len: Int)? {
            guard idx < der.endIndex else { return nil }
            let tag = der[idx]; idx += 1
            guard idx < der.endIndex else { return nil }
            var len = Int(der[idx]); idx += 1
            if len & 0x80 != 0 {
                let n = len & 0x7F
                len = 0
                for _ in 0..<n { guard idx < der.endIndex else { return nil }; len = (len << 8) | Int(der[idx]); idx += 1 }
            }
            return (tag, len)
        }
        guard let outer = readTL(), outer.tag == 0x30 else { return nil }
        guard let alg = readTL(), alg.tag == 0x30 else { return nil }
        idx += alg.len
        guard let bits = readTL(), bits.tag == 0x03 else { return nil }
        idx += 1 // unused bits byte
        let end = idx + bits.len - 1
        guard end <= der.endIndex else { return nil }
        return der.subdata(in: idx..<end)
    }
}
