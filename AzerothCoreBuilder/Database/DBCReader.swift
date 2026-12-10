import Foundation

/// Reader for WotLK 3.3.5a client DBC files (WDBC format).
/// Used purely for name lookups (spells, zones, maps, factions) — never written.
struct DBCFile: Sendable {
    let recordCount: Int
    let fieldCount: Int
    let recordSize: Int
    private let records: Data
    private let strings: Data

    init(url: URL) throws {
        try self.init(data: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    init(data: Data) throws {
        let data = data.startIndex == 0 ? data : Data(data)
        guard data.count >= 20, data.prefix(4) == Data("WDBC".utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        func u32(_ o: Int) -> Int {
            Int(data[o]) | Int(data[o + 1]) << 8 | Int(data[o + 2]) << 16 | Int(data[o + 3]) << 24
        }
        recordCount = u32(4)
        fieldCount = u32(8)
        recordSize = u32(12)
        let stringSize = u32(16)
        let start = 20
        let end = start + recordCount * recordSize
        guard end + stringSize <= data.count else { throw CocoaError(.fileReadCorruptFile) }
        records = data.subdata(in: start..<end)
        strings = data.subdata(in: end..<(end + stringSize))
    }

    /// Raw bytes, for writing a changed copy (DBCWriter)
    var recordData: Data { records }
    var stringData: Data { strings }

    func uint(_ record: Int, _ field: Int) -> UInt32 {
        let o = records.startIndex + record * recordSize + field * 4
        return UInt32(records[o]) | UInt32(records[o + 1]) << 8 | UInt32(records[o + 2]) << 16 | UInt32(records[o + 3]) << 24
    }

    func string(_ record: Int, _ field: Int) -> String {
        let offset = Int(uint(record, field))
        guard offset > 0, offset < strings.count else { return "" }
        var end = strings.startIndex + offset
        while end < strings.endIndex && strings[end] != 0 { end += 1 }
        return String(decoding: strings[(strings.startIndex + offset)..<end], as: UTF8.self)
    }

    /// Localized string: the first non-empty of the 16 locale slots starting at `field`.
    func localized(_ record: Int, _ field: Int) -> String {
        for i in 0..<16 where field + i < fieldCount {
            let s = string(record, field + i)
            if !s.isEmpty { return s }
        }
        return ""
    }

    /// Build an id → name map.
    func names(idField: Int = 0, nameField: Int, extra: ((Int) -> String?)? = nil) -> [Int64: String] {
        var out: [Int64: String] = [:]
        out.reserveCapacity(recordCount)
        for r in 0..<recordCount {
            var name = localized(r, nameField)
            if name.isEmpty { continue }
            if let e = extra?(r), !e.isEmpty { name += " (\(e))" }
            out[Int64(uint(r, idField))] = name
        }
        return out
    }
}

/// Lookup tables loaded from the client's DBC folder.
struct DBCStore: Sendable {
    var spells: [Int64: String] = [:]
    var areas: [Int64: String] = [:]
    var maps: [Int64: String] = [:]
    var factions: [Int64: String] = [:]
    var factionTemplates: [Int64: String] = [:]
    var itemIcons: [Int64: String] = [:]
    /// Spell ID → SpellIcon ID, and SpellIcon ID → texture path (only when read from the client).
    var spellIconIDs: [Int64: Int64] = [:]
    var spellIconPaths: [Int64: String] = [:]
    var loadedFrom: URL?

    var isEmpty: Bool { spells.isEmpty && areas.isEmpty && maps.isEmpty }

    static func load(from folder: URL) -> DBCStore {
        var s = load { name in
            for c in [folder.appendingPathComponent(name), folder.appendingPathComponent("dbc").appendingPathComponent(name)] {
                if let f = try? DBCFile(url: c) { return f }
            }
            return nil
        }
        s.loadedFrom = folder
        return s
    }

    /// Reads the DBCs straight from the client's MPQ archives.
    static func load(chain: MPQChain) -> DBCStore {
        var s = load { name in chain.read("DBFilesClient\\" + name).flatMap { try? DBCFile(data: $0) } }
        s.loadedFrom = chain.folder
        if let f = chain.read("DBFilesClient\\SpellIcon.dbc").flatMap({ try? DBCFile(data: $0) }) {
            for r in 0..<f.recordCount { s.spellIconPaths[Int64(f.uint(r, 0))] = f.string(r, 1) }
        }
        return s
    }

    private static func load(_ open: (String) -> DBCFile?) -> DBCStore {
        var s = DBCStore()
        if let f = open("Spell.dbc") {
            // SpellName[16] @136, Rank[16] @153
            s.spells = f.names(nameField: 136, extra: { f.localized($0, 153) })
            // SpellIconID @133
            for r in 0..<f.recordCount { s.spellIconIDs[Int64(f.uint(r, 0))] = Int64(f.uint(r, 133)) }
        }
        if let f = open("AreaTable.dbc") { s.areas = f.names(nameField: 11) }
        if let f = open("Map.dbc") { s.maps = f.names(nameField: 5) }
        if let f = open("Faction.dbc") { s.factions = f.names(nameField: 23) }
        if let f = open("FactionTemplate.dbc") {
            // FactionTemplate → Faction (field 1)
            var out: [Int64: String] = [:]
            for r in 0..<f.recordCount {
                let fid = Int64(f.uint(r, 1))
                if let n = s.factions[fid] { out[Int64(f.uint(r, 0))] = n }
            }
            s.factionTemplates = out
        }
        if let f = open("ItemDisplayInfo.dbc") {
            var out: [Int64: String] = [:]
            for r in 0..<f.recordCount {
                let icon = f.string(r, 5)
                if !icon.isEmpty { out[Int64(f.uint(r, 0))] = icon }
            }
            s.itemIcons = out
        }
        return s
    }
}
