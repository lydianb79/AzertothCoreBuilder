import Foundation

/// What the `conditions` table's columns mean, per source type and condition type (AzerothCore ConditionMgr).
enum ConditionMeta {
    /// A value column of a condition or source: label and editor (nil = not used).
    struct Param: Sendable {
        let label: String
        let kind: FieldKind
        init(_ label: String, _ kind: FieldKind = .integer) { self.label = label; self.kind = kind }
    }

    struct SourceType: Sendable {
        let id: Int64
        let name: String
        /// What it means in a sentence ("Item drops from a creature")
        let summary: String
        let group: Param?
        let entry: Param?
        let sourceId: Param?
        /// Labels for ConditionTarget 0 / 1
        let targets: [String]
        var reload = "reload conditions"
    }

    struct ConditionType: Sendable {
        let id: Int64
        let name: String
        /// "{1}" … "{3}" are replaced by value names
        let sentence: String
        let values: [Param?]
        var category = "Player"
    }

    static let loot = ["the looting player"]
    private static func lootSource(_ id: Int64, _ name: String, _ table: String, _ owner: String) -> SourceType {
        SourceType(id: id, name: name, summary: "An item in \(table) only drops when the conditions are true",
                   group: Param("\(owner) loot ID"), entry: Param("Item", .reference(.item)), sourceId: nil, targets: loot)
    }

    static let sources: [SourceType] = [
        lootSource(1, "Creature loot", "creature_loot_template", "Creature"),
        lootSource(2, "Disenchant loot", "disenchant_loot_template", "Disenchant"),
        lootSource(3, "Fishing loot", "fishing_loot_template", "Zone"),
        lootSource(4, "Game object loot", "gameobject_loot_template", "Object"),
        lootSource(5, "Item loot (containers)", "item_loot_template", "Container item"),
        lootSource(6, "Mail loot", "mail_loot_template", "Mail"),
        lootSource(7, "Milling loot", "milling_loot_template", "Herb"),
        lootSource(8, "Pickpocket loot", "pickpocketing_loot_template", "Pickpocket"),
        lootSource(9, "Prospecting loot", "prospecting_loot_template", "Ore"),
        lootSource(10, "Shared loot (reference)", "reference_loot_template", "Reference"),
        lootSource(11, "Skinning loot", "skinning_loot_template", "Skinning"),
        lootSource(12, "Spell loot", "spell_loot_template", "Spell"),
        SourceType(id: 13, name: "Spell targets", summary: "Which units a spell's area or chain effect can hit",
                   group: Param("Effect mask (1, 2, 4)"), entry: Param("Spell", .dbc(.spell)), sourceId: nil,
                   targets: ["the potential target", "the caster"]),
        SourceType(id: 14, name: "Dialog text", summary: "Which text an NPC's dialog shows (the first one whose conditions are true)",
                   group: Param("Gossip menu"), entry: Param("Text ID (npc_text)"), sourceId: nil, targets: ["the player", "the NPC"]),
        SourceType(id: 15, name: "Dialog option", summary: "Whether a dialog option is shown",
                   group: Param("Gossip menu"), entry: Param("Option ID"), sourceId: nil, targets: ["the player", "the NPC"]),
        SourceType(id: 16, name: "Vehicle", summary: "Whether the player may ride a vehicle creature",
                   group: nil, entry: Param("Creature", .reference(.creature)), sourceId: nil, targets: ["the player", "the vehicle"]),
        SourceType(id: 17, name: "Spell cast", summary: "Whether a spell can be cast (errors are shown to the player)",
                   group: nil, entry: Param("Spell", .dbc(.spell)), sourceId: nil, targets: ["the caster", "the explicit target"]),
        SourceType(id: 18, name: "Spell click", summary: "Whether the player can click an NPC to cast its spell click spell",
                   group: Param("Creature", .reference(.creature)), entry: Param("Spell", .dbc(.spell)), sourceId: nil, targets: ["the clicking player", "the creature"]),
        SourceType(id: 19, name: "Quest available", summary: "Whether a quest is offered",
                   group: nil, entry: Param("Quest", .reference(.quest)), sourceId: nil, targets: ["the player"]),
        SourceType(id: 21, name: "Vehicle spell", summary: "Whether a vehicle's action bar spell is available",
                   group: Param("Creature", .reference(.creature)), entry: Param("Spell", .dbc(.spell)), sourceId: nil, targets: ["the player", "the vehicle"]),
        SourceType(id: 22, name: "SmartAI event", summary: "Whether a SmartAI event line runs",
                   group: Param("Event line (id + 1)"), entry: Param("Entry (negative = spawn GUID)"),
                   sourceId: Param("Script type", .enumeration(EnumDef([(0, "Creature"), (1, "Game object"), (2, "Area trigger"), (9, "Timed actionlist")]))),
                   targets: ["the invoker", "the object itself"]),
        SourceType(id: 23, name: "Vendor item", summary: "Whether a vendor shows an item",
                   group: Param("Vendor", .reference(.creature)), entry: Param("Item", .reference(.item)), sourceId: nil, targets: ["the player", "the vendor"]),
        SourceType(id: 24, name: "Spell proc", summary: "Whether an aura's proc triggers",
                   group: nil, entry: Param("Spell", .dbc(.spell)), sourceId: nil, targets: ["the actor", "the target"]),
        SourceType(id: 28, name: "Player loot", summary: "Loot of a killed player (battlegrounds)",
                   group: Param("Loot ID"), entry: Param("Item", .reference(.item)), sourceId: nil, targets: loot),
    ]

