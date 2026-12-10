import Foundation

struct ColumnInfo: Sendable, Hashable {
    let name: String
    let dataType: String      // e.g. "int", "float", "varchar"
    let columnType: String    // e.g. "int unsigned"
    let isNullable: Bool
    let defaultValue: String?
    let isPrimary: Bool
    let maxLength: Int?
    let comment: String

    var isUnsigned: Bool { columnType.contains("unsigned") }
    var isInteger: Bool { ["tinyint", "smallint", "mediumint", "int", "bigint", "year", "bit"].contains(dataType) }
    var isDecimal: Bool { ["float", "double", "decimal"].contains(dataType) }
    var isText: Bool { !isInteger && !isDecimal }
    var isLongText: Bool { ["text", "mediumtext", "longtext", "blob", "mediumblob", "longblob"].contains(dataType) || (maxLength ?? 0) > 255 }

    var integerRange: ClosedRange<Int64> {
        let u = isUnsigned
        switch dataType {
        case "tinyint": return u ? 0...255 : -128...127
        case "smallint": return u ? 0...65535 : -32768...32767
        case "mediumint": return u ? 0...16_777_215 : -8_388_608...8_388_607
        case "int": return u ? 0...4_294_967_295 : -2_147_483_648...2_147_483_647
        default: return u ? 0...Int64.max : Int64.min...Int64.max
        }
    }

    /// Value used for new rows.
    var initialValue: SQLValue {
        if let d = defaultValue {
            if isInteger, let v = Int64(d) { return .integer(v) }
            if isDecimal, let v = Double(d) { return .double(v) }
            if d.uppercased() == "NULL" { return isNullable ? .null : (isText ? .text("") : .integer(0)) }
            return .text(d)
        }
        if isNullable { return .null }
        if isInteger { return .integer(0) }
        if isDecimal { return .double(0) }
        return .text("")
    }

    /// Normalize an arbitrary value to this column's type.
    func coerce(_ v: SQLValue) -> SQLValue {
        if v.isNull { return isNullable ? .null : initialValue }
        if isInteger { return .integer(v.int ?? 0) }
        if isDecimal { return .double(v.double ?? 0) }
        return .text(v.string)
    }
}

struct TableSchema: Sendable {
    let name: String
    let columns: [ColumnInfo]
    var primaryKey: [String] { columns.filter(\.isPrimary).map(\.name) }

