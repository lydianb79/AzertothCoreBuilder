import SwiftUI

/// Custom ID ranges for tables that are not top-level entities.
enum CustomRanges {
    static let gossipMenu: Int64 = 100_000
    static let npcText: Int64 = 1_000_000
    static let trainer: Int64 = 1_000
    /// Spawn GUIDs (creature & gameobject) — above stock data (~5.7M) so future AzerothCore updates can't collide.
    static let spawnGUID: Int64 = 10_000_000
    /// waypoint_data ids for paths not following the guid × 10 convention (stock max ~53M).
    static let movementPath: Int64 = 60_000_000
    /// waypoints (SmartAI escort) entries when the creature entry is taken (stock max ~11M).
    static let escortPath: Int64 = 20_000_000

    /// Preferred ID if free, otherwise the next free one in the custom range.
    static func preferred(_ id: Int64, table: String, column: String, fallback: Int64, db: WorldDatabase) async -> Int64 {
        if id > 0, (try? await db.exists(table: table, column: column, value: id)) == false { return id }
        return (try? await db.nextFreeID(table: table, column: column, minimum: fallback)) ?? fallback
    }
}

enum GossipEnums {
    static let icon = EnumDef([
        (0, "Chat bubble"), (1, "Vendor bag"), (2, "Flight path"), (3, "Trainer book"), (4, "Interact (gear)"),
        (5, "Interact 2 (gear)"), (6, "Money bag"), (7, "Talk (…)"), (8, "Tabard"), (9, "Battle (swords)"), (10, "Yellow dot"),
    ])
    static let iconSymbol: [Int64: String] = [
        0: "bubble.left.fill", 1: "bag.fill", 2: "paperplane.fill", 3: "book.closed.fill", 4: "gearshape.fill",
        5: "gearshape.2.fill", 6: "dollarsign.circle.fill", 7: "ellipsis.bubble.fill", 8: "tshirt.fill", 9: "shield.lefthalf.filled", 10: "circle.fill",
    ]
    static let optionType = EnumDef([
        (0, "None"), (1, "Gossip (submenu / script)"), (2, "Quest Giver"), (3, "Vendor"), (4, "Flight Master"), (5, "Trainer"),
        (6, "Spirit Healer"), (7, "Spirit Guide"), (8, "Innkeeper (bind)"), (9, "Banker"), (10, "Petitioner"), (11, "Tabard Designer"),
        (12, "Battlemaster"), (13, "Auctioneer"), (14, "Stable Master"), (15, "Repair"), (16, "Unlearn Talents"),
        (17, "Unlearn Pet Talents"), (18, "Learn Dual Spec"), (19, "Outdoor PvP"), (20, "Dual Spec Info"),
    ])
    /// NPC flag each option type needs to be shown.
    static let requiredNpcFlag: [Int64: Int64] = [
        1: 0x1, 2: 0x2, 3: 0x80, 4: 0x2000, 5: 0x10, 6: 0x4000, 7: 0x8000, 8: 0x10000, 9: 0x20000, 10: 0x40000,
        11: 0x80000, 12: 0x100000, 13: 0x200000, 14: 0x400000, 15: 0x1000, 16: 0x10, 17: 0x10, 18: 0x10, 20: 0x10,
    ]
    static let trainerType = EnumDef([(0, "Class"), (1, "Mount / Riding"), (2, "Profession"), (3, "Pet")])
    static let classes = EnumDef([(1, "Warrior"), (2, "Paladin"), (3, "Hunter"), (4, "Rogue"), (5, "Priest"), (6, "Death Knight"),
                                  (7, "Shaman"), (8, "Mage"), (9, "Warlock"), (11, "Druid")])
}

/// Anything edited alongside the main record and saved in the same transaction.
@MainActor
protocol SubEditor: AnyObject {
    var isDirty: Bool { get }
    func pendingStatements(owner: RecordEditorModel) -> [String]
    /// `customOnly`: skip shared/stock data (used by module export so stock rows aren't frozen).
    func exportStatements(owner: RecordEditorModel, customOnly: Bool) -> [String]
    func deleteStatements(owner: RecordEditorModel) -> [String]
    var reloadCommands: [String] { get }
    func reload(owner: RecordEditorModel) async
    func revert()
}