    static func source(_ id: Int64) -> SourceType? { sources.first { $0.id == id } }

    static let comparison = EnumDef([(0, "equal to"), (1, "higher than"), (2, "lower than"), (3, "at least"), (4, "at most")])
    static let questState = FlagDef([(1, "Not taken"), (2, "Complete"), (8, "In progress"), (32, "Failed"), (64, "Rewarded")])
    static let team = EnumDef([(469, "Alliance"), (67, "Horde")])
    static let gender = EnumDef([(0, "Male"), (1, "Female"), (2, "None")])
    static let typeMask = FlagDef([(0x8, "Unit"), (0x10, "Player"), (0x20, "Game object"), (0x80, "Corpse")])
    static let relation = EnumDef([(0, "Self"), (1, "In party"), (2, "In raid or party"), (3, "Owned by"), (4, "Passenger of"), (5, "Created by")])
    static let reactionMask = FlagDef([(1, "Hated"), (2, "Hostile"), (4, "Unfriendly"), (8, "Neutral"), (16, "Friendly"), (32, "Honored"), (64, "Revered"), (128, "Exalted")])
    static let objectType = EnumDef([(3, "Creature"), (4, "Player"), (5, "Game object"), (7, "Corpse")])

    private static let spell = FieldKind.dbc(.spell), quest = FieldKind.reference(.quest), item = FieldKind.reference(.item)

