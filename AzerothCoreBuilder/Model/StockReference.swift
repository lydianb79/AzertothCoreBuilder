import SwiftUI
import AppKit

/// Splits SQL scripts into statements (quotes, comments, executable comments and DELIMITER aware).
enum SQLScript {
    static func statements(_ text: String) -> [String] {
        var out: [String] = []
        var delimiter: [UInt8] = [59] // ";"
        let b = Array(text.utf8)
        var i = 0, start = 0
        let n = b.count
        func emit(_ end: Int) {
            if end > start, let s = String(bytes: b[start..<end], encoding: .utf8) {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { out.append(t) }
            }
        }
        while i < n {
            let c = b[i]
            // Line start: DELIMITER directive
            if (i == 0 || b[i - 1] == 10) && (c == 68 || c == 100), i + 10 <= n,
               String(bytes: b[i..<(i + 10)], encoding: .utf8)?.uppercased() == "DELIMITER " {
                var e = i + 10
                while e < n && b[e] != 10 && b[e] != 13 { e += 1 }
                emit(i)
                let d = String(bytes: b[(i + 10)..<e], encoding: .utf8)?.trimmingCharacters(in: .whitespaces) ?? ";"
                delimiter = Array((d.isEmpty ? ";" : d).utf8)
                i = e; start = e
                continue
            }
            switch c {
            case 39, 34, 96: // ' " `
                i += 1
                while i < n && b[i] != c { if b[i] == 92 && c != 96 { i += 1 }; i += 1 }
                i += 1
                continue
            case 45 where i + 1 < n && b[i + 1] == 45: // -- comment
                while i < n && b[i] != 10 { i += 1 }
                continue
            case 35: // # comment
                while i < n && b[i] != 10 { i += 1 }
                continue
            case 47 where i + 1 < n && b[i + 1] == 42: // /* … */ (executable /*! … */ stays part of the statement)
                i += 2
                while i + 1 < n && !(b[i] == 42 && b[i + 1] == 47) { i += 1 }
                i += 2
                continue
            default:
                break
            }
            if c == delimiter[0], i + delimiter.count <= n, Array(b[i..<(i + delimiter.count)]) == delimiter {
                emit(i)
                i += delimiter.count
                start = i
                continue
            }
            i += 1
        }
        emit(n)
        // Drop statements that are only comments
        return out.filter { s in
            var t = s
            while t.hasPrefix("--") || t.hasPrefix("#") {
                if let nl = t.firstIndex(of: "\n") { t = String(t[t.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines) } else { t = "" }
            }
            if t.hasPrefix("/*") && !t.hasPrefix("/*!"), let end = t.range(of: "*/") { t = String(t[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) }
            return !t.isEmpty
        }
    }
}

/// A pristine copy of the world database built from the AzerothCore source tree (base + updates),
/// used to show what was changed compared to stock.
@MainActor
@Observable
final class StockReference {
    enum Status: Equatable {
        case unknown
        case missing
        case ready(String)      // description
        case building
        case failed(String)
    }

    @ObservationIgnored let app: AppModel
    var status: Status = .unknown
    var progress: Double = 0
    var progressText = ""
    var log: [String] = []
    var sourcePath: String? = UserDefaults.standard.string(forKey: "stock.sourcePath")

    static let metaTable = "_azerothcore_builder_meta"

    var schema: String {
        get { UserDefaults.standard.string(forKey: "stock.schema") ?? "acore_world_stock" }
        set { UserDefaults.standard.set(newValue, forKey: "stock.schema") }
    }

    var isReady: Bool { if case .ready = status { return true } else { return false } }

    init(app: AppModel) { self.app = app }

    // MARK: Status

    func refresh() async {
        guard let db = app.db else { status = .unknown; return }
        guard let r = try? await db.query("SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = \(SQL.quote(schema)) AND TABLE_NAME = \(SQL.quote(Self.metaTable))"),
              (r.rows.first?.first?.int ?? 0) > 0 else { status = .missing; return }
        if let m = try? await db.query("SELECT revision, built_at, files, skipped FROM \(SQL.ident(schema)).\(SQL.ident(Self.metaTable)) LIMIT 1").rows.first {
            status = .ready("AzerothCore \(m[0].string) · built \(m[1].string) · \(m[2].string) files")
        } else {
            status = .ready("Reference ready")
        }
    }

    // MARK: Source folder

    func chooseSource() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use Source"
        panel.message = "Choose your azerothcore-wotlk source folder (the one containing data/sql/base/db_world)."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("data/sql/base/db_world").path) else {
            app.show(.error, "\(url.lastPathComponent) doesn't contain data/sql/base/db_world")
            return nil
        }
        if let bm = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bm, forKey: "stock.sourceBookmark")
        }
        sourcePath = url.path
        UserDefaults.standard.set(url.path, forKey: "stock.sourcePath")
        return url
    }

    private func resolveSource() -> URL? {
        var stale = false
        guard let bm = UserDefaults.standard.data(forKey: "stock.sourceBookmark") else { return nil }
        return try? URL(resolvingBookmarkData: bm, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    // MARK: Build

    /// Imports base + updates into the reference schema. Never touches any other database.
    func build(source: URL? = nil) async {
        guard let src = source ?? resolveSource() ?? chooseSource() else { return }
        let world = app.activeProfile.worldDatabase, chars = app.activeProfile.charactersDatabase
        let target = schema
        let forbidden = Set([world, chars, "acore_auth", "mysql", "information_schema", "performance_schema", "sys"].map { $0.lowercased() })
        guard !forbidden.contains(target.lowercased()), target.range(of: #"^[A-Za-z0-9_]+$"#, options: .regularExpression) != nil else {
            app.show(.error, "Choose a different reference schema name (\(target) is not allowed)")
            return
        }
        guard let db = app.db else { return }
        // Only replace a schema we created ourselves (or an empty one).
        let exists = (try? await db.query("SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = \(SQL.quote(target))"))?.rows.first?.first?.int ?? 0
        if exists > 0 {
            let tables = (try? await db.query("SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = \(SQL.quote(target))"))?.rows.first?.first?.int ?? 0
            let ours = (try? await db.query("SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = \(SQL.quote(target)) AND TABLE_NAME = \(SQL.quote(Self.metaTable))"))?.rows.first?.first?.int ?? 0
            guard tables == 0 || ours > 0 else {
                app.show(.error, "Schema \(target) exists and wasn't created by AzerothCore Builder — it was left untouched.")
                return
            }
        }

        status = .building
        progress = 0
        log = []
        let profile = app.activeProfile
        let password = Keychain.get(profile.passwordKey)
        let accessing = src.startAccessingSecurityScopedResource()
        defer { if accessing { src.stopAccessingSecurityScopedResource() } }

        do {
            _ = try await db.execute("DROP DATABASE IF EXISTS \(SQL.ident(target)); CREATE DATABASE \(SQL.ident(target)) DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;")
            let conn = MySQLConnection(config: .init(host: profile.host, port: profile.port, user: profile.user, password: password, database: target, timeout: 30))
            try await conn.open()
            defer { Task { await conn.close() } }
            _ = try await conn.execute("SET SESSION sql_mode = 'NO_ENGINE_SUBSTITUTION'; SET SESSION foreign_key_checks = 0; SET SESSION unique_checks = 0;")

            let fm = FileManager.default
            let baseDir = src.appendingPathComponent("data/sql/base/db_world")
            let updDir = src.appendingPathComponent("data/sql/updates/db_world")
            let base = ((try? fm.contentsOfDirectory(atPath: baseDir.path)) ?? []).filter { $0.hasSuffix(".sql") && !$0.contains("_locale") }.sorted()
            let updates = ((try? fm.contentsOfDirectory(atPath: updDir.path)) ?? []).filter { $0.hasSuffix(".sql") }.sorted()
            let files = base.map { baseDir.appendingPathComponent($0) } + updates.map { updDir.appendingPathComponent($0) }
            let totalBytes = files.reduce(0) { $0 + ((try? fm.attributesOfItem(atPath: $1.path)[.size] as? Int) ?? 0) }
            var doneBytes = 0
            var skipped = 0, failed = 0
            // Statements must never write to the real databases (reading INFORMATION_SCHEMA is fine).
            let protected = [world, chars, "acore_auth", "mysql"].map { NSRegularExpression.escapedPattern(for: $0) }
            let schemaRef = try NSRegularExpression(pattern: "`?\\b(" + protected.joined(separator: "|") + ")\\b`?\\s*\\.", options: .caseInsensitive)
            var alreadyIncluded = Set<String>()
            var updatesSkipped = 0

            for (fi, file) in files.enumerated() {
                let name = file.lastPathComponent
                if fi == base.count {
                    // Like AzerothCore's updater: updates already baked into the base dump are listed in `updates`.
                    if let r = try? await conn.query("SELECT name FROM updates") { alreadyIncluded = Set(r.rows.map { $0[0].string }) }
                }
                if fi >= base.count && alreadyIncluded.contains(name) {
                    updatesSkipped += 1
                    doneBytes += (try? fm.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
                    continue
                }
                progressText = "\(fi < base.count ? "Base" : "Update") \(fi + 1)/\(files.count): \(name)"
                guard let text = (try? String(contentsOf: file, encoding: .utf8)) ?? (try? String(contentsOf: file, encoding: .isoLatin1)) else { continue }
                for stmt in SQLScript.statements(text) {
                    let head = stmt.prefix(40).uppercased()
                    if head.hasPrefix("USE ") || head.hasPrefix("DROP DATABASE") || head.hasPrefix("CREATE DATABASE") || head.hasPrefix("GRANT") {
                        skipped += 1; continue
                    }
                    let ns = stmt as NSString
                    if schemaRef.firstMatch(in: stmt, range: NSRange(location: 0, length: min(ns.length, 4000))) != nil {
                        skipped += 1
                        log.append("Skipped (other schema) in \(name)")
                        continue
                    }
                    do { _ = try await conn.execute(stmt) }
                    catch let e as MySQLError {
                        // 1146: table doesn't exist (skipped locale tables) — expected
                        if e.code != 1146 { failed += 1; if log.count < 300 { log.append("\(name): \(e.message.prefix(160))") } }
                    }
                }
                doneBytes += text.utf8.count
                progress = Double(doneBytes) / Double(max(1, totalBytes))
            }
            let rev = Self.revision(src)
            _ = try await conn.execute("""
                CREATE TABLE \(SQL.ident(Self.metaTable)) (revision VARCHAR(64), built_at VARCHAR(32), files INT, skipped INT, failed INT, source TEXT);
                INSERT INTO \(SQL.ident(Self.metaTable)) VALUES (\(SQL.quote(rev)), \(SQL.quote(DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short))), \(files.count - updatesSkipped), \(skipped), \(failed), \(SQL.quote(src.path)));
                """)
            await refresh()
            await app.db?.invalidateSchemas()
            log.insert("\(base.count) base files, \(updates.count - updatesSkipped) updates applied, \(updatesSkipped) already in base, \(failed) failed statements", at: 0)
            app.show(.success, "Stock reference built (\(base.count) base files + \(updates.count - updatesSkipped) updates)" + (failed > 0 ? " — \(failed) statements failed, see log" : ""))
        } catch {
            status = .failed(error.localizedDescription)
            app.show(.error, "Building the stock reference failed: \(error.localizedDescription)")
        }
    }

    /// Short git commit of the source tree, if available.
    static func revision(_ src: URL) -> String {
        let git = src.appendingPathComponent(".git")
        guard let head = try? String(contentsOf: git.appendingPathComponent("HEAD"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { return "unknown" }
        if head.hasPrefix("ref: ") {
            let ref = String(head.dropFirst(5))
            if let h = try? String(contentsOf: git.appendingPathComponent(ref), encoding: .utf8) { return String(h.prefix(7)) }
            if let packed = try? String(contentsOf: git.appendingPathComponent("packed-refs"), encoding: .utf8),
               let line = packed.split(separator: "\n").first(where: { $0.hasSuffix(ref) }) { return String(line.prefix(7)) }
            return ref
        }
        return String(head.prefix(7))
    }

    // MARK: Lookups

    /// Rows from the reference for a table and WHERE clause (nil if the table doesn't exist there).
    func rows(_ table: String, where clause: String) async -> [[String: SQLValue]]? {
        guard isReady, let db = app.db else { return nil }
        return try? await db.query("SELECT * FROM \(SQL.ident(schema)).\(SQL.ident(table)) WHERE \(clause)").dictionaries
    }
}
