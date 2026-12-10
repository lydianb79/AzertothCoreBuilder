import Foundation

/// A questline sketched on the map, created in one go: NPCs, spawns, quests, quest items, explore spots.
struct QuestPlan: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var map: Int = 0
    var npcs: [PlanNPC] = []
    var steps: [PlanStep] = []
}

struct PlanNPC: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var subname: String = ""
    /// An existing creature (or the one created for this plan); 0 = make a new one
    var entry: Int64 = 0
    /// New NPCs copy this creature's look and stats
    var looksLike: Int64 = 197
    var x: Double = 0, y: Double = 0, z: Double = 0
    var placed = false
    var spawned = false
}

struct PlanStep: Codable, Hashable, Identifiable {
    enum Objective: String, Codable, CaseIterable {
        case kill, collect, talk, explore
        var title: String { switch self { case .kill: "Kill"; case .collect: "Collect"; case .talk: "Talk to someone"; case .explore: "Go to a place" } }
    }
    var id = UUID()
    var title: String
    var level: Int = 10
    var story: String = ""
    var objectiveText: String = ""
    var completionText: String = ""
    var giver: UUID?
    /// nil = return to the giver
    var ender: UUID?
    var objective: Objective = .kill
    /// Creature to kill, or that drops the item
    var target: Int64 = 0
    var count: Int = 8
    /// Item to collect: an existing one, or a new quest item with this name
    var item: Int64 = 0
    var newItemName: String = ""
    var dropChance: Double = 40
    /// Where the objective happens (shown on the map; the explore spot)
    var x: Double = 0, y: Double = 0, z: Double = 0
    var placed = false
    var radius: Double = 15
    var money: Int = 0
    var xpTier: Int = 5
    /// Filled once created
    var questID: Int64 = 0
}

@MainActor
enum QuestPlanStore {
    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AzerothCore Builder", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("questplans.json")
    }
    static func load() -> [QuestPlan] { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([QuestPlan].self, from: $0) } ?? [] }
    static func save(_ plans: [QuestPlan]) {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(plans).write(to: url, options: .atomic)
    }
}

/// Turns a plan into SQL (and area triggers for the client patch).
@MainActor
enum QuestPlanBuilder {
    struct Result { var sql: [String]; var plan: QuestPlan; var triggers: [AreaTriggerDef]; var notes: [String] }

