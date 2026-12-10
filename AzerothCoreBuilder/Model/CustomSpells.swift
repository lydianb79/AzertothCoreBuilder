import Foundation

/// A new spell: a copy of an existing one with changed fields. Goes to the server (spell_dbc) and the
/// client patch (Spell.dbc, plus SpellIcon.dbc for own icons).
struct CustomSpell: Codable, Hashable, Identifiable {
    var id: Int
    var baseID: Int
    var name: String
    var rank: String = ""
    var description: String = ""
    var tooltip: String = ""
    /// Own icon from the patch (name); empty = the SpellIcon ID in `fields[133]` / the base spell's
    var customIcon: String = ""
    /// Spell.dbc field index → raw value
    var fields: [String: Int32] = [:]
    /// Spellbook tab (SkillLineAbility): 777 mounts, 778 companions
    var skillLine: Int? = nil
    var skillAbilityID: Int? = nil

    func value(_ field: Int, base: Data) -> Int32 { fields[String(field)] ?? Int32(bitPattern: DBCWriter.u32(base, field)) }
    mutating func set(_ field: Int, _ v: Int32) { fields[String(field)] = v }

    /// The Spell.dbc record: base record with this spell's ID, fields and texts (in every locale slot).
    func record(base: Data, in w: inout DBCWriter, iconID: UInt32?) -> Data {
        var rec = base
        DBCWriter.set(&rec, 0, UInt32(id))
        for (k, v) in fields { if let f = Int(k) { DBCWriter.set(&rec, f, UInt32(bitPattern: v)) } }
        for (field, text) in [(136, name), (153, rank), (170, description), (187, tooltip)] {
            let o = w.string(text)
            for i in 0..<16 { DBCWriter.set(&rec, field + i, o) }
        }
        if let iconID { DBCWriter.set(&rec, 133, iconID) }
        return rec
    }
}

extension ClientPatch {
    struct SpellTables {
        var spell: DBCWriter
        var icons: DBCWriter?
        /// Own icon name → SpellIcon ID
        var iconIDs: [String: UInt32]
    }

    /// Spell.dbc (and SpellIcon.dbc) with the project's spells. nil when there are none.
    func spellTables(chain: MPQChain, spells: [CustomSpell]? = nil) -> SpellTables? {
        let list = spells ?? project.spells ?? []
        guard !list.isEmpty, let d = chain.read("DBFilesClient\\Spell.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) else { return nil }
        var w = DBCWriter(f)
        // Own icons get SpellIcon entries
        var iconIDs: [String: UInt32] = [:]
        var iw: DBCWriter?
        let wanted = Set(list.map(\.customIcon).filter { !$0.isEmpty })
        if !wanted.isEmpty, let id = chain.read("DBFilesClient\\SpellIcon.dbc", excluding: project.patchName), let fi = try? DBCFile(data: id) {
            var icons = DBCWriter(fi)
            var next = icons.maxID
            for name in wanted.sorted() {
                next += 1
                var rec = Data(count: icons.recordSize)
                DBCWriter.set(&rec, 0, next)
                DBCWriter.set(&rec, 1, icons.string("Interface\\Icons\\\(name)"))
                icons.put(rec)
                iconIDs[name] = next
            }
            iw = icons
        }
        for s in list {
            guard let base = w.record(id: UInt32(s.baseID)) else { continue }
            let rec = s.record(base: base, in: &w, iconID: s.customIcon.isEmpty ? nil : iconIDs[s.customIcon])
            w.put(rec)
        }
        return SpellTables(spell: w, icons: iw, iconIDs: iconIDs)
    }

    /// Highest spell ID in the client (without this patch) and the project.
    func maxSpellID(chain: MPQChain) -> Int {
        guard let d = chain.read("DBFilesClient\\Spell.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) else { return 0 }
        var m: UInt32 = 0
        for r in 0..<f.recordCount { m = max(m, f.uint(r, 0)) }
        return max(Int(m), (project.spells ?? []).map(\.id).max() ?? 0)
    }
}
