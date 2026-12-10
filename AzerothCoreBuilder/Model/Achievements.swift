import Foundation

/// What a player has to do for an achievement (Achievement_Criteria.dbc).
struct CustomCriterion: Codable, Hashable, Identifiable {
    var id: Int
    var type: Int
    var asset: Int = 0
    var quantity: Int = 1
    var description: String = ""
}

/// A new achievement (Achievement.dbc), sent to the server (achievement_dbc) and the client patch.
struct CustomAchievement: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    var description: String = ""
    var reward: String = ""
    var category: Int = 92
    var points: Int = 10
    var iconID: Int = 3454
    /// -1 both, 0 Horde, 1 Alliance
    var faction: Int = -1
    var criteria: [CustomCriterion] = []
}

/// A new title (CharTitles.dbc). Names use %s for the player's name.
struct CustomTitle: Codable, Hashable, Identifiable {
    var id: Int
    var maskID: Int
    var name: String
    var nameFemale: String = ""
}

enum AchievementMeta {
    /// Criteria types and what their asset is
    static let types: [(id: Int, name: String, asset: EntityKind?, assetLabel: String?)] = [
        (0, "Kill creature", .creature, nil), (27, "Complete quest", .quest, nil), (9, "Complete quests (count)", nil, nil),
        (14, "Complete daily quests (count)", nil, nil), (5, "Reach level", nil, nil), (8, "Complete achievement", nil, "Achievement"),
        (36, "Own item", .item, nil), (41, "Use item", .item, nil), (42, "Loot item", .item, nil), (57, "Equip item", .item, nil),
        (29, "Cast spell", nil, "Spell"), (28, "Be hit by spell", nil, "Spell"), (34, "Learn spell", nil, "Spell"),
        (68, "Use game object", .gameObject, nil), (72, "Fish in pool", .gameObject, nil),
        (43, "Explore area", nil, "WorldMapOverlay"), (46, "Reach reputation", nil, "Faction"), (7, "Reach skill level", nil, "Skill"),
        (1, "Win battleground", nil, "Map"), (56, "Honorable kills (count)", nil, nil), (54, "Do emote", nil, "Emote"),
        (62, "Gold from quest rewards", nil, nil), (67, "Loot gold", nil, nil), (113, "Earn honorable kills", nil, nil),
    ]
    static func typeName(_ t: Int) -> String { types.first { $0.id == t }?.name ?? "Type \(t)" }
}

extension ClientPatch {
    static func put(_ text: String, at field: Int, in rec: inout Data, _ w: inout DBCWriter) {
        let o = w.string(text)
        for i in 0..<16 { DBCWriter.set(&rec, field + i, o) }
        DBCWriter.set(&rec, field + 16, 0x00FF_FFFE)
    }

    func achievementRecord(_ a: CustomAchievement, _ w: inout DBCWriter) -> Data {
        var r = Data(count: w.recordSize)
        DBCWriter.set(&r, 0, UInt32(a.id)); DBCWriter.set(&r, 1, UInt32(bitPattern: Int32(a.faction))); DBCWriter.set(&r, 2, UInt32(bitPattern: -1))
        Self.put(a.name, at: 4, in: &r, &w); Self.put(a.description, at: 21, in: &r, &w)
        DBCWriter.set(&r, 38, UInt32(a.category)); DBCWriter.set(&r, 39, UInt32(a.points)); DBCWriter.set(&r, 42, UInt32(a.iconID))
        Self.put(a.reward, at: 43, in: &r, &w)
        return r
    }

    func criterionRecord(_ c: CustomCriterion, achievement: Int, order: Int, _ w: inout DBCWriter) -> Data {
        var r = Data(count: w.recordSize)
        DBCWriter.set(&r, 0, UInt32(c.id)); DBCWriter.set(&r, 1, UInt32(achievement)); DBCWriter.set(&r, 2, UInt32(c.type))
        DBCWriter.set(&r, 3, UInt32(c.asset)); DBCWriter.set(&r, 4, UInt32(c.quantity))
        Self.put(c.description, at: 9, in: &r, &w)
        DBCWriter.set(&r, 30, UInt32(order))
        return r
    }

    func titleRecord(_ t: CustomTitle, _ w: inout DBCWriter) -> Data {
        var r = Data(count: w.recordSize)
        DBCWriter.set(&r, 0, UInt32(t.id))
        Self.put(t.name, at: 2, in: &r, &w); Self.put(t.nameFemale.isEmpty ? t.name : t.nameFemale, at: 19, in: &r, &w)
        DBCWriter.set(&r, 36, UInt32(t.maskID))
        return r
    }

    struct AchievementTables { var achievements: DBCWriter?; var criteria: DBCWriter?; var titles: DBCWriter? }

    func achievementTables(chain: MPQChain, achievements: [CustomAchievement]? = nil, titles: [CustomTitle]? = nil) -> AchievementTables {
        let list = achievements ?? project.achievements ?? []
        let tl = titles ?? project.titles ?? []
        var out = AchievementTables()
        func open(_ n: String) -> DBCWriter? {
            chain.read("DBFilesClient\\\(n).dbc", excluding: project.patchName).flatMap { try? DBCFile(data: $0) }.map { DBCWriter($0) }
        }
        if !list.isEmpty, var a = open("Achievement"), var c = open("Achievement_Criteria") {
            for ach in list {
                a.put(achievementRecord(ach, &a))
                for (i, cr) in ach.criteria.enumerated() { c.put(criterionRecord(cr, achievement: ach.id, order: i + 1, &c)) }
            }
            out.achievements = a; out.criteria = c
        }
        if !tl.isEmpty, var t = open("CharTitles") {
            for title in tl { t.put(titleRecord(title, &t)) }
            out.titles = t
        }
        return out
    }

    /// Next free IDs: achievement, criterion, title, title mask bit (players have 192 title bits).
    func nextAchievementIDs(chain: MPQChain) -> (achievement: Int, criterion: Int, title: Int, mask: Int) {
        func maxField(_ n: String, _ f: Int) -> Int {
            guard let d = chain.read("DBFilesClient\\\(n).dbc", excluding: project.patchName), let dbc = try? DBCFile(data: d) else { return 0 }
            var m: UInt32 = 0
            for r in 0..<dbc.recordCount { m = max(m, dbc.uint(r, f)) }
            return Int(m)
        }
        let a = project.achievements ?? [], t = project.titles ?? []
        return (max(maxField("Achievement", 0), a.map(\.id).max() ?? 0) + 1,
                max(maxField("Achievement_Criteria", 0), a.flatMap(\.criteria).map(\.id).max() ?? 0) + 1,
                max(maxField("CharTitles", 0), t.map(\.id).max() ?? 0) + 1,
                max(maxField("CharTitles", 36), t.map(\.maskID).max() ?? 0) + 1)
    }
}