// MARK: - Gossip

struct NPCTextState {
    var values: [String: SQLValue]
    var original: [String: SQLValue]?
    /// broadcast_text MaleText/FemaleText for slots whose own text is empty.
    var broadcast: [Int: String] = [:]
}

@MainActor
@Observable
final class GossipModel: SubEditor {
    var menuSchema: TableSchema?
    var optionSchema: TableSchema?
    var textSchema: TableSchema?

    /// MenuID → text IDs (gossip_menu rows)
    var menus: [Int64: [Int64]] = [:]
    private var originalMenus: [Int64: [Int64]] = [:]
    /// MenuID → options
    var options: [Int64: [RelatedRow]] = [:]
    private var originalOptions: [Int64: [[String: SQLValue]]] = [:]
    var texts: [Int64: NPCTextState] = [:]
    /// MenuID → number of creatures using it as their root menu.
    var usage: [Int64: Int64] = [:]
    private var originalUsage: [Int64: Int64] = [:]
    var isLoaded = false

    // MARK: Load

    func load(root: Int64, db: WorldDatabase) async throws {
        menuSchema = try await db.schema("gossip_menu")
        optionSchema = try await db.schema("gossip_menu_option")
        textSchema = try await db.schema("npc_text")
        menus = [:]; options = [:]; texts = [:]; usage = [:]
        guard root > 0 else { snapshot(); isLoaded = true; return }

        var queue: [Int64] = [root]
        var seen = Set<Int64>()
        while let m = queue.first, seen.count < 60 {
            queue.removeFirst()
            guard seen.insert(m).inserted else { continue }
            let rows = try await db.fetchRows("gossip_menu", where: "`MenuID` = \(m)", orderBy: "`TextID`")
            menus[m] = rows.compactMap { $0["TextID"]?.int }
            let opts = try await db.fetchRows("gossip_menu_option", where: "`MenuID` = \(m)", orderBy: "`OptionID`")
            options[m] = opts.map { RelatedRow(values: $0) }
            for o in opts { if let a = o["ActionMenuID"]?.int, a > 0, !seen.contains(a) { queue.append(a) } }
        }
        let textIDs = Set(menus.values.flatMap { $0 })
        if !textIDs.isEmpty {
            let rows = try await db.fetchRows("npc_text", where: "`ID` IN (\(textIDs.map(String.init).joined(separator: ",")))")
            for r in rows { if let id = r["ID"]?.int { texts[id] = NPCTextState(values: r, original: r) } }
            try await loadBroadcasts(db)
        }
        let menuList = menus.keys.map(String.init).joined(separator: ",")
        if !menuList.isEmpty {
            let r = try await db.query("SELECT `gossip_menu_id`, COUNT(*) FROM `creature_template` WHERE `gossip_menu_id` IN (\(menuList)) GROUP BY `gossip_menu_id`")
            for row in r.rows { if let m = row[0].int { usage[m] = row[1].int ?? 0 } }
        }
        snapshot()
        isLoaded = true
    }

    private func loadBroadcasts(_ db: WorldDatabase) async throws {
        var wanted: [Int64: [(Int64, Int)]] = [:]   // broadcast id → [(text id, slot)]
        for (id, t) in texts {
            for slot in 0..<8 {
                let own = (t.values["text\(slot)_0"]?.string ?? "") + (t.values["text\(slot)_1"]?.string ?? "")
                if own.isEmpty, let b = t.values["BroadcastTextID\(slot)"]?.int, b > 0 { wanted[b, default: []].append((id, slot)) }
            }
        }
        guard !wanted.isEmpty, try await db.schema("broadcast_text") != nil else { return }
        let r = try await db.fetchRows("broadcast_text", where: "`ID` IN (\(wanted.keys.map(String.init).joined(separator: ",")))")
        for row in r {
            guard let b = row["ID"]?.int else { continue }
            let text = [row["MaleText"]?.string, row["FemaleText"]?.string].compactMap { $0 }.first { !$0.isEmpty } ?? ""
            for (tid, slot) in wanted[b] ?? [] { texts[tid]?.broadcast[slot] = text }
        }
    }

