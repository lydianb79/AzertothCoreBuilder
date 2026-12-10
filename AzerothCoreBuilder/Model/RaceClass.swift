import Foundation

/// The playable races and classes of 3.3.5a and what the client / server allow.
enum RaceClass {
    struct Race: Identifiable, Hashable { let id: Int; let name: String; let alliance: Bool; var mask: Int64 { 1 << Int64(id - 1) } }
    struct Class: Identifiable, Hashable { let id: Int; let name: String; var mask: Int64 { 1 << Int64(id - 1) } }

    static let races: [Race] = [
        Race(id: 1, name: "Human", alliance: true), Race(id: 3, name: "Dwarf", alliance: true), Race(id: 4, name: "Night Elf", alliance: true),
        Race(id: 7, name: "Gnome", alliance: true), Race(id: 11, name: "Draenei", alliance: true),
        Race(id: 2, name: "Orc", alliance: false), Race(id: 5, name: "Undead", alliance: false), Race(id: 6, name: "Tauren", alliance: false),
        Race(id: 8, name: "Troll", alliance: false), Race(id: 10, name: "Blood Elf", alliance: false),
    ]
    static let classes: [Class] = [
        Class(id: 1, name: "Warrior"), Class(id: 2, name: "Paladin"), Class(id: 3, name: "Hunter"), Class(id: 4, name: "Rogue"),
        Class(id: 5, name: "Priest"), Class(id: 6, name: "Death Knight"), Class(id: 7, name: "Shaman"), Class(id: 8, name: "Mage"),
        Class(id: 9, name: "Warlock"), Class(id: 11, name: "Druid"),
    ]
    static func race(_ id: Int) -> Race? { races.first { $0.id == id } }
    static func cls(_ id: Int) -> Class? { classes.first { $0.id == id } }

    struct Combo: Hashable, Codable { var race: Int; var cls: Int }

    /// What the client's character screen offers (CharBaseInfo), without our own patch.
    static func clientCombos(chain: MPQChain, excluding patch: String) -> Set<Combo> {
        guard let d = chain.read("DBFilesClient\\CharBaseInfo.dbc", excluding: patch), let f = try? DBCFile(data: d) else { return [] }
        let raw = f.recordData
        return Set((0..<f.recordCount).map { r in Combo(race: Int(raw[raw.startIndex + r * f.recordSize]), cls: Int(raw[raw.startIndex + r * f.recordSize + 1])) })
    }

    /// The same race with this class elsewhere, to copy setup from: same faction first.
    static func template(for c: Combo, existing: Set<Combo>) -> Combo? {
        guard let r = race(c.race) else { return nil }
        let same = races.filter { $0.alliance == r.alliance && $0.id != r.id }
        let other = races.filter { $0.alliance != r.alliance }
        for t in same + other where existing.contains(Combo(race: t.id, cls: c.cls)) { return Combo(race: t.id, cls: c.cls) }
        return nil
    }

