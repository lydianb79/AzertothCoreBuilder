import Foundation

/// A new faction players can gain reputation with (Faction.dbc), plus the template creatures use (FactionTemplate.dbc).
struct CustomFaction: Codable, Hashable, Identifiable {
    enum Reaction: String, Codable, CaseIterable {
        case friendly, hostile, alliance, horde
        var title: String { switch self { case .friendly: "Friendly to everyone"; case .hostile: "Attacks everyone"; case .alliance: "Alliance"; case .horde: "Horde" } }
        /// FactionGroup, FriendGroup, EnemyGroup (1 players, 2 Alliance, 4 Horde, 8 monsters)
        var groups: (Int, Int, Int) {
            switch self { case .friendly: (0, 1, 0); case .hostile: (8, 0, 1); case .alliance: (2, 2, 4); case .horde: (4, 4, 2) }
        }
    }
    var id: Int
    var reputationIndex: Int
    var templateID: Int
    var name: String
    var description: String = ""
    /// A header faction it's listed under (0 = none)
    var parent: Int = 0
    /// Starting reputation for everyone (0 = Neutral 0/3000)
    var baseReputation: Int = 0
    var reaction: Reaction = .friendly
}

enum ReputationMeta {
    /// Ranks with the reputation they start at
    static let ranks: [(name: String, from: Int)] = [("Hated", -42000), ("Hostile", -6000), ("Unfriendly", -3000), ("Neutral", 0),
                                                      ("Friendly", 3000), ("Honored", 9000), ("Revered", 21000), ("Exalted", 42000)]
    static func rank(_ value: Int) -> String { ranks.last { value >= $0.from }?.name ?? "Hated" }
    /// Players have 128 reputation slots
    static let maxIndex = 127
    static let allRaces: UInt32 = 0x7FF
}

extension ClientPatch {
    struct FactionTables { var factions: DBCWriter?; var templates: DBCWriter? }

    func factionTables(chain: MPQChain, factions: [CustomFaction]? = nil) -> FactionTables {
        let list = factions ?? project.factions ?? []
        guard !list.isEmpty,
              var f = chain.read("DBFilesClient\\Faction.dbc", excluding: project.patchName).flatMap({ try? DBCFile(data: $0) }).map({ DBCWriter($0) }),
              var t = chain.read("DBFilesClient\\FactionTemplate.dbc", excluding: project.patchName).flatMap({ try? DBCFile(data: $0) }).map({ DBCWriter($0) }) else { return FactionTables() }
        for c in list {
            var r = Data(count: f.recordSize)
            DBCWriter.set(&r, 0, UInt32(c.id)); DBCWriter.set(&r, 1, UInt32(c.reputationIndex))
            DBCWriter.set(&r, 2, ReputationMeta.allRaces)                  // race mask 1: all races
            DBCWriter.set(&r, 10, UInt32(bitPattern: Int32(c.baseReputation)))
            DBCWriter.set(&r, 14, 1)                                         // visible in the reputation list
            DBCWriter.set(&r, 18, UInt32(c.parent))
            DBCWriter.set(&r, 19, Float(1).bitPattern); DBCWriter.set(&r, 20, Float(1).bitPattern)
            DBCWriter.set(&r, 21, 7); DBCWriter.set(&r, 22, 7)
            Self.put(c.name, at: 23, in: &r, &f); Self.put(c.description, at: 40, in: &r, &f)
            f.put(r)
            var q = Data(count: t.recordSize)
            let g = c.reaction.groups
            DBCWriter.set(&q, 0, UInt32(c.templateID)); DBCWriter.set(&q, 1, UInt32(c.id))
            DBCWriter.set(&q, 3, UInt32(g.0)); DBCWriter.set(&q, 4, UInt32(g.1)); DBCWriter.set(&q, 5, UInt32(g.2))
            t.put(q)
        }
        return FactionTables(factions: f, templates: t)
    }

    /// Next free faction ID, reputation slot and faction template ID.
    func nextFactionIDs(chain: MPQChain) -> (faction: Int, index: Int, template: Int) {
        func scan(_ n: String, _ field: Int) -> Int {
            guard let d = chain.read("DBFilesClient\\\(n).dbc", excluding: project.patchName), let f = try? DBCFile(data: d) else { return 0 }
            return (0..<f.recordCount).map { Int(Int32(bitPattern: f.uint($0, field))) }.max() ?? 0
        }
        let p = project.factions ?? []
        return (max(scan("Faction", 0), p.map(\.id).max() ?? 0) + 1,
                max(scan("Faction", 1), p.map(\.reputationIndex).max() ?? 0) + 1,
                max(scan("FactionTemplate", 0), p.map(\.templateID).max() ?? 0) + 1)
    }
}