    private func snapshot() {
        originalUsage = usage
        originalMenus = menus
        originalOptions = options.mapValues { $0.map(\.values) }
    }

    // MARK: Accessors

    func greeting(_ textID: Int64) -> String {
        guard let t = texts[textID] else { return "" }
        for slot in 0..<8 {
            let s = t.values["text\(slot)_0"]?.string ?? ""
            if !s.isEmpty { return s }
            let f = t.values["text\(slot)_1"]?.string ?? ""
            if !f.isEmpty { return f }
            if let b = t.broadcast[slot], !b.isEmpty { return b }
        }
        return ""
    }

    func textBinding(_ id: Int64, _ column: String) -> Binding<SQLValue> {
        Binding(get: { self.texts[id]?.values[column] ?? .null },
                set: { self.texts[id]?.values[column] = $0 })
    }

    func optionBinding(_ menu: Int64, _ row: UUID, _ column: String) -> Binding<SQLValue> {
        Binding(get: { self.options[menu]?.first { $0.id == row }?.values[column] ?? .null },
                set: { v in
                    guard let i = self.options[menu]?.firstIndex(where: { $0.id == row }) else { return }
                    self.options[menu]![i].values[column] = v
                })
    }

    func int(_ r: RelatedRow, _ c: String) -> Int64 { r.values[c]?.int ?? 0 }

    // MARK: Editing

    func newMenu(_ db: WorldDatabase) async throws -> Int64 {
        let fromDB = try await db.nextFreeID(table: "gossip_menu", column: "MenuID", minimum: CustomRanges.gossipMenu)
        var id = fromDB
        while menus[id] != nil { id += 1 }
        let text = try await newText(db)
        menus[id] = [text]
        options[id] = []
        return id
    }

    func newText(_ db: WorldDatabase) async throws -> Int64 {
        var id = try await db.nextFreeID(table: "npc_text", column: "ID", minimum: CustomRanges.npcText)
        while texts[id] != nil { id += 1 }
        guard let s = textSchema else { return id }
        var v = s.blankRow
        v["ID"] = .integer(id)
        v["text0_0"] = .text("Greetings, $N.")
        if let p = s.resolve("Probability0") { v[p] = .double(1) }
        texts[id] = NPCTextState(values: v, original: nil)
        return id
    }

    @discardableResult
    func addOption(to menu: Int64, text: String = "I'd like to…", icon: Int64 = 0, type: Int64 = 1) -> UUID? {
        guard let s = optionSchema else { return nil }
        var v = s.blankRow
        let next = (options[menu]?.compactMap { $0.values["OptionID"]?.int }.max() ?? -1) + 1
        v["MenuID"] = .integer(menu)
        v["OptionID"] = .integer(next)
        v["OptionIcon"] = .integer(icon)
        v["OptionText"] = .text(text)
        v["OptionType"] = .integer(type)
        v["OptionNpcFlag"] = .integer(GossipEnums.requiredNpcFlag[type] ?? 1)
        let row = RelatedRow(values: v)
        options[menu, default: []].append(row)
        return row.id
    }

    func removeOption(_ menu: Int64, _ id: UUID) { options[menu]?.removeAll { $0.id == id } }

    func moveOption(_ menu: Int64, _ id: UUID, by delta: Int) {
        guard var list = options[menu], let i = list.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard j >= 0, j < list.count else { return }
        list.swapAt(i, j)
        for k in list.indices { list[k].values["OptionID"] = .integer(Int64(k)) }
        options[menu] = list
    }

    /// Creates a submenu and points the option at it.
    func addSubmenu(for menu: Int64, option: UUID, db: WorldDatabase) async throws -> Int64 {
        let m = try await newMenu(db)
        optionBinding(menu, option, "ActionMenuID").wrappedValue = .integer(m)
        if (optionBinding(menu, option, "OptionType").wrappedValue.int ?? 0) == 0 {
            optionBinding(menu, option, "OptionType").wrappedValue = .integer(1)
        }
        return m
    }