    /// Server rows for a new combination, copied from a template combination (same class, another race):
    /// start position from the race's other classes, action bars and start outfit from the template,
    /// skill rules (skillraceclassinfo_dbc), and druid forms / shaman totem models when needed.
    static func serverStatements(for c: Combo, from t: Combo, db: WorldDatabase, chain: MPQChain, patchName: String,
                                 outfitIDs: inout UInt32, skillIDs: inout UInt32) async throws -> [String] {
        var out: [String] = []
        func rows(_ sql: String) async throws -> [[String: SQLValue]] {
            let r = try await db.query(sql)
            return r.rows.map { row in Dictionary(uniqueKeysWithValues: zip(r.columns.map(\.name), row)) }
        }
        // Start position: where this race's other classes start (DK excepted), else the template's
        var start = try await rows("SELECT * FROM `playercreateinfo` WHERE `race` = \(c.race) AND `class` <> 6 LIMIT 1").first
        if start == nil { start = try await rows("SELECT * FROM `playercreateinfo` WHERE `race` = \(t.race) AND `class` = \(c.cls) LIMIT 1").first }
        guard var s = start, let schema = try await db.schema("playercreateinfo") else { throw MySQLError(code: 0, sqlState: "", message: "No start position to copy") }
        if c.cls == 6, let dk = try await rows("SELECT * FROM `playercreateinfo` WHERE `class` = 6 LIMIT 1").first { s = dk }   // death knights start in Acherus
        s["race"] = .integer(Int64(c.race)); s["class"] = .integer(Int64(c.cls))
        out.append("DELETE FROM `playercreateinfo` WHERE `race` = \(c.race) AND `class` = \(c.cls);")
        if let ins = SQLBuilder.insert("playercreateinfo", schema: schema, rows: [s]) { out.append(ins) }

        // Action bars of the template
        if let aSchema = try await db.schema("playercreateinfo_action") {
            let acts = try await rows("SELECT * FROM `playercreateinfo_action` WHERE `race` = \(t.race) AND `class` = \(t.cls)").map { r -> [String: SQLValue] in
                var v = r; v["race"] = .integer(Int64(c.race)); return v
            }
            out.append("DELETE FROM `playercreateinfo_action` WHERE `race` = \(c.race) AND `class` = \(c.cls);")
            if let ins = SQLBuilder.insert("playercreateinfo_action", schema: aSchema, rows: acts) { out.append(ins) }
        }

        // Skill rules and start outfits: the same rows the client patch adds
        let (skills, outfits) = clientRows(for: c, from: t, chain: chain, patchName: patchName, outfitIDs: &outfitIDs, skillIDs: &skillIDs)
        if let sSchema = try await db.schema("skillraceclassinfo_dbc"), !skills.isEmpty {
            let r = skills.map { d -> [String: SQLValue] in
                ["ID": .integer(Int64(DBCWriter.u32(d, 0))), "SkillID": .integer(Int64(DBCWriter.u32(d, 1))),
                 "RaceMask": .integer(Int64(Int32(bitPattern: DBCWriter.u32(d, 2)))), "ClassMask": .integer(Int64(Int32(bitPattern: DBCWriter.u32(d, 3)))),
                 "Flags": .integer(Int64(DBCWriter.u32(d, 4))), "MinLevel": .integer(Int64(DBCWriter.u32(d, 5))),
                 "SkillTierID": .integer(Int64(DBCWriter.u32(d, 6))), "SkillCostIndex": .integer(Int64(DBCWriter.u32(d, 7)))]
            }
            if let ins = SQLBuilder.insert("skillraceclassinfo_dbc", schema: sSchema, rows: r) { out.append(ins) }
        }
        if let oSchema = try await db.schema("charstartoutfit_dbc"), !outfits.isEmpty {
            let r = outfits.map { d -> [String: SQLValue] in
                let packed = DBCWriter.u32(d, 1)
                var v: [String: SQLValue] = ["ID": .integer(Int64(DBCWriter.u32(d, 0))), "RaceID": .integer(Int64(packed & 0xFF)),
                                             "ClassID": .integer(Int64((packed >> 8) & 0xFF)), "SexID": .integer(Int64((packed >> 16) & 0xFF)),
                                             "OutfitID": .integer(Int64(packed >> 24))]
                for i in 0..<24 {
                    v["ItemID_\(i + 1)"] = .integer(Int64(Int32(bitPattern: DBCWriter.u32(d, 2 + i))))
                    v["DisplayItemID_\(i + 1)"] = .integer(Int64(Int32(bitPattern: DBCWriter.u32(d, 26 + i))))
                    v["InventoryType_\(i + 1)"] = .integer(Int64(Int32(bitPattern: DBCWriter.u32(d, 50 + i))))
                }
                return v
            }
            if let ins = SQLBuilder.insert("charstartoutfit_dbc", schema: oSchema, rows: r) { out.append(ins) }
        }

        // Druid forms and shaman totems need models for the race
        let r = race(c.race)!
        let donors = races.filter { $0.alliance == r.alliance }.map(\.id) + races.filter { $0.alliance != r.alliance }.map(\.id)
        if c.cls == 11, let ss = try await db.schema("player_shapeshift_model") {
            let have = try await rows("SELECT COUNT(*) AS n FROM `player_shapeshift_model` WHERE `RaceID` = \(c.race)").first?["n"]?.int ?? 0
            if have == 0 {
                for d in donors {
                    let src = try await rows("SELECT * FROM `player_shapeshift_model` WHERE `RaceID` = \(d)")
                    if !src.isEmpty {
                        let copy = src.map { var v = $0; v["RaceID"] = .integer(Int64(c.race)); return v }
                        if let ins = SQLBuilder.insert("player_shapeshift_model", schema: ss, rows: copy) { out.append(ins) }
                        break
                    }
                }
            }
        }
        if c.cls == 7, let ts = try await db.schema("player_totem_model") {
            let have = try await rows("SELECT COUNT(*) AS n FROM `player_totem_model` WHERE `RaceID` = \(c.race)").first?["n"]?.int ?? 0
            if have == 0 {
                for d in donors {
                    let src = try await rows("SELECT * FROM `player_totem_model` WHERE `RaceID` = \(d)")
                    if !src.isEmpty {
                        let copy = src.map { var v = $0; v["RaceID"] = .integer(Int64(c.race)); return v }
                        if let ins = SQLBuilder.insert("player_totem_model", schema: ts, rows: copy) { out.append(ins) }
                        break
                    }
                }
            }
        }
        return out
    }

