import Foundation

/// Reads the worldserver's log and turns database complaints into problems linked to records.
enum ServerLog {
    enum Ref: Hashable {
        case entity(EntityKind, Int64)
        case spawn(EntityKind, Int64)   // creature / gameobject GUID
        case spell(Int64)
        case table(String)
    }

    struct Problem: Identifiable, Hashable {
        let id: Int          // line number
        let text: String
        let refs: [Ref]
    }

    struct Group: Identifiable {
        let pattern: String
        var problems: [Problem]
        var id: String { pattern }
        var table: String? { problems.first?.refs.compactMap { if case .table(let t) = $0 { t } else { nil } }.first }
        /// Spawns whose template doesn't exist: can be deleted
        var orphanSpawns: [(EntityKind, Int64)] {
            // "has creature (GUID: …) with non existing creature entry …": the spawn exists, what it spawns doesn't
            guard pattern.contains("with non existing") || pattern.contains("with non-existing") || pattern.contains("with nonexistent") else { return [] }
            guard pattern.lowercased().contains("guid") else { return [] }
            return problems.compactMap { p in p.refs.compactMap { if case .spawn(let k, let g) = $0 { (k, g) } else { nil } }.first }
        }
    }

    static let problemWords = ["does not exist", "doesn't exist", "non existing", "non-existing", "nonexistent", "non-existent", "not exist", "invalid", "wrong",
                               "skipped", "has no ", "missing", "can't", "cannot", "not found", "unknown", "failed", "error", "incorrect", "bad ", "ignoring", "not valid"]
    static let benign = ["Can't set process priority", "Deleting Invalid Mail Items", "Percentiles", "Possible hacking-attempt", "DatabasePool", "MoveSplineInitArgs"]

    /// Lines of the last server start (from the last "AzerothCore rev." banner) or all.
    static func lines(_ text: String, lastStartOnly: Bool) -> [(Int, String)] {
        let all = text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { ($0.offset + 1, String($0.element)) }
        guard lastStartOnly, let start = all.lastIndex(where: { $0.1.contains("AzerothCore rev.") && $0.1.contains("worldserver") }) else { return all }
        return Array(all[start...])
    }

    static func parse(_ text: String, lastStartOnly: Bool) -> [Group] {
        var groups: [String: Group] = [:]
        var order: [String] = []
        for (n, raw) in lines(text, lastStartOnly: lastStartOnly) {
            // strip ANSI colour codes and timestamps
            let line = raw.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                .replacingOccurrences(of: "^\\s*\\d{4}-\\d\\d-\\d\\d[ T]\\d\\d:\\d\\d:\\d\\d\\s*", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()
            guard problemWords.contains(where: { lower.contains($0) }), !benign.contains(where: { line.contains($0) }) else { continue }
            let p = Problem(id: n, text: line, refs: refs(in: line))
            let pattern = line.replacingOccurrences(of: "-?\\d+(\\.\\d+)?", with: "#", options: .regularExpression)
                .replacingOccurrences(of: "'[^']*'", with: "'…'", options: .regularExpression)
            if groups[pattern] == nil { groups[pattern] = Group(pattern: pattern, problems: []); order.append(pattern) }
            groups[pattern]!.problems.append(p)
        }
        return order.compactMap { groups[$0] }.sorted { $0.problems.count > $1.problems.count }
    }

    private static func all(_ line: String, _ pattern: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = line as NSString
        return re.matches(in: line, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    static func refs(in line: String) -> [Ref] {
        var out: [Ref] = []
        func add(_ r: Ref) { if !out.contains(r) { out.append(r) } }
        for m in all(line, "table [`'\"]?([a-z_0-9]+)[`'\"]?") { add(.table(m[1].lowercased())) }
        // Spawns
        for m in all(line, "(creature|gameobject|game object)[^()]{0,20}?\\(?(?:spawn )?guid:? ?\\(?(\\d+)") {
            add(.spawn(m[1].lowercased().hasPrefix("creature") ? .creature : .gameObject, Int64(m[2]) ?? 0))
        }
        // SmartAI: "Entry 123 SourceType 0"
        for m in all(line, "entry:? (-?\\d+) sourcetype:? (\\d+)") {
            let e = Int64(m[1]) ?? 0
            if e > 0 { add(.entity(m[2] == "1" ? .gameObject : .creature, e)) } else if e < 0 { add(.spawn(m[2] == "1" ? .gameObject : .creature, -e)) }
        }
        let kinds: [(String, EntityKind)] = [("creature", .creature), ("npc", .creature), ("gameobject", .gameObject), ("game object", .gameObject), ("go", .gameObject),
                                             ("item", .item), ("quest", .quest)]
        for (word, kind) in kinds {
            for m in all(line, "\\b\(word)(?:[_ ]template)?\\s*(?:\\((?:entry|id):? ?|entry:? ?\\(?|id:? ?\\(?|with entry |#)?(\\d+)") {
                if let v = Int64(m[1]), v > 0 { add(.entity(kind, v)) }
            }
        }
        for m in all(line, "\\bspell(?: entry| id|id)?:? ?\\(?(\\d+)") { if let v = Int64(m[1]), v > 0 { add(.spell(v)) } }
        return out
    }
}