    /// Copies a (shared) menu tree to fresh IDs so edits only affect this creature. Returns the new root.
    func makePrivateCopy(root: Int64, db: WorldDatabase) async throws -> Int64 {
        var map: [Int64: Int64] = [:]
        let old = Array(menus.keys)
        for m in old {
            var id = try await db.nextFreeID(table: "gossip_menu", column: "MenuID", minimum: CustomRanges.gossipMenu)
            while menus[id] != nil || map.values.contains(id) { id += 1 }
            map[m] = id
        }
        // Copy the texts too, so editing the greeting doesn't change other NPCs.
        var textMap: [Int64: Int64] = [:]
        var nextText = try await db.nextFreeID(table: "npc_text", column: "ID", minimum: CustomRanges.npcText)
        for t in Set(menus.values.flatMap { $0 }).sorted() {
            while texts[nextText] != nil { nextText += 1 }
            textMap[t] = nextText
            if var v = texts[t]?.values {
                v["ID"] = .integer(nextText)
                // Materialise broadcast text so the copy is self-contained and editable
                for (slot, b) in texts[t]?.broadcast ?? [:] where (v["text\(slot)_0"]?.string ?? "").isEmpty {
                    v["text\(slot)_0"] = .text(b)
                }
                texts[nextText] = NPCTextState(values: v, original: nil)
            }
            nextText += 1
        }
        var newMenus: [Int64: [Int64]] = [:]
        var newOptions: [Int64: [RelatedRow]] = [:]
        for m in old {
            let n = map[m]!
            newMenus[n] = (menus[m] ?? []).map { textMap[$0] ?? $0 }
            newOptions[n] = (options[m] ?? []).map { r in
                var v = r.values
                v["MenuID"] = .integer(n)
                if let a = v["ActionMenuID"]?.int, let na = map[a] { v["ActionMenuID"] = .integer(na) }
                return RelatedRow(values: v)
            }
        }
        menus = newMenus
        options = newOptions
        usage = [:]
        return map[root] ?? root
    }

    // MARK: Dirty / SQL

    private func norm(_ rows: [[String: SQLValue]], _ s: TableSchema?) -> [[String: SQLValue]] {
        guard let s else { return rows }
        return rows.map { r in
            var o: [String: SQLValue] = [:]
            for c in s.columns { o[c.name] = c.coerce(r[c.name] ?? c.initialValue) }
            return o
        }
    }

    private var dirtyMenus: Set<Int64> {
        var out = Set<Int64>()
        // Only menus in the current tree are ever written. Menus that dropped out (e.g. after
        // "Make Private Copy") are left untouched, because other NPCs may still use them.
        for m in menus.keys {
            if (menus[m] ?? []).sorted() != (originalMenus[m] ?? []).sorted() { out.insert(m) }
            let a = norm((options[m] ?? []).map(\.values), optionSchema)
            let b = norm(originalOptions[m] ?? [], optionSchema)
            if a != b { out.insert(m) }
        }
        return out
    }

    private var dirtyTexts: [Int64] {
        texts.compactMap { id, t in
            guard let o = t.original else { return id }
            return norm([t.values], textSchema) == norm([o], textSchema) ? nil : id
        }.sorted()
    }

    var isDirty: Bool { isLoaded && (!dirtyMenus.isEmpty || !dirtyTexts.isEmpty) }

    private func statements(menus ms: [Int64], texts ts: [Int64]) -> [String] {
        var out: [String] = []
        if !ms.isEmpty, let ms_ = menuSchema, let os = optionSchema {
            let list = ms.sorted().map(String.init).joined(separator: ",")
            out.append("DELETE FROM `gossip_menu` WHERE `MenuID` IN (\(list));")
            let menuRows = ms.sorted().flatMap { m in (menus[m] ?? []).map { ["MenuID": SQLValue.integer(m), "TextID": .integer($0)] } }
            if let s = SQLBuilder.insert("gossip_menu", schema: ms_, rows: menuRows) { out.append(s) }
            out.append("DELETE FROM `gossip_menu_option` WHERE `MenuID` IN (\(list));")
            let optRows = ms.sorted().flatMap { m in (options[m] ?? []).map { r -> [String: SQLValue] in var v = r.values; v["MenuID"] = .integer(m); return v } }
            if let s = SQLBuilder.insert("gossip_menu_option", schema: os, rows: optRows) { out.append(s) }
        }
        if !ts.isEmpty, let s = textSchema {
            out.append("DELETE FROM `npc_text` WHERE `ID` IN (\(ts.map(String.init).joined(separator: ",")));")
            if let ins = SQLBuilder.insert("npc_text", schema: s, rows: ts.compactMap { texts[$0]?.values }) { out.append(ins) }
        }
        return out
    }