    func column(_ name: String) -> ColumnInfo? {
        columns.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
    func has(_ name: String) -> Bool { column(name) != nil }
    /// Actual column name with correct case.
    func resolve(_ name: String) -> String? { column(name)?.name }

    var blankRow: [String: SQLValue] {
        var d: [String: SQLValue] = [:]
        for c in columns { d[c.name] = c.initialValue }
        return d
    }
}

/// High-level access to the world (and optionally characters) database.
actor WorldDatabase {
    let connection: MySQLConnection
    let worldName: String
    let charactersName: String
    private var schemas: [String: TableSchema] = [:]
    private var missingTables: Set<String> = []

    init(connection: MySQLConnection, worldName: String, charactersName: String) {
        self.connection = connection
        self.worldName = worldName
        self.charactersName = charactersName
    }

    func query(_ sql: String) async throws -> SQLResult { try await connection.query(sql) }
    func execute(_ sql: String) async throws -> [SQLResult] { try await connection.execute(sql) }

    /// Run statements atomically. Unless `captureUndo` is false, the statements that put the data back are
    /// worked out first and kept for the change log (see UndoStore).
    func transaction(_ statements: [String], captureUndo: Bool = true) async throws {
        guard !statements.isEmpty else { return }
        let undo = captureUndo ? await undoStatements(for: statements) : nil
        let body = statements.map { $0.hasSuffix(";") ? $0 : $0 + ";" }.joined(separator: "\n")
        do {
            _ = try await connection.execute("START TRANSACTION;\n" + body + "\nCOMMIT;")
        } catch {
            _ = try? await connection.execute("ROLLBACK")
            throw error
        }
        if let undo { UndoStore.put(statements, undo) }
    }

    /// Statements that reverse `statements`: rows a DELETE / UPDATE touches are put back as they were (REPLACE),
    /// rows an INSERT adds are deleted by their key. nil when a statement can't be reversed.
    func undoStatements(for statements: [String]) async -> [String]? {
        var steps: [[String]] = []
        var captured = 0
        for st in statements {
            let s = st.trimmingCharacters(in: .whitespacesAndNewlines)
            if let (table, clause) = UndoParser.deleteOrUpdate(s) {
                guard let rows = try? await connection.query("SELECT * FROM \(table) WHERE \(clause)") else { return nil }
                captured += rows.rows.count
                guard captured <= 20_000 else { return nil }
                if rows.rows.isEmpty { steps.append([]); continue }
                let cols = rows.columns.map { SQL.ident($0.name) }.joined(separator: ", ")
                let values = rows.rows.map { "(" + $0.map(\.sqlLiteral).joined(separator: ", ") + ")" }.joined(separator: ",\n  ")
                steps.append(["REPLACE INTO \(table) (\(cols)) VALUES\n  \(values);"])
            } else if let ins = UndoParser.insert(s) {
                let bare = ins.table.replacingOccurrences(of: "`", with: "").split(separator: ".").last.map(String.init) ?? ""
                let pk = (try? await schema(bare))?.primaryKey ?? []
                let keyCols = pk.isEmpty ? ins.columns : pk
                var deletes: [String] = []
                for row in ins.rows {
                    let conds = keyCols.compactMap { k -> String? in
                        guard let i = ins.columns.firstIndex(where: { $0.caseInsensitiveCompare(k) == .orderedSame }) else { return nil }
                        return "\(SQL.ident(ins.columns[i])) <=> \(row[i])"
                    }
                    guard !conds.isEmpty else { return nil }
                    deletes.append("DELETE FROM \(ins.table) WHERE \(conds.joined(separator: " AND ")) LIMIT 1;")
                }
                captured += deletes.count
                guard captured <= 20_000 else { return nil }
                steps.append(deletes)
            } else {
                return nil
            }
        }
        return steps.reversed().flatMap { $0 }
    }

    func invalidateSchemas() { schemas.removeAll(); missingTables.removeAll() }

    func schema(_ table: String, database: String? = nil) async throws -> TableSchema? {
        let db = database ?? worldName
        let key = db + "." + table
        if let s = schemas[key] { return s }
        if missingTables.contains(key) { return nil }
        let r = try await connection.query("""
            SELECT COLUMN_NAME, DATA_TYPE, COLUMN_TYPE, IS_NULLABLE, COLUMN_DEFAULT, COLUMN_KEY, CHARACTER_MAXIMUM_LENGTH, COLUMN_COMMENT
            FROM information_schema.COLUMNS
            WHERE TABLE_SCHEMA = \(SQL.quote(db)) AND TABLE_NAME = \(SQL.quote(table))
            ORDER BY ORDINAL_POSITION
            """)
        if r.rows.isEmpty { missingTables.insert(key); return nil }
        let cols = r.rows.map { row in
            ColumnInfo(name: row[0].string,
                       dataType: row[1].string.lowercased(),
                       columnType: row[2].string.lowercased(),
                       isNullable: row[3].string == "YES",
                       defaultValue: row[4].isNull ? nil : row[4].string,
                       isPrimary: row[5].string == "PRI",
                       maxLength: row[6].int.map(Int.init),
                       comment: row[7].string)
        }
        let s = TableSchema(name: table, columns: cols)
        schemas[key] = s
        return s
    }

    /// Column holding the template entry of a spawn. Current AzerothCore uses `creature.id`;
    /// databases before update 2026_06_02_00 use `creature.id1` (+ id2/id3).
    func spawnEntryColumn(_ table: String, database: String? = nil) async -> String {
        guard table == "creature", let s = try? await schema(table, database: database) else { return "id" }
        return s.has("id1") && !s.has("id") ? "id1" : "id"
    }

    func fetchRows(_ table: String, where clause: String, orderBy: String? = nil, limit: Int? = nil) async throws -> [[String: SQLValue]] {
        var sql = "SELECT * FROM \(SQL.ident(table)) WHERE \(clause)"
        if let orderBy { sql += " ORDER BY \(orderBy)" }
        if let limit { sql += " LIMIT \(limit)" }
        return try await connection.query(sql).dictionaries
    }

    func nextFreeID(table: String, column: String, minimum: Int64) async throws -> Int64 {
        // First unused ID at or above `minimum` (fills gaps instead of jumping past stray high IDs).
        if try await !exists(table: table, column: column, value: minimum) { return minimum }
        let c = SQL.ident(column), t = SQL.ident(table)
        let r = try await connection.query("""
            SELECT MIN(a.\(c)) + 1 FROM \(t) a
            LEFT JOIN \(t) b ON b.\(c) = a.\(c) + 1
            WHERE a.\(c) >= \(minimum) AND b.\(c) IS NULL
            """)
        return r.rows.first?.first?.int ?? minimum
    }

    func exists(table: String, column: String, value: Int64) async throws -> Bool {
        let r = try await connection.query("SELECT 1 FROM \(SQL.ident(table)) WHERE \(SQL.ident(column)) = \(value) LIMIT 1")
        return !r.rows.isEmpty
    }

    func count(_ table: String, where clause: String = "1=1") async throws -> Int64 {
        try await connection.query("SELECT COUNT(*) FROM \(SQL.ident(table)) WHERE \(clause)").rows.first?.first?.int ?? 0
    }
}

/// Builds SQL statements from row dictionaries.
enum SQLBuilder {
    static func insert(_ table: String, schema: TableSchema, rows: [[String: SQLValue]]) -> String? {
        guard !rows.isEmpty else { return nil }
        let cols = schema.columns
        let header = cols.map { SQL.ident($0.name) }.joined(separator: ", ")
        let values = rows.map { row in
            "(" + cols.map { c in c.coerce(row[c.name] ?? c.initialValue).sqlLiteral }.joined(separator: ", ") + ")"
        }.joined(separator: ",\n  ")
        return "INSERT INTO \(SQL.ident(table)) (\(header)) VALUES\n  \(values);"
    }