    static let types: [ConditionType] = [
        ConditionType(id: 1, name: "Has aura", sentence: "has the aura {1}", values: [Param("Spell", spell), Param("Effect index"), nil]),
        ConditionType(id: 2, name: "Has item", sentence: "carries {2}× {1}", values: [Param("Item", item), Param("Count"), Param("Also in bank", .bool)]),
        ConditionType(id: 3, name: "Has item equipped", sentence: "has {1} equipped", values: [Param("Item", item), nil, nil]),
        ConditionType(id: 4, name: "In zone", sentence: "is in the zone {1}", values: [Param("Zone", .dbc(.area)), nil, nil], category: "Place"),
        ConditionType(id: 5, name: "Reputation", sentence: "has reputation {2} with faction {1}", values: [Param("Faction (Faction.dbc)"), Param("Ranks", .flags(reactionMask)), nil]),
        ConditionType(id: 6, name: "Team", sentence: "is {1}", values: [Param("Team", .enumeration(team)), nil, nil]),
        ConditionType(id: 7, name: "Skill", sentence: "has skill {1} at {2} or more", values: [Param("Skill (SkillLine.dbc)"), Param("Minimum value"), nil]),
        ConditionType(id: 8, name: "Quest rewarded", sentence: "has turned in {1}", values: [Param("Quest", quest), nil, nil], category: "Quest"),
        ConditionType(id: 9, name: "Quest taken", sentence: "has {1} in the quest log", values: [Param("Quest", quest), nil, nil], category: "Quest"),
        ConditionType(id: 10, name: "Drunk", sentence: "is at least drunk state {1}", values: [Param("State (0 sober – 3 smashed)"), nil, nil]),
        ConditionType(id: 11, name: "World state", sentence: "world state {1} is {2}", values: [Param("World state"), Param("Value"), nil], category: "World"),
        ConditionType(id: 12, name: "Game event active", sentence: "game event {1} is running", values: [Param("Event (game_event)"), nil, nil], category: "World"),
        ConditionType(id: 13, name: "Instance data", sentence: "instance data {1} is {2}", values: [Param("Data index"), Param("Value"), Param("Type (0 data, 1 data64, 2 boss state)")], category: "World"),
        ConditionType(id: 14, name: "Quest never taken", sentence: "has never taken {1}", values: [Param("Quest", quest), nil, nil], category: "Quest"),
        ConditionType(id: 15, name: "Class", sentence: "is a {1}", values: [Param("Classes", .flags(GameEnums.classes)), nil, nil]),
        ConditionType(id: 16, name: "Race", sentence: "is a {1}", values: [Param("Races", .flags(GameEnums.races)), nil, nil]),
        ConditionType(id: 17, name: "Achievement", sentence: "has achievement {1}", values: [Param("Achievement"), nil, nil]),
        ConditionType(id: 18, name: "Title", sentence: "has title {1}", values: [Param("Title (CharTitles.dbc)"), nil, nil]),
        ConditionType(id: 19, name: "Spawn mask", sentence: "is in difficulty {1}", values: [Param("Spawn mask", .flags(GameEnums.spawnMask)), nil, nil], category: "Place"),
        ConditionType(id: 20, name: "Gender", sentence: "is {1}", values: [Param("Gender", .enumeration(gender)), nil, nil]),
        ConditionType(id: 21, name: "Unit state", sentence: "has unit state {1}", values: [Param("State"), nil, nil], category: "Unit"),
        ConditionType(id: 22, name: "On map", sentence: "is on map {1}", values: [Param("Map", .dbc(.map)), nil, nil], category: "Place"),
        ConditionType(id: 23, name: "In area", sentence: "is in the area {1}", values: [Param("Area", .dbc(.area)), nil, nil], category: "Place"),
        ConditionType(id: 24, name: "Creature type", sentence: "is a creature of type {1}", values: [Param("Type", .enumeration(GameEnums.creatureType)), nil, nil], category: "Unit"),
        ConditionType(id: 25, name: "Knows spell", sentence: "knows {1}", values: [Param("Spell", spell), nil, nil]),
        ConditionType(id: 26, name: "In phase", sentence: "is in phase mask {1}", values: [Param("Phase mask"), nil, nil], category: "Place"),
        ConditionType(id: 27, name: "Level", sentence: "is level {2} {1}", values: [Param("Level"), Param("Comparison", .enumeration(comparison)), nil], category: "Unit"),
        ConditionType(id: 28, name: "Quest complete", sentence: "has finished the objectives of {1}", values: [Param("Quest", quest), nil, nil], category: "Quest"),
        ConditionType(id: 29, name: "Near creature", sentence: "is within {2} yd of {1}", values: [Param("Creature", .reference(.creature)), Param("Distance"), Param("Dead ones too", .bool)], category: "Place"),
        ConditionType(id: 30, name: "Near game object", sentence: "is within {2} yd of {1}", values: [Param("Game object", .reference(.gameObject)), Param("Distance"), nil], category: "Place"),
        ConditionType(id: 31, name: "Is object", sentence: "is a {1} {2}", values: [Param("Type", .enumeration(objectType)), Param("Entry (0 = any)"), Param("GUID (0 = any)")], category: "Unit"),
        ConditionType(id: 32, name: "Object type", sentence: "is a {1}", values: [Param("Types", .flags(typeMask)), nil, nil], category: "Unit"),
        ConditionType(id: 33, name: "Relation to", sentence: "is {2} target {1}", values: [Param("Other target (0/1)"), Param("Relation", .enumeration(relation)), nil], category: "Unit"),
        ConditionType(id: 34, name: "Reaction to", sentence: "is {2} towards target {1}", values: [Param("Other target (0/1)"), Param("Reactions", .flags(reactionMask)), nil], category: "Unit"),
        ConditionType(id: 35, name: "Distance to", sentence: "is {3} {2} yd from target {1}", values: [Param("Other target (0/1)"), Param("Distance"), Param("Comparison", .enumeration(comparison))], category: "Unit"),
        ConditionType(id: 36, name: "Alive", sentence: "is alive", values: [nil, nil, nil], category: "Unit"),
        ConditionType(id: 37, name: "Health", sentence: "has {2} {1} health", values: [Param("Health"), Param("Comparison", .enumeration(comparison)), nil], category: "Unit"),
        ConditionType(id: 38, name: "Health %", sentence: "has {2} {1} % health", values: [Param("Percent"), Param("Comparison", .enumeration(comparison)), nil], category: "Unit"),
        ConditionType(id: 39, name: "Realm achievement", sentence: "realm first {1} is done", values: [Param("Achievement"), nil, nil], category: "World"),
        ConditionType(id: 40, name: "In water", sentence: "is in water", values: [nil, nil, nil], category: "Place"),
        ConditionType(id: 42, name: "Stand state", sentence: "has stand state {2}", values: [Param("0 exact / 1 any of type"), Param("State"), nil], category: "Unit"),
        ConditionType(id: 43, name: "Daily quest done", sentence: "has done the daily {1} today", values: [Param("Quest", quest), nil, nil], category: "Quest"),
        ConditionType(id: 44, name: "Charmed", sentence: "is charmed", values: [nil, nil, nil], category: "Unit"),
        ConditionType(id: 45, name: "Pet type", sentence: "has a pet of type {1}", values: [Param("Pet type mask"), nil, nil]),
        ConditionType(id: 46, name: "On taxi", sentence: "is on a flight path", values: [nil, nil, nil]),
        ConditionType(id: 47, name: "Quest state", sentence: "has {1} in state {2}", values: [Param("Quest", quest), Param("States", .flags(questState)), nil], category: "Quest"),
        ConditionType(id: 48, name: "Quest objective", sentence: "has {3} of objective {2} of {1}", values: [Param("Quest", quest), Param("Objective index (0–3)"), Param("Count")], category: "Quest"),
        ConditionType(id: 49, name: "Difficulty", sentence: "is in difficulty {1}", values: [Param("Difficulty (0 normal …)"), nil, nil], category: "Place"),
    ]

    static func type(_ id: Int64) -> ConditionType? { types.first { $0.id == id } }
}