    func pendingStatements(owner: RecordEditorModel) -> [String] {
        guard isDirty else { return [] }
        return statements(menus: Array(dirtyMenus), texts: dirtyTexts)
    }

    func exportStatements(owner: RecordEditorModel, customOnly: Bool) -> [String] {
        guard !menus.isEmpty else { return [] }
        let ms = menus.keys.filter { !customOnly || $0 >= CustomRanges.gossipMenu }
        let ts = texts.keys.filter { !customOnly || $0 >= CustomRanges.npcText }
        return statements(menus: Array(ms), texts: Array(ts))
    }

    /// Menus can be shared between creatures, so deleting a creature never deletes its gossip.
    func deleteStatements(owner: RecordEditorModel) -> [String] { [] }

    var reloadCommands: [String] { isDirty ? ["reload gossip_menu", "reload gossip_menu_option"] : [] }

    func reload(owner: RecordEditorModel) async {
        guard let db = owner.app.db else { return }
        try? await load(root: owner.value("gossip_menu_id").int ?? 0, db: db)
    }

    func revert() {
        usage = originalUsage
        menus = originalMenus
        options = originalOptions.mapValues { $0.map { RelatedRow(values: $0) } }
        texts = texts.compactMapValues { t in t.original.map { NPCTextState(values: $0, original: $0, broadcast: t.broadcast) } }
    }

    // MARK: Validation

    func issues(npcFlag: Int64, hasTrainer: Bool, root: Int64) -> [SmartIssue] {
        var out: [SmartIssue] = []
        if root > 0 && npcFlag & 0x1 == 0 {
            out.append(SmartIssue(severity: .error, message: "The NPC has a gossip menu but not the Gossip NPC flag, so it won't open."))
        }
        for (m, opts) in options {
            for o in opts {
                let type = int(o, "OptionType")
                if let need = GossipEnums.requiredNpcFlag[type], npcFlag & need == 0, root > 0 {
                    let name = GossipEnums.optionType.name(for: type) ?? "\(type)"
                    out.append(SmartIssue(severity: .warning, message: "Option “\(o.values["OptionText"]?.string ?? "")” (\(name)) needs the matching NPC flag, which this creature lacks."))
                }
                let a = int(o, "ActionMenuID")
                if a > 0 && menus[a] == nil {
                    out.append(SmartIssue(severity: .warning, message: "Option in menu \(m) opens menu \(a), which has no gossip_menu rows."))
                }
            }
            if (menus[m] ?? []).isEmpty {
                out.append(SmartIssue(severity: .warning, message: "Menu \(m) has no text (gossip_menu row), the client shows an empty window."))
            }
        }
        if hasTrainer && root > 0 && !(options.values.flatMap { $0 }.contains { int($0, "OptionType") == 5 }) {
            out.append(SmartIssue(severity: .warning, message: "This NPC is a trainer with a gossip menu, but no option of type Trainer — players can't open the trainer window."))
        }
        return out
    }
}

// MARK: - Trainer

@MainActor
@Observable
final class TrainerModel: SubEditor {
    var linkSchema: TableSchema?
    var trainerSchema: TableSchema?
    var spellSchema: TableSchema?

    private(set) var creatureID: Int64
    /// creature_default_trainer.TrainerId (0 = not a trainer)
    var trainerID: Int64 = 0
    private var originalTrainerID: Int64 = 0
    var trainer: [String: SQLValue]?
    private var originalTrainer: [String: SQLValue]?
    var spells: [RelatedRow] = []
    private var originalSpells: [[String: SQLValue]] = []
    /// How many creatures use this trainer.
    var sharedCount: Int64 = 0
    var isLoaded = false
    var available: Bool { linkSchema != nil && trainerSchema != nil && spellSchema != nil }

    init(creatureID: Int64) { self.creatureID = creatureID }

    func setCreatureID(_ id: Int64) { creatureID = id }

