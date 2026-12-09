import Foundation

/// A single database cell value.
enum SQLValue: Hashable, Sendable, CustomStringConvertible {
    case null
    case integer(Int64)
    case double(Double)
    case text(String)

    var isNull: Bool { if case .null = self { return true } else { return false } }

    var int: Int64? {
        switch self {
        case .integer(let v): return v
        case .double(let d): return d.isFinite ? Int64(d) : nil
        case .text(let s): return Int64(s.trimmingCharacters(in: .whitespaces))
        case .null: return nil
        }
    }

    var double: Double? {
        switch self {
        case .integer(let v): return Double(v)
        case .double(let d): return d
        case .text(let s): return Double(s.trimmingCharacters(in: .whitespaces))
        case .null: return nil
        }
    }

    var string: String {
        switch self {
        case .null: return ""
        case .integer(let v): return String(v)
        case .double(let d): return SQLValue.format(d)
        case .text(let s): return s
        }
    }

    var description: String { isNull ? "NULL" : string }

    static func format(_ d: Double) -> String {
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        var s = String(format: "%.6f", d)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// SQL literal for use in generated statements.
    var sqlLiteral: String {
        switch self {
        case .null: return "NULL"
        case .integer(let v): return String(v)
        case .double(let d): return SQLValue.format(d)
        case .text(let s): return SQL.quote(s)
        }
    }
}

enum SQL {
    static func quote(_ s: String) -> String {
        var out = "'"
        out.reserveCapacity(s.count + 2)
        for ch in s.unicodeScalars {
            switch ch {
            case "\0": out += "\\0"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\\": out += "\\\\"
            case "'": out += "\\'"
            case "\"": out += "\\\""
            case "\u{1A}": out += "\\Z"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "'"
    }

    static func ident(_ s: String) -> String { "`" + s.replacingOccurrences(of: "`", with: "``") + "`" }

    /// Escape for use inside a LIKE pattern (wrapped by caller with %).
    static func likeEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}

struct SQLColumn: Sendable, Hashable {
    let name: String
    let table: String
    let type: UInt8
    let flags: UInt16
}

struct SQLResult: Sendable {
    var columns: [SQLColumn] = []
    var rows: [[SQLValue]] = []
    var affectedRows: UInt64 = 0
    var lastInsertID: UInt64 = 0
    var info: String = ""

    var isResultSet: Bool { !columns.isEmpty }

    func index(of column: String) -> Int? {
        columns.firstIndex { $0.name.caseInsensitiveCompare(column) == .orderedSame }
    }

    /// Rows as dictionaries keyed by column name.
    var dictionaries: [[String: SQLValue]] {
        rows.map { row in
            var d: [String: SQLValue] = [:]
            for (i, c) in columns.enumerated() where i < row.count { d[c.name] = row[i] }
            return d
        }
    }
}

struct MySQLError: LocalizedError, Sendable {
    let code: UInt16
    let sqlState: String
    let message: String
    var errorDescription: String? {
        code == 0 ? message : "MySQL error \(code) (\(sqlState)): \(message)"
    }
}
