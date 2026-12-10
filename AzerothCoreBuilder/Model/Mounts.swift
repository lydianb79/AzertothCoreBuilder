import Foundation

/// A new creature look: a copy of an existing CreatureDisplayInfo with recoloured or replaced skins.
struct CreatureLook: Codable, Hashable, Identifiable {
    var id = UUID()
    var displayID: Int
    var baseDisplayID: Int
    var label: String
    /// Texture slot (6, 7, 8 = TextureVariation 1–3) → stored image
    var textures: [String: String] = [:]
}

/// A mount or companion pet made with the wizard: creature, spell and item belong together.
struct CustomMount: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, CaseIterable { case ground, flying, pet
        var title: String { switch self { case .ground: "Ground Mount"; case .flying: "Flying Mount"; case .pet: "Companion Pet" } }
        var skillLine: Int { self == .pet ? 778 : 777 }
    }
    var kind: Kind
    var name: String
    var spellID: Int
    var creatureID: Int64
    var itemID: Int64
    var displayID: Int
    var id: Int { spellID }
}

extension ClientPatch {
    /// Highest CreatureDisplayInfo ID in the client (without this patch) and the project.
    func maxCreatureDisplayID(chain: MPQChain) -> Int {
        guard let d = chain.read("DBFilesClient\\CreatureDisplayInfo.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) else { return 0 }
        var m: UInt32 = 0
        for r in 0..<f.recordCount { m = max(m, f.uint(r, 0)) }
        return max(Int(m), (project.creatureLooks ?? []).map(\.displayID).max() ?? 0)
    }

    /// The model folder of a creature display ("Creature\RidingHorse\"), where its skins live.
    static func creatureModelFolder(displayID: Int, chain: MPQChain, excluding: String? = nil) -> (folder: String, record: Data, textures: [String])? {
        let p = "DBFilesClient\\CreatureDisplayInfo.dbc"
        guard let d = excluding.map({ chain.read(p, excluding: $0) }) ?? chain.read(p), let cdi = try? DBCFile(data: d),
              let m = chain.read("DBFilesClient\\CreatureModelData.dbc"), let cmd = try? DBCFile(data: m),
              let r = cdi.row(id: UInt32(displayID)), let mr = cmd.row(id: cdi.uint(r, 1)) else { return nil }
        let path = cmd.string(mr, 2)
        guard let slash = path.lastIndex(of: "\\") else { return nil }
        let w = DBCWriter(cdi)
        return (String(path[...slash]), w.record(id: UInt32(displayID)) ?? Data(), (6...8).map { cdi.string(r, $0) })
    }

    /// CreatureDisplayInfo.dbc with the project's creature looks, plus their skin textures.
    func creatureDisplayTable(chain: MPQChain, looks: [CreatureLook]? = nil) -> (table: DBCWriter, files: [(name: String, data: Data)])? {
        let list = looks ?? project.creatureLooks ?? []
        guard !list.isEmpty, let d = chain.read("DBFilesClient\\CreatureDisplayInfo.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) else { return nil }
        var w = DBCWriter(f)
        var files: [(name: String, data: Data)] = []
        for look in list {
            guard var rec = w.record(id: UInt32(look.baseDisplayID)),
                  let info = Self.creatureModelFolder(displayID: look.baseDisplayID, chain: chain, excluding: project.patchName) else { continue }
            DBCWriter.set(&rec, 0, UInt32(look.displayID))
            for (key, file) in look.textures {
                guard let field = Int(key), (6...8).contains(field), let img = Self.cgImage(assets.appendingPathComponent(file)) else { continue }
                let original = info.textures[field - 6]
                var size: (Int, Int)?
                if !original.isEmpty, let o = chain.read(info.folder + original + ".blp").flatMap({ BLPImage.decode($0) }) { size = (o.width, o.height) }
                let newName = "ACB_C\(look.displayID)_\(field - 5)"
                guard let blp = BLPWriter.encode(img, maxSize: 1024, size: size) else { continue }
                files.append((info.folder + newName + ".blp", blp))
                DBCWriter.set(&rec, field, w.string(newName))
            }
            w.put(rec)
        }
        return (w, files)
    }

    /// SkillLineAbility.dbc: puts custom mounts and pets into the spellbook's Companions / Mounts tabs.
    func skillAbilityTable(chain: MPQChain) -> DBCWriter? {
        let list = (project.spells ?? []).filter { ($0.skillLine ?? 0) > 0 && ($0.skillAbilityID ?? 0) > 0 }
        guard !list.isEmpty, let d = chain.read("DBFilesClient\\SkillLineAbility.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) else { return nil }
        var w = DBCWriter(f)
        for s in list { w.put(Self.skillAbilityRecord(id: s.skillAbilityID!, skill: s.skillLine!, spell: s.id, size: w.recordSize)) }
        return w
    }

    static func skillAbilityRecord(id: Int, skill: Int, spell: Int, size: Int) -> Data {
        var r = Data(count: size)
        DBCWriter.set(&r, 0, UInt32(id)); DBCWriter.set(&r, 1, UInt32(skill)); DBCWriter.set(&r, 2, UInt32(spell)); DBCWriter.set(&r, 7, 1)
        return r
    }

    func maxSkillAbilityID(chain: MPQChain) -> Int {
        guard let d = chain.read("DBFilesClient\\SkillLineAbility.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) else { return 0 }
        var m: UInt32 = 0
        for r in 0..<f.recordCount { m = max(m, f.uint(r, 0)) }
        return max(Int(m), (project.spells ?? []).compactMap(\.skillAbilityID).max() ?? 0)
    }
}