    static func update(_ table: String, schema: TableSchema, changes: [String: SQLValue], key: [String: SQLValue]) -> String? {
        guard !changes.isEmpty else { return nil }
        let set = schema.columns.compactMap { c -> String? in
            guard let v = changes[c.name] else { return nil }
            return "\(SQL.ident(c.name)) = \(c.coerce(v).sqlLiteral)"
        }.joined(separator: ", ")
        return "UPDATE \(SQL.ident(table)) SET \(set) WHERE \(whereClause(key));"
    }

    static func delete(_ table: String, key: [String: SQLValue]) -> String {
        "DELETE FROM \(SQL.ident(table)) WHERE \(whereClause(key));"
    }

    static func whereClause(_ key: [String: SQLValue]) -> String {
        key.sorted { $0.key < $1.key }.map { "\(SQL.ident($0.key)) = \($0.value.sqlLiteral)" }.joined(separator: " AND ")
    }
}


/// Undo statements of the last transactions, until the change log picks them up (keyed by the statements).
enum UndoStore {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var map: [String: [String]] = [:]

    static func put(_ statements: [String], _ undo: [String]) {
        lock.lock(); defer { lock.unlock() }
        map[statements.joined(separator: "\n")] = undo
        if map.count > 50 { map.removeAll() }
    }

    static func take(_ sql: String) -> [String]? {
        lock.lock(); defer { lock.unlock() }
        return map.removeValue(forKey: sql)
    }
}

/// Reads the statements the app itself writes (SQLBuilder and similar).
enum UndoParser {
    private static let table = #"(`[^`]+`(?:\.`[^`]+`)?)"#

    /// DELETE FROM t WHERE … / UPDATE t SET … WHERE … → (table, where clause)
    static func deleteOrUpdate(_ s: String) -> (String, String)? {
        let body = s.hasSuffix(";") ? String(s.dropLast()) : s
        for pattern in [#"^DELETE FROM "# + table + #" WHERE (.+)$"#, #"^UPDATE "# + table + #" SET .+ WHERE (.+)$"#] {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]),
                  let m = re.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
                  let t = Range(m.range(at: 1), in: body), let w = Range(m.range(at: 2), in: body) else { continue }
            var clause = String(body[w])
            // the app's deletes sometimes end in LIMIT n — keep the condition only
            if let r = clause.range(of: #"\s+LIMIT\s+\d+\s*$"#, options: .regularExpression) { clause.removeSubrange(r) }
            return (String(body[t]), clause)
        }
        return nil
    }

    /// INSERT INTO t (cols) VALUES (…), (…) → table, columns and the literal values of each row
    static func insert(_ s: String) -> (table: String, columns: [String], rows: [[String]])? {
        guard let re = try? NSRegularExpression(pattern: #"^INSERT INTO "# + table + #"\s*\(([^)]*)\)\s*VALUES\s*(.+)$"#, options: [.dotMatchesLineSeparators, .caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let t = Range(m.range(at: 1), in: s), let c = Range(m.range(at: 2), in: s), let v = Range(m.range(at: 3), in: s) else { return nil }
        let cols = s[c].split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "`")) }
        guard let rows = tuples(String(s[v])), rows.allSatisfy({ $0.count == cols.count }) else { return nil }
        return (String(s[t]), cols, rows)
    }

    /// (1, 'a\'b', NULL), (2, …) → [["1", "'a\'b'", "NULL"], …]; nil if it isn't a plain list of literals.
    static func tuples(_ text: String) -> [[String]]? {
        var out: [[String]] = []
        var row: [String] = [], tok = ""
        var inRow = false, inStr = false, escape = false
        for ch in text {
            if inStr {
                tok.append(ch)
                if escape { escape = false } else if ch == "\\" { escape = true } else if ch == "'" { inStr = false }
                continue
            }
            switch ch {
            case "'": guard inRow else { return nil }; inStr = true; tok.append(ch)
            case "(": guard !inRow else { return nil }; inRow = true; row = []; tok = ""
            case ")":
                guard inRow else { return nil }
                row.append(tok.trimmingCharacters(in: .whitespacesAndNewlines)); out.append(row); inRow = false; tok = ""
            case ",": if inRow { row.append(tok.trimmingCharacters(in: .whitespacesAndNewlines)); tok = "" }
            case ";": if inRow { return nil }
            default:
                if inRow { tok.append(ch) } else if !ch.isWhitespace { return nil }
            }
        }
        return inRow || inStr ? nil : out
    }
}