    func load(db: WorldDatabase, isNew: Bool) async throws {
        linkSchema = try await db.schema("creature_default_trainer")
        trainerSchema = try await db.schema("trainer")
        spellSchema = try await db.schema("trainer_spell")
        guard available else { return }
        trainerID = 0
        if !isNew {
            trainerID = try await db.fetchRows("creature_default_trainer", where: "`CreatureId` = \(creatureID)").first?["TrainerId"]?.int ?? 0
        }
        originalTrainerID = trainerID
        try await loadTrainer(db)
        originalTrainer = trainer
        originalSpells = spells.map(\.values)
        isLoaded = true
    }

    /// Loads the trainer row and spells for the current trainerID (used when switching trainers).
    func loadTrainer(_ db: WorldDatabase) async throws {
        guard trainerID > 0 else { trainer = nil; spells = []; sharedCount = 0; return }
        trainer = try await db.fetchRows("trainer", where: "`Id` = \(trainerID)").first
        spells = try await db.fetchRows("trainer_spell", where: "`TrainerId` = \(trainerID)", orderBy: "`ReqLevel`, `SpellId`").map { RelatedRow(values: $0) }
        sharedCount = try await db.count("creature_default_trainer", where: "`TrainerId` = \(trainerID) AND `CreatureId` <> \(creatureID)")
    }

    /// Switch to another existing trainer. Its current DB state becomes the baseline.
    func use(_ id: Int64, db: WorldDatabase) async throws {
        trainerID = id
        try await loadTrainer(db)
        originalTrainer = trainer
        originalSpells = spells.map(\.values)
    }

    func createNew(db: WorldDatabase, type: Int64, requirement: Int64, greeting: String) async throws {
        guard let s = trainerSchema else { return }
        trainerID = try await db.nextFreeID(table: "trainer", column: "Id", minimum: CustomRanges.trainer)
        var v = s.blankRow
        v["Id"] = .integer(trainerID); v["Type"] = .integer(type); v["Requirement"] = .integer(requirement)
        v["Greeting"] = .text(greeting)
        trainer = v
        originalTrainer = nil
        spells = []
        originalSpells = []
        sharedCount = 0
    }

    func remove() { trainerID = 0; trainer = nil; spells = [] }

    /// Copies a shared trainer (row + spells) to a new ID owned by this creature.
    func makePrivateCopy(db: WorldDatabase) async throws {
        guard var t = trainer else { return }
        let newID = try await db.nextFreeID(table: "trainer", column: "Id", minimum: CustomRanges.trainer)
        t["Id"] = .integer(newID)
        trainerID = newID
        trainer = t
        originalTrainer = nil
        spells = spells.map { var v = $0.values; v["TrainerId"] = .integer(newID); return RelatedRow(values: v) }
        originalSpells = []
        sharedCount = 0
    }

    func trainerBinding(_ c: String) -> Binding<SQLValue> {
        Binding(get: { self.trainer?[c] ?? .null }, set: { self.trainer?[c] = $0 })
    }

    func spellBinding(_ row: UUID, _ c: String) -> Binding<SQLValue> {
        Binding(get: { self.spells.first { $0.id == row }?.values[c] ?? .null },
                set: { v in if let i = self.spells.firstIndex(where: { $0.id == row }) { self.spells[i].values[c] = v } })
    }

    @discardableResult
    func addSpell(_ spell: Int64 = 0, level: Int64 = 1, cost: Int64 = 100) -> UUID? {
        guard let s = spellSchema else { return nil }
        var v = s.blankRow
        v["TrainerId"] = .integer(trainerID); v["SpellId"] = .integer(spell); v["ReqLevel"] = .integer(level); v["MoneyCost"] = .integer(cost)
        let r = RelatedRow(values: v)
        spells.append(r)
        return r.id
    }

    func removeSpell(_ id: UUID) { spells.removeAll { $0.id == id } }

    private func norm(_ rows: [[String: SQLValue]], _ s: TableSchema?) -> [[String: SQLValue]] {
        guard let s else { return rows }
        return rows.map { r in
            var o: [String: SQLValue] = [:]
            for c in s.columns { o[c.name] = c.coerce(r[c.name] ?? c.initialValue) }
            return o
        }.sorted { ($0["SpellId"]?.int ?? 0) < ($1["SpellId"]?.int ?? 0) }
    }

