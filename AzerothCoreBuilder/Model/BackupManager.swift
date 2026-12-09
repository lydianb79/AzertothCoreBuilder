import Foundation
import AppKit

/// A backup file in the backups folder.
struct BackupFile: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var database: String
    var created: Date
    var size: Int64
    var tables: Int
    var rows: Int64
}

/// Backs up databases to .sql files (one statement per line, readable and restorable with any MySQL client)
/// and restores them. Uses its own connection, so the app stays usable while it runs.
@MainActor
@Observable
final class BackupManager {
    @ObservationIgnored let app: AppModel
    var folder: URL?
    private(set) var backups: [BackupFile] = []
    var running = false
    var progress: Double = 0
    var status = ""
    var lastError: String?

    static let header = "-- AzerothCore Builder backup"
    private let folderKey = "backups.folderBookmark"

    init(app: AppModel) {
        self.app = app
        if let bm = UserDefaults.standard.data(forKey: folderKey) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bm, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
                _ = url.startAccessingSecurityScopedResource()
                folder = url
            }
        }
        refresh()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use for Backups"
        panel.message = "Choose a folder for database backups."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let bm = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bm, forKey: folderKey)
        }
        _ = url.startAccessingSecurityScopedResource()
        folder = url
        refresh()
    }

    /// Reads the backups folder (newest first).
    func refresh() {
        guard let folder else { backups = []; return }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey])) ?? []
        backups = files.filter { $0.pathExtension == "sql" }.compactMap(Self.info).sorted { $0.created > $1.created }
    }

    /// Database, date and size from a backup's header (other .sql files get their database from the name).
    static func info(_ url: URL) -> BackupFile? {
        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        var db = url.deletingPathExtension().lastPathComponent.components(separatedBy: "_20").first ?? "unknown"
        var created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        var tables = 0
        var rows: Int64 = 0
        if let h = try? FileHandle(forReadingFrom: url), let data = try? h.read(upToCount: 1024), let text = String(data: data, encoding: .utf8) {
            try? h.close()
            for line in text.split(separator: "\n").prefix(8) {
                if line.hasPrefix("-- database: ") { db = String(line.dropFirst(13)) }
                if line.hasPrefix("-- created: "), let d = ISO8601DateFormatter().date(from: String(line.dropFirst(12))) { created = d }
                if line.hasPrefix("-- tables: ") { tables = Int(line.dropFirst(11)) ?? 0 }
                if line.hasPrefix("-- rows: ") { rows = Int64(line.dropFirst(9).trimmingCharacters(in: .whitespaces)) ?? 0 }
            }
        }
        return BackupFile(url: url, database: db, created: created, size: size, tables: tables, rows: rows)
    }

    private func connection(_ database: String?) async throws -> MySQLConnection {
        let p = app.activeProfile
        let c = MySQLConnection(config: .init(host: p.host, port: p.port, user: p.user, password: p.password ?? "", database: database, timeout: 60))
        try await c.open()
        return c
    }

    // MARK: Backup

    /// Writes `<database>_<date>.sql` into the backups folder. Returns the file.
    @discardableResult
    func backup(_ database: String) async throws -> URL {
        guard let folder else { throw MySQLError(code: 0, sqlState: "", message: "Choose a backups folder first") }
        running = true; progress = 0; lastError = nil
        defer { running = false; status = ""; refresh() }
        let conn = try await connection(database)
        defer { Task { await conn.close() } }
        let stamp = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"; return f.string(from: Date()) }()
        let url = folder.appendingPathComponent("\(database)_\(stamp).sql")
        let tmp = folder.appendingPathComponent(".\(database)_\(stamp).sql.partial")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let out = try FileHandle(forWritingTo: tmp)
        var buffer = ""
        func write(_ s: String) throws {
            buffer += s
            if buffer.utf8.count > 1 << 20 { try out.write(contentsOf: Data(buffer.utf8)); buffer = "" }
        }

        status = "Reading table list…"
        let tables = try await conn.query("SELECT TABLE_NAME, TABLE_ROWS FROM information_schema.TABLES WHERE TABLE_SCHEMA = \(SQL.quote(database)) AND TABLE_TYPE = 'BASE TABLE' ORDER BY TABLE_NAME").rows
            .map { (name: $0[0].string, estimate: max(1, $0[1].int ?? 1)) }
        let totalEstimate = Double(tables.reduce(0) { $0 + $1.estimate })
        var doneEstimate = 0.0
        var totalRows: Int64 = 0
        // Header is rewritten at the end with the final row count
        try write("\(Self.header)\n-- database: \(database)\n-- created: \(ISO8601DateFormatter().string(from: Date()))\n-- tables: \(tables.count)\n-- rows: ROWS_PLACEHOLDER_____\n")
        try write("SET NAMES utf8mb4;\nSET FOREIGN_KEY_CHECKS = 0;\nSET UNIQUE_CHECKS = 0;\nSET SESSION sql_mode = 'NO_ENGINE_SUBSTITUTION';\n")

        for (ti, t) in tables.enumerated() {
            status = "\(database): \(t.name) (\(ti + 1) of \(tables.count))"
            let ident = SQL.ident(t.name)
            let create = try await conn.query("SHOW CREATE TABLE \(ident)").rows.first?[1].string ?? ""
            try write("\n-- table: \(t.name)\nDROP TABLE IF EXISTS \(ident);\n")
            try write(create.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ") + ";\n")
            // Columns: binary types are dumped as hex so nothing gets mangled
            let cols = try await conn.query("SELECT COLUMN_NAME, DATA_TYPE FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = \(SQL.quote(database)) AND TABLE_NAME = \(SQL.quote(t.name)) ORDER BY ORDINAL_POSITION").rows
                .map { (name: $0[0].string, binary: ["blob", "tinyblob", "mediumblob", "longblob", "binary", "varbinary", "bit"].contains($0[1].string.lowercased())) }
            let pk = try await conn.query("SELECT COLUMN_NAME FROM information_schema.KEY_COLUMN_USAGE WHERE TABLE_SCHEMA = \(SQL.quote(database)) AND TABLE_NAME = \(SQL.quote(t.name)) AND CONSTRAINT_NAME = 'PRIMARY' ORDER BY ORDINAL_POSITION").rows.map { SQL.ident($0[0].string) }
            let select = cols.map { $0.binary ? "HEX(\(SQL.ident($0.name)))" : SQL.ident($0.name) }.joined(separator: ", ")
            let columnList = cols.map { SQL.ident($0.name) }.joined(separator: ", ")
            let order = pk.isEmpty ? "" : " ORDER BY \(pk.joined(separator: ", "))"
            var offset = 0
            let page = 5000
            while true {
                let rows = try await conn.query("SELECT \(select) FROM \(ident)\(order) LIMIT \(page) OFFSET \(offset)").rows
                if rows.isEmpty { break }
                for chunk in stride(from: 0, to: rows.count, by: 400) {
                    let part = rows[chunk..<min(chunk + 400, rows.count)]
                    let values = part.map { row in
                        "(" + zip(row, cols).map { v, c in Self.literal(v, binary: c.binary) }.joined(separator: ",") + ")"
                    }.joined(separator: ",")
                    try write("INSERT INTO \(ident) (\(columnList)) VALUES \(values);\n")
                }
                offset += rows.count
                totalRows += Int64(rows.count)
                progress = min(0.99, (doneEstimate + Double(min(Int64(offset), t.estimate))) / totalEstimate)
                if rows.count < page { break }
            }
            doneEstimate += Double(t.estimate)
        }
        try write("\nSET FOREIGN_KEY_CHECKS = 1;\nSET UNIQUE_CHECKS = 1;\n-- end of backup\n")
        try out.write(contentsOf: Data(buffer.utf8))
        try out.close()
        // Fill in the row count in the header (the placeholder has the same length)
        if let h = try? FileHandle(forUpdating: tmp), let head = try? h.read(upToCount: 400),
           var text = String(data: head, encoding: .utf8), let r = text.range(of: "ROWS_PLACEHOLDER_____") {
            text.replaceSubrange(r, with: String(totalRows).padding(toLength: 21, withPad: " ", startingAt: 0))
            try? h.seek(toOffset: 0)
            try? h.write(contentsOf: Data(text.utf8))
            try? h.close()
        }
        try FileManager.default.moveItem(at: tmp, to: url)
        progress = 1
        return url
    }

    /// Exact literal for a backup (doubles in full precision, binary as hex).
    nonisolated static func literal(_ v: SQLValue, binary: Bool) -> String {
        switch v {
        case .null: return "NULL"
        case .integer(let i): return String(i)
        case .double(let d): return d.isFinite ? "\(d)" : "0"
        case .text(let s): return binary ? (s.isEmpty ? "''" : "0x" + s) : SQL.quote(s)
        }
    }

    // MARK: Restore

    /// Replaces the tables in `database` with the ones in the backup file.
    func restore(_ file: URL, into database: String, safetyBackup: Bool) async throws {
        lastError = nil
        if safetyBackup {
            status = "Backing up the current \(database) first…"
            try await backup(database)
        }
        running = true; progress = 0
        defer { running = false; status = ""; refresh() }
        let admin = try await connection(nil)
        _ = try await admin.execute("CREATE DATABASE IF NOT EXISTS \(SQL.ident(database)) DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;")
        await admin.close()
        let conn = try await connection(database)
        defer { Task { await conn.close() } }
        _ = try await conn.execute("SET NAMES utf8mb4; SET FOREIGN_KEY_CHECKS = 0; SET UNIQUE_CHECKS = 0; SET SESSION sql_mode = 'NO_ENGINE_SUBSTITUTION';")

        let accessing = file.startAccessingSecurityScopedResource()
        defer { if accessing { file.stopAccessingSecurityScopedResource() } }
        let total = Double(max(1, (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1))
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let first = (try? handle.read(upToCount: 64)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        try handle.seek(toOffset: 0)

        if first.hasPrefix(Self.header) {
            // Our format: one statement per line → stream it, sending batches of ~1 MB
            var batch = "", read = 0.0, table = ""
            var carry = Data()
            func flush() async throws {
                guard !batch.isEmpty else { return }
                _ = try await conn.execute(batch)
                batch = ""
            }
            while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
                read += Double(chunk.count)
                carry.append(chunk)
                guard let lastNewline = carry.lastIndex(of: 0x0A) else { continue }
                let complete = carry[carry.startIndex...lastNewline]
                carry = Data(carry[(lastNewline + 1)...])
                for line in String(decoding: complete, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true) {
                    if line.hasPrefix("-- table: ") { table = String(line.dropFirst(10)) }
                    if line.hasPrefix("--") { continue }
                    batch += line + "\n"
                    if batch.utf8.count > 1 << 20 { try await flush() }
                }
                status = "Restoring \(database)\(table.isEmpty ? "" : ": \(table)")…"
                progress = min(0.99, read / total)
            }
            if !carry.isEmpty { batch += String(decoding: carry, as: UTF8.self) + "\n" }
            try await flush()
        } else {
            // Any other SQL dump (e.g. mysqldump): split statements properly
            status = "Reading \(file.lastPathComponent)…"
            let text = try String(contentsOf: file, encoding: .utf8)
            let statements = SQLScript.statements(text)
            for (i, s) in statements.enumerated() {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                let upper = trimmed.uppercased()
                if trimmed.isEmpty || upper.hasPrefix("USE ") || upper.hasPrefix("CREATE DATABASE") || upper.hasPrefix("DROP DATABASE") { continue }
                _ = try await conn.execute(trimmed)
                if i % 50 == 0 { progress = Double(i) / Double(max(1, statements.count)); status = "Restoring \(database)… \(i) of \(statements.count) statements" }
            }
        }
        _ = try await conn.execute("SET FOREIGN_KEY_CHECKS = 1; SET UNIQUE_CHECKS = 1;")
        progress = 1
        app.journal.add(ChangeEntry(title: "Restored \(database) from \(file.lastPathComponent)", sql: "-- restored from backup \(file.path)", database: database))
        app.names.clear()
        app.listRevision += 1
    }

    func trash(_ b: BackupFile) {
        try? FileManager.default.trashItem(at: b.url, resultingItemURL: nil)
        refresh()
    }
}