    static func build(_ input: QuestPlan, app: AppModel) async throws -> Result {
        guard let db = app.db else { throw MPQArchive.Failure(message: "Not connected") }
        var plan = input
        var sql: [String] = []
        var notes: [String] = []
        var triggers: [AreaTriggerDef] = []
        guard let ct = try await db.schema("creature_template"), let cs = try await db.schema("creature"),
              let qt = try await db.schema("quest_template") else { throw MPQArchive.Failure(message: "Missing tables") }
        let entryCol = await db.spawnEntryColumn("creature")

        // NPCs
        var nextCreature = try await db.nextFreeID(table: "creature_template", column: "entry", minimum: Prefs.customStart(.creature))
        var nextGUID = try await db.nextFreeID(table: "creature", column: "guid", minimum: CustomRanges.spawnGUID)
        for i in plan.npcs.indices {
            var n = plan.npcs[i]
            if n.entry == 0 {
                guard var row = try await db.fetchRows("creature_template", where: "`entry` = \(n.looksLike)").first else {
                    throw MPQArchive.Failure(message: "\(n.name): creature \(n.looksLike) to copy doesn't exist")
                }
                func set(_ c: String, _ v: SQLValue) { if let k = ct.resolve(c) { row[k] = v } }
                set("entry", .integer(nextCreature)); set("name", .text(n.name)); set("subname", .text(n.subname))
                let flags = row[ct.resolve("npcflag") ?? "npcflag"]?.int ?? 0
                set("npcflag", .integer(flags | 2))
                for c in ["difficulty_entry_1", "difficulty_entry_2", "difficulty_entry_3", "KillCredit1", "KillCredit2", "lootid", "pickpocketloot", "skinloot"] { set(c, .integer(0)) }
                set("ScriptName", .text("")); set("AIName", .text(""))
                sql.append(SQLBuilder.insert("creature_template", schema: ct, rows: [row])!)
                if let ms = try await db.schema("creature_template_model") {
                    let models = try await db.fetchRows("creature_template_model", where: "`CreatureID` = \(n.looksLike)").map { r -> [String: SQLValue] in
                        var v = r; v[ms.resolve("CreatureID") ?? "CreatureID"] = .integer(nextCreature); return v
                    }
                    if let s = SQLBuilder.insert("creature_template_model", schema: ms, rows: models) { sql.append(s) }
                }
                n.entry = nextCreature
                nextCreature += 1
            }
            if n.placed && !n.spawned {
                var s = cs.blankRow
                func set(_ c: String, _ v: SQLValue) { if let k = cs.resolve(c) { s[k] = v } }
                set("guid", .integer(nextGUID)); set(entryCol, .integer(n.entry)); set("map", .integer(Int64(plan.map)))
                set("position_x", .double(n.x)); set("position_y", .double(n.y)); set("position_z", .double(n.z)); set("orientation", .double(0))
                set("spawnMask", .integer(1)); set("phaseMask", .integer(1)); set("spawntimesecs", .integer(300)); set("equipment_id", .integer(1))
                set("Comment", .text("Questline \(plan.name)"))
                sql.append(SQLBuilder.insert("creature", schema: cs, rows: [s])!)
                nextGUID += 1
                n.spawned = true
            }
            plan.npcs[i] = n
        }
        func npc(_ id: UUID?) -> PlanNPC? { plan.npcs.first { $0.id == id } }

        // Quests
        var nextQuest = try await db.nextFreeID(table: "quest_template", column: "ID", minimum: Prefs.customStart(.quest))
        var nextItem = try await db.nextFreeID(table: "item_template", column: "entry", minimum: Prefs.customStart(.item))
        var nextTrigger = Int64((try? await db.query("SELECT COALESCE(MAX(`entry`), 0) FROM `areatrigger`"))?.rows.first?[0].int ?? 0)
        if let chain = app.client, let d = chain.read("DBFilesClient\\AreaTrigger.dbc", excluding: app.clientPatch.project.patchName), let f = try? DBCFile(data: d) {
            for r in 0..<f.recordCount { nextTrigger = max(nextTrigger, Int64(f.uint(r, 0))) }
        }
        nextTrigger = max(nextTrigger, (app.clientPatch.project.areaTriggers ?? []).map(\.id).max() ?? 0) + 1
        // IDs for the new quests first, so each knows the one before and after it
        var ids: [Int64] = plan.steps.map(\.questID)
        for i in ids.indices where ids[i] == 0 {
            if let g = npc(plan.steps[i].giver), g.entry > 0 { ids[i] = nextQuest; nextQuest += 1 }
            else { notes.append("\(plan.steps[i].title): no quest giver — skipped") }
        }
        for i in plan.steps.indices {
            var st = plan.steps[i]
            guard st.questID == 0, ids[i] > 0, let giver = npc(st.giver) else { continue }
            let ender = npc(st.ender) ?? giver
            let q = ids[i]
            let previous = i > 0 ? ids[i - 1] : 0
            let next = i + 1 < ids.count ? ids[i + 1] : 0
            var row = qt.blankRow
            func set(_ c: String, _ v: SQLValue) { if let k = qt.resolve(c) { row[k] = v } }
            set("ID", .integer(q)); set("LogTitle", .text(st.title)); set("QuestLevel", .integer(Int64(st.level))); set("MinLevel", .integer(Int64(max(1, st.level - 4))))
            set("QuestDescription", .text(st.story)); set("LogDescription", .text(st.objectiveText))
            set("QuestCompletionLog", .text("Return to \(ender.name).")); set("Flags", .integer(8))
            set("RewardMoney", .integer(Int64(st.money))); set("RewardXPDifficulty", .integer(Int64(st.xpTier)))
            switch st.objective {
            case .kill:
                if st.target > 0 { set("RequiredNpcOrGo1", .integer(st.target)); set("RequiredNpcOrGoCount1", .integer(Int64(st.count))) }
            case .collect:
                var item = st.item
                if item == 0 && !st.newItemName.isEmpty, let its = try await db.schema("item_template") {
                    item = nextItem; nextItem += 1
                    var ir = its.blankRow
                    func iset(_ c: String, _ v: SQLValue) { if let k = its.resolve(c) { ir[k] = v } }
                    iset("entry", .integer(item)); iset("class", .integer(12)); iset("subclass", .integer(0)); iset("name", .text(st.newItemName))
                    iset("displayid", .integer(7629)); iset("Quality", .integer(1)); iset("bonding", .integer(4)); iset("maxcount", .integer(Int64(st.count)))
                    iset("stackable", .integer(Int64(max(st.count, 1)))); iset("Material", .integer(-1)); iset("startquest", .integer(0)); iset("VerifiedBuild", .integer(0))
                    sql.append(SQLBuilder.insert("item_template", schema: its, rows: [ir])!)
                    st.item = item
                }
                if item > 0 { set("RequiredItemId1", .integer(item)); set("RequiredItemCount1", .integer(Int64(st.count))) }
                if item > 0 && st.target > 0 {
                    let lr = try await db.query("SELECT `lootid` FROM `creature_template` WHERE `entry` = \(st.target)")
                    var loot = lr.rows.first?[0].int ?? 0
                    if loot == 0 {
                        loot = st.target
                        sql.append("UPDATE `creature_template` SET `lootid` = \(loot) WHERE `entry` = \(st.target);")
                        notes.append("Creature \(st.target) had no loot table; it now uses loot \(loot).")
                    }
                    sql.append("DELETE FROM `creature_loot_template` WHERE `Entry` = \(loot) AND `Item` = \(item);")
                    sql.append("INSERT INTO `creature_loot_template` (`Entry`, `Item`, `Reference`, `Chance`, `QuestRequired`, `LootMode`, `GroupId`, `MinCount`, `MaxCount`, `Comment`) VALUES (\(loot), \(item), 0, \(st.dropChance), 1, 1, 0, 1, 1, \(SQL.quote(st.title)));")
                }
            case .explore:
                if st.placed {
                    let t = AreaTriggerDef(id: nextTrigger, map: Int64(plan.map), x: st.x, y: st.y, z: st.z, radius: st.radius, length: 0, width: 0, height: 0, orientation: 0)
                    nextTrigger += 1
                    triggers.append(t)
                    sql.append("INSERT INTO `areatrigger` (`entry`, `map`, `x`, `y`, `z`, `radius`, `length`, `width`, `height`, `orientation`) VALUES (\(t.id), \(t.map), \(t.x), \(t.y), \(t.z), \(t.radius), 0, 0, 0, 0);")
                    sql.append("INSERT INTO `areatrigger_involvedrelation` (`id`, `quest`) VALUES (\(t.id), \(q));")
                    set("AreaDescription", .text(st.objectiveText))
                } else { notes.append("\(st.title): the place to go isn't set on the map") }
            case .talk: break
            }
            sql.append(SQLBuilder.insert("quest_template", schema: qt, rows: [row])!)
            if previous > 0 || next > 0 || st.objective == .explore {
                sql.append("INSERT INTO `quest_template_addon` (`ID`, `PrevQuestID`, `NextQuestID`, `SpecialFlags`) VALUES (\(q), \(previous), \(next), \(st.objective == .explore ? 2 : 0));")
            }
            // A quest created earlier now leads on to this one
            if i > 0, input.steps[i - 1].questID > 0 {
                let p = input.steps[i - 1].questID
                if ((try? await db.query("SELECT COUNT(*) FROM `quest_template_addon` WHERE `ID` = \(p)"))?.rows.first?[0].int ?? 0) > 0 {
                    sql.append("UPDATE `quest_template_addon` SET `NextQuestID` = \(q) WHERE `ID` = \(p);")
                } else {
                    sql.append("INSERT INTO `quest_template_addon` (`ID`, `NextQuestID`) VALUES (\(p), \(q));")
                }
            }
            if !st.completionText.isEmpty {
                sql.append("INSERT INTO `quest_offer_reward` (`ID`, `RewardText`) VALUES (\(q), \(SQL.quote(st.completionText)));")
            }
            sql.append("INSERT INTO `creature_queststarter` (`id`, `quest`) VALUES (\(giver.entry), \(q));")
            sql.append("INSERT INTO `creature_questender` (`id`, `quest`) VALUES (\(ender.entry), \(q));")
            st.questID = q
            plan.steps[i] = st
        }
        return Result(sql: sql, plan: plan, triggers: triggers, notes: notes)
    }
}