    private var linkDirty: Bool { trainerID != originalTrainerID }
    private var trainerDirty: Bool {
        guard let t = trainer else { return false }
        guard let o = originalTrainer else { return true }
        return norm([t], trainerSchema) != norm([o], trainerSchema)
    }
    private var spellsDirty: Bool { trainer != nil && norm(spells.map(\.values), spellSchema) != norm(originalSpells, spellSchema) }

    var isDirty: Bool { isLoaded && (linkDirty || trainerDirty || spellsDirty) }

    func pendingStatements(owner: RecordEditorModel) -> [String] {
        guard isDirty, let ls = linkSchema, let ts = trainerSchema, let ss = spellSchema else { return [] }
        var out: [String] = []
        let cid = owner.recordID
        if linkDirty || owner.isNew {
            out.append("DELETE FROM `creature_default_trainer` WHERE `CreatureId` = \(cid);")
            if trainerID > 0, let s = SQLBuilder.insert("creature_default_trainer", schema: ls, rows: [["CreatureId": .integer(cid), "TrainerId": .integer(trainerID)]]) { out.append(s) }
        }
        if trainerDirty, let t = trainer {
            out.append("DELETE FROM `trainer` WHERE `Id` = \(trainerID);")
            if let s = SQLBuilder.insert("trainer", schema: ts, rows: [t]) { out.append(s) }
        }
        if spellsDirty {
            out.append("DELETE FROM `trainer_spell` WHERE `TrainerId` = \(trainerID);")
            let rows = spells.map { r -> [String: SQLValue] in var v = r.values; v["TrainerId"] = .integer(trainerID); return v }
            if let s = SQLBuilder.insert("trainer_spell", schema: ss, rows: rows) { out.append(s) }
        }
        return out
    }

    func exportStatements(owner: RecordEditorModel, customOnly: Bool) -> [String] {
        guard trainerID > 0, let ls = linkSchema, let ts = trainerSchema, let ss = spellSchema, let t = trainer else { return [] }
        var out = ["DELETE FROM `creature_default_trainer` WHERE `CreatureId` = \(owner.recordID);"]
        if let s = SQLBuilder.insert("creature_default_trainer", schema: ls, rows: [["CreatureId": .integer(owner.recordID), "TrainerId": .integer(trainerID)]]) { out.append(s) }
        // A stock trainer is only linked, never copied into the module.
        if customOnly && trainerID < CustomRanges.trainer { return out }
        out.append("DELETE FROM `trainer` WHERE `Id` = \(trainerID);")
        if let s = SQLBuilder.insert("trainer", schema: ts, rows: [t]) { out.append(s) }
        out.append("DELETE FROM `trainer_spell` WHERE `TrainerId` = \(trainerID);")
        if let s = SQLBuilder.insert("trainer_spell", schema: ss, rows: spells.map(\.values)) { out.append(s) }
        return out
    }

    /// Only the link is removed — the trainer itself may be shared.
    func deleteStatements(owner: RecordEditorModel) -> [String] {
        linkSchema == nil ? [] : ["DELETE FROM `creature_default_trainer` WHERE `CreatureId` = \(owner.recordID);"]
    }

    var reloadCommands: [String] { isDirty ? ["reload trainer"] : [] }

    func reload(owner: RecordEditorModel) async {
        guard let db = owner.app.db else { return }
        creatureID = owner.recordID
        try? await load(db: db, isNew: false)
    }

    func revert() {
        trainerID = originalTrainerID
        trainer = originalTrainer
        spells = originalSpells.map { RelatedRow(values: $0) }
    }

    /// Copy for a duplicated creature: same trainer, link is new.
    func copy(for newCreature: Int64) -> TrainerModel {
        let t = TrainerModel(creatureID: newCreature)
        t.linkSchema = linkSchema; t.trainerSchema = trainerSchema; t.spellSchema = spellSchema
        t.trainerID = trainerID; t.originalTrainerID = 0
        t.trainer = trainer; t.originalTrainer = originalTrainer
        t.spells = spells; t.originalSpells = originalSpells
        t.sharedCount = sharedCount + 1
        t.isLoaded = true
        return t
    }
}