    /// SkillRaceClassInfo and CharStartOutfit records for a new combination (copies of the template's).
    static func clientRows(for c: Combo, from t: Combo, chain: MPQChain, patchName: String,
                           outfitIDs: inout UInt32, skillIDs: inout UInt32) -> (skills: [Data], outfits: [Data]) {
        var skills: [Data] = [], outfits: [Data] = []
        let raceBit = UInt32(1) << UInt32(c.race - 1), classBit = UInt32(1) << UInt32(c.cls - 1)
        if let d = chain.read("DBFilesClient\\SkillRaceClassInfo.dbc", excluding: patchName), let f = try? DBCFile(data: d) {
            let w = DBCWriter(f)
            skillIDs = max(skillIDs, w.maxID)
            for rec in w.allRecords {
                let rm = DBCWriter.u32(rec, 2), cm = DBCWriter.u32(rec, 3)
                guard cm & classBit != 0, rm != 0xFFFF_FFFF, rm & raceBit == 0 else { continue }
                // Only skills the template race has for this class
                guard rm & (UInt32(1) << UInt32(t.race - 1)) != 0 else { continue }
                var copy = rec
                skillIDs += 1
                DBCWriter.set(&copy, 0, skillIDs); DBCWriter.set(&copy, 2, raceBit); DBCWriter.set(&copy, 3, classBit)
                skills.append(copy)
            }
        }
        if let d = chain.read("DBFilesClient\\CharStartOutfit.dbc", excluding: patchName), let f = try? DBCFile(data: d) {
            let w = DBCWriter(f)
            outfitIDs = max(outfitIDs, w.maxID)
            for rec in w.allRecords {
                let p = DBCWriter.u32(rec, 1)
                guard Int(p & 0xFF) == t.race, Int((p >> 8) & 0xFF) == t.cls else { continue }
                var copy = rec
                outfitIDs += 1
                DBCWriter.set(&copy, 0, outfitIDs)
                DBCWriter.set(&copy, 1, (p & 0xFFFF_FF00) | UInt32(c.race))
                outfits.append(copy)
            }
        }
        return (skills, outfits)
    }
}

extension ClientPatch {
    /// Adds the client side of race / class combinations to the patch's DBC files.
    func buildCombos(chain: MPQChain, into files: inout [(name: String, data: Data)], notes: inout [String]) {
        let combos = project.combos ?? []
        let outfits = project.outfits ?? []
        guard !combos.isEmpty || !outfits.isEmpty else { return }
        var outfitIDs: UInt32 = 0, skillIDs: UInt32 = 0
        var newSkills: [Data] = [], newOutfits: [Data] = []
        let existing = RaceClass.clientCombos(chain: chain, excluding: project.patchName)
        for c in combos {
            guard let t = RaceClass.template(for: c, existing: existing) else { notes.append("No template for race \(c.race) class \(c.cls)"); continue }
            let r = RaceClass.clientRows(for: c, from: t, chain: chain, patchName: project.patchName, outfitIDs: &outfitIDs, skillIDs: &skillIDs)
            newSkills += r.skills; newOutfits += r.outfits
        }
        if !combos.isEmpty, let d = chain.read("DBFilesClient\\CharBaseInfo.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) {
            var w = DBCWriter(f)
            for c in combos where !existing.contains(c) { w.append(raw: Data([UInt8(c.race), UInt8(c.cls)])) }
            files.append(("DBFilesClient\\CharBaseInfo.dbc", w.data()))
        }
        if !newSkills.isEmpty, let d = chain.read("DBFilesClient\\SkillRaceClassInfo.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) {
            var w = DBCWriter(f)
            for r in newSkills { w.put(r) }
            files.append(("DBFilesClient\\SkillRaceClassInfo.dbc", w.data()))
        }
        if (!newOutfits.isEmpty || !outfits.isEmpty), let d = chain.read("DBFilesClient\\CharStartOutfit.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) {
            var w = DBCWriter(f)
            for r in newOutfits { w.put(r) }
            // Changed outfits: edit the matching record, or add one
            for o in outfits {
                if var rec = w.allRecords.first(where: { o.matches($0) }) {
                    o.apply(to: &rec); w.put(rec)
                } else {
                    var rec = Data(count: w.recordSize)
                    outfitIDs = max(outfitIDs, w.maxID) + 1
                    DBCWriter.set(&rec, 0, outfitIDs)
                    DBCWriter.set(&rec, 1, UInt32(o.race) | UInt32(o.cls) << 8 | UInt32(o.gender) << 16)
                    o.apply(to: &rec); w.put(rec)
                }
            }
            files.append(("DBFilesClient\\CharStartOutfit.dbc", w.data()))
        }
    }
}
