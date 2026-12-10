import Foundation

/// One event, action or target type of SmartAI.
struct SmartDef: Identifiable, Sendable {
    enum Category: String, Sendable { case event, action, target }
    let category: Category
    let id: Int64
    let constant: String
    let name: String
    let doc: String
    /// Parameter specs by index (0-based). nil entries are unused params.
    let params: [FieldSpec?]
    var group: String
    var deprecated: Bool { doc.lowercased().contains("don't use") || constant.hasPrefix("RESERVED") || doc.lowercased().contains("unused") }

    var fullConstant: String {
        switch category {
        case .event: return "SMART_EVENT_" + constant
        case .action: return "SMART_ACTION_" + constant
        case .target: return "SMART_TARGET_" + constant
        }
    }
}

enum SmartMeta {
    // MARK: Columns

    static func column(_ c: SmartDef.Category, _ i: Int) -> String {
        switch c {
        case .event: return "event_param\(i + 1)"
        case .action: return "action_param\(i + 1)"
        case .target: return "target_param\(i + 1)"
        }
    }
    static func paramCount(_ c: SmartDef.Category) -> Int { c == .target ? 4 : 6 }

    // MARK: Shared enums

    static let castFlags = FlagDef([
        (0x1, "Interrupt previous cast"), (0x2, "Triggered (no cost, instant)"), (0x20, "Only if aura not present"),
        (0x40, "Stop combat movement on cast"), (0x80, "Only if threat list > 1"), (0x100, "Only if target uses mana"),
        (0x200, "Combat move when not in LOS"), (0x400, "Main spell (sets chase range)"),
    ])
    static let summonType = EnumDef([
        (1, "Timed or dead despawn"), (2, "Timed or corpse despawn"), (3, "Timed despawn"),
        (4, "Timed despawn out of combat"), (5, "Corpse despawn"), (6, "Corpse timed despawn"),
        (7, "Dead despawn"), (8, "Manual despawn"),
    ])
    static let reactState = EnumDef([(0, "Passive"), (1, "Defensive"), (2, "Aggressive")])
    static let timerType = EnumDef([(0, "Out of combat"), (1, "In combat"), (2, "Always")])
    static let hostility = EnumDef([(0, "Hostile"), (1, "Not hostile"), (2, "Any")])
    static let aliveState = EnumDef([(0, "Alive or dead"), (1, "Alive"), (2, "Dead")])
    static let eventFlags = FlagDef([
        (0x1, "Not repeatable"), (0x2, "Normal / 10N only"), (0x4, "Heroic / 25N only"), (0x8, "10 Heroic only"),
        (0x10, "25 Heroic only"), (0x80, "Debug builds only"), (0x100, "Don't reset"), (0x200, "Even while charmed"),
    ])
    static let phaseMask = FlagDef((1...12).map { (UInt64(1) << UInt64($0 - 1), "Phase \($0)") })
    static let sourceType = EnumDef([(0, "Creature"), (1, "Game Object"), (2, "Area Trigger"), (3, "Event"), (4, "Gossip"),
                                     (5, "Quest"), (6, "Spell"), (7, "Transport"), (8, "Instance"), (9, "Timed Action List")])

    // MARK: Param helpers

    private static func p(_ label: String, _ kind: FieldKind = .integer, _ help: String? = nil) -> FieldSpec? {
        FieldSpec("", label, kind, help: help)
    }
    private static let ms = FieldKind.milliseconds
    private static let spell = FieldKind.dbc(.spell)
    private static let creature = FieldKind.reference(.creature)
    private static let gameObject = FieldKind.reference(.gameObject)
    private static let quest = FieldKind.reference(.quest)
    private static let item = FieldKind.reference(.item)
    private static let timer4: [FieldSpec?] = [p("Initial Min", ms), p("Initial Max", ms), p("Repeat Min", ms, "0 = do not repeat"), p("Repeat Max", ms)]
    private static let cooldown2: [FieldSpec?] = [p("Cooldown Min", ms), p("Cooldown Max", ms)]

    // MARK: Curated events

    private static let eventOverrides: [Int64: (String, String, [FieldSpec?])] = [
        0: ("In Combat (timer)", "Combat", timer4),
        1: ("Out of Combat (timer)", "Timers", timer4),
        2: ("Health Between %", "Combat", [p("Min HP %"), p("Max HP %"), p("Repeat Min", ms), p("Repeat Max", ms)]),
        3: ("Mana Between %", "Combat", [p("Min Mana %"), p("Max Mana %"), p("Repeat Min", ms), p("Repeat Max", ms)]),
        4: ("On Aggro", "Combat", []),
        5: ("On Killing a Unit", "Combat", cooldown2 + [p("Player Only", .bool), p("Only Creature", creature)]),
        6: ("On Death", "Combat", []),
        7: ("On Evade", "Combat", []),
        8: ("Hit by Spell", "Spells", [p("Spell", spell), p("School Mask"), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        9: ("Victim in Range", "Combat", [p("Min Distance"), p("Max Distance"), p("Repeat Min", ms), p("Repeat Max", ms)]),
        10: ("Unit in Line of Sight (OOC)", "Detection", [p("Hostility", .enumeration(hostility)), p("Max Range"), p("Cooldown Min", ms), p("Cooldown Max", ms), p("Player Only", .bool)]),
        11: ("On Respawn", "Lifecycle", [p("Type", .enumeration(EnumDef([(0, "Any"), (1, "In map"), (2, "In area")]))), p("Map", .dbc(.map)), p("Zone", .dbc(.area))]),
        12: ("Target Health Between %", "Combat", [p("Min HP %"), p("Max HP %"), p("Repeat Min", ms), p("Repeat Max", ms)]),
        13: ("Victim Is Casting", "Spells", [p("Repeat Min", ms), p("Repeat Max", ms), p("Only Spell", spell)]),
        14: ("Friendly Unit Low Health", "Combat", [p("HP Deficit"), p("Radius"), p("Repeat Min", ms), p("Repeat Max", ms)]),
        15: ("Friendly Unit Crowd-Controlled", "Combat", [p("Radius"), p("Repeat Min", ms), p("Repeat Max", ms)]),
        16: ("Friendly Missing Buff", "Spells", [p("Spell", spell), p("Radius"), p("Repeat Min", ms), p("Repeat Max", ms), p("Only in Combat", .bool)]),
        17: ("Summoned a Unit", "Summons", [p("Creature (0 = any)", creature), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        19: ("Player Accepted Quest", "Quests", [p("Quest (0 = any)", quest), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        20: ("Player Rewarded Quest", "Quests", [p("Quest (0 = any)", quest), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        21: ("Reached Home", "Lifecycle", []),
        22: ("Received Emote", "Interaction", [p("Emote ID"), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        23: ("Has Aura", "Spells", [p("Spell", spell), p("Stacks"), p("Repeat Min", ms), p("Repeat Max", ms)]),
        24: ("Target Has Aura", "Spells", [p("Spell", spell), p("Stacks"), p("Repeat Min", ms), p("Repeat Max", ms)]),
        25: ("On Reset", "Lifecycle", []),
        26: ("Unit in Line of Sight (IC)", "Detection", [p("Hostility", .enumeration(hostility)), p("Max Range"), p("Cooldown Min", ms), p("Cooldown Max", ms), p("Player Only", .bool)]),
        31: ("Spell Hit Target", "Spells", [p("Spell", spell), p("School Mask"), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        32: ("Damaged", "Combat", [p("Min Damage"), p("Max Damage"), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        34: ("Movement Finished", "Movement", [p("Movement Type"), p("Point ID"), p("Path ID")]),
        35: ("Summon Despawned", "Summons", [p("Creature", creature), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        36: ("Corpse Removed", "Lifecycle", []),
        37: ("AI Initialized", "Lifecycle", []),
        38: ("Data Set", "Scripting", [p("Field"), p("Value"), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        39: ("Escort Started", "Movement", [p("Point ID"), p("Path ID")]),
        40: ("Escort Waypoint Reached", "Movement", [p("Point ID (0 = any)"), p("Path ID (0 = any)")]),
        52: ("Text Finished", "Interaction", [p("Text Group"), p("Speaker (0 = any)", creature)]),
        53: ("Received Heal", "Combat", [p("Min Heal"), p("Max Heal"), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        54: ("Just Summoned", "Lifecycle", []),
        58: ("Escort Ended", "Movement", [p("Point ID"), p("Path ID")]),
        59: ("Timed Event Triggered", "Timers", [p("Timed Event ID")]),
        60: ("Always (timer)", "Timers", timer4),
        61: ("Linked (runs with the previous event)", "Scripting", []),
        62: ("Gossip Option Selected", "Interaction", [p("Menu ID"), p("Option ID")]),
        63: ("Just Created", "Lifecycle", []),
        64: ("Gossip Hello", "Interaction", [p("Filter", .enumeration(EnumDef([(0, "Always"), (1, "Gossip hello only"), (2, "Report use only")])))]),
        65: ("Follow Completed", "Movement", []),
        66: ("Event Phase Changed", "Scripting", [p("Phase Mask", .flags(phaseMask))]),
        68: ("Game Event Started", "World", [p("Game Event")]),
        69: ("Game Event Ended", "World", [p("Game Event")]),
        70: ("Object State Changed", "Objects", [p("State", .enumeration(GameEnums.gameObjectState))]),
        73: ("Spell Clicked", "Interaction", []),
        74: ("Friendly Health Below %", "Combat", [p("Initial Min", ms), p("Initial Max", ms), p("Repeat Min", ms), p("Repeat Max", ms), p("HP %"), p("Range")]),
        77: ("Counter Set", "Scripting", [p("Counter ID"), p("Value"), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        82: ("Summoned Unit Died", "Summons", [p("Creature (0 = any)", creature), p("Cooldown Min", ms), p("Cooldown Max", ms)]),
        101: ("Players Nearby", "Detection", [p("Min Players"), p("Radius"), p("First Check", ms), p("Repeat Min", ms), p("Repeat Max", ms)]),
        102: ("Few Players Nearby", "Detection", [p("Max Players"), p("Radius"), p("First Check", ms), p("Repeat Min", ms), p("Repeat Max", ms)]),
        108: ("Waypoint Reached", "Movement", [p("Point ID (0 = any)"), p("Path ID (0 = any)")]),
        109: ("Waypoint Path Ended", "Movement", [p("Point ID (0 = any)"), p("Path ID (0 = any)")]),
        110: ("In Melee Range", "Combat", [p("Initial Min", ms), p("Initial Max", ms), p("Repeat Min", ms), p("Repeat Max", ms), p("Distance"), p("Invert", .bool)]),
    ]

    // MARK: Curated actions

    private static let actionOverrides: [Int64: (String, String, [FieldSpec?])] = [
        0: ("Nothing", "General", []),
        1: ("Say Text (creature_text)", "Talk", [p("Text Group", .integer, "GroupID in creature_text — see the Texts tab"), p("Duration", ms, "Delay before the Text Finished event"), p("Use Invoker", .bool), p("Use Talk Target", .bool)]),
        2: ("Set Faction", "Unit", [p("Faction Template (0 = default)", .dbc(.factionTemplate))]),
        3: ("Morph", "Unit", [p("Into Creature", creature), p("Or Model ID")]),
        4: ("Play Sound", "Talk", [p("Sound", .sound), p("Only Self", .bool), p("Distance")]),
        5: ("Play Emote", "Talk", [p("Emote ID")]),
        6: ("Fail Quest", "Quests", [p("Quest", quest)]),
        7: ("Offer Quest", "Quests", [p("Quest", quest), p("Add Directly", .bool)]),
        8: ("Set React State", "Combat", [p("State", .enumeration(reactState))]),
        9: ("Activate Object", "Objects", []),
        10: ("Random Emote", "Talk", (0..<6).map { p("Emote \($0 + 1)") }),
        11: ("Cast Spell", "Spells", [p("Spell", spell), p("Cast Flags", .flags(castFlags)), p("Trigger Flags"), p("Targets Limit")]),
        12: ("Summon Creature", "Summons", [p("Creature", creature), p("Summon Type", .enumeration(summonType)), p("Duration", ms), p("Attack Invoker", .bool), p("Attack Script Owner", .bool), p("Flags")]),
        13: ("Modify Threat (single) %", "Combat", [p("Increase %"), p("Decrease %")]),
        14: ("Modify Threat (all) %", "Combat", [p("Increase %"), p("Decrease %")]),
        15: ("Quest Credit: Explored / Event", "Quests", [p("Quest", quest)]),
        17: ("Set Emote State", "Talk", [p("Emote ID")]),
        18: ("Add Unit Flags", "Unit", [p("Flags", .flags(GameEnums.unitFlags))]),
        19: ("Remove Unit Flags", "Unit", [p("Flags", .flags(GameEnums.unitFlags))]),
        20: ("Auto Attack", "Combat", [p("Allow", .bool)]),
        21: ("Combat Movement", "Combat", [p("Allow", .bool)]),
        22: ("Set Event Phase", "Scripting", [p("Phase (0–12)")]),
        23: ("Change Event Phase", "Scripting", [p("Increase By"), p("Decrease By")]),
        24: ("Evade", "Combat", []),
        25: ("Flee for Assistance", "Combat", [p("With Emote", .bool)]),
        26: ("Quest Credit: Group Event", "Quests", [p("Quest", quest)]),
        27: ("Stop Combat", "Combat", []),
        28: ("Remove Aura", "Spells", [p("Spell (0 = all)", spell), p("Charges")]),
        29: ("Follow Target", "Movement", [p("Distance"), p("Angle"), p("End Creature", creature), p("Credit"), p("Credit Type"), p("Alive State")]),
        30: ("Random Phase", "Scripting", (0..<6).map { p("Phase \($0 + 1)") }),
        31: ("Random Phase in Range", "Scripting", [p("Min Phase"), p("Max Phase")]),
        32: ("Reset Object", "Objects", []),
        33: ("Quest Credit: Kill Monster", "Quests", [p("Creature", creature)]),
        34: ("Set Instance Data", "Scripting", [p("Field"), p("Data")]),
        36: ("Update Template", "Unit", [p("Creature", creature), p("Update Level", .bool)]),
        37: ("Die", "Unit", [p("After", ms)]),
        38: ("Set in Combat with Zone", "Combat", [p("Range")]),
        39: ("Call for Help", "Combat", [p("Radius"), p("With Emote", .bool)]),
        40: ("Set Sheath", "Unit", [p("Sheath", .enumeration(EnumDef([(0, "Unarmed"), (1, "Melee"), (2, "Ranged")])))]),
        41: ("Despawn", "Lifecycle", [p("Delay", ms), p("Respawn After", .seconds)]),
        42: ("Set Invincibility HP", "Combat", [p("Min HP (+ = %, − = flat)")]),
        43: ("Mount", "Unit", [p("Creature", creature), p("Or Model ID")]),
        44: ("Set Phase Mask", "Unit", [p("Phase Mask")]),
        45: ("Set Data", "Scripting", [p("Field"), p("Data")]),
        46: ("Move Forward", "Movement", [p("Distance")]),
        47: ("Set Visibility", "Unit", [p("Visible", .bool)]),
        48: ("Set Active", "Unit", [p("Active", .bool)]),
        49: ("Attack Start", "Combat", []),
        50: ("Summon Game Object", "Summons", [p("Game Object", gameObject), p("Despawn Time", .seconds), p("Target Summon", .bool), p("Summon Type", .enumeration(EnumDef([(0, "Time or summoner dies"), (1, "Time only")])))]),
        51: ("Kill Unit", "Combat", []),
        52: ("Activate Flight Path", "Movement", [p("Taxi ID")]),
        53: ("Start Escort Path", "Movement", [p("Run", .bool), p("Path ID"), p("Repeat", .bool), p("Quest", quest), p("Despawn Time", ms), p("React State", .enumeration(reactState))]),
        54: ("Pause Waypoints", "Movement", [p("Duration", ms)]),
        55: ("Stop Waypoints", "Movement", [p("Despawn Time", ms), p("Quest", quest), p("Fail Quest", .bool)]),
        56: ("Give Item", "Items", [p("Item", item), p("Count")]),
        57: ("Remove Item", "Items", [p("Item", item), p("Count")]),
        59: ("Set Run", "Movement", [p("Run", .bool)]),
        60: ("Set Flying", "Movement", [p("Fly", .bool)]),
        61: ("Set Swimming", "Movement", [p("Swim", .bool)]),
        62: ("Teleport", "Movement", [p("Map", .dbc(.map))]),
        63: ("Set Counter", "Scripting", [p("Counter ID"), p("Value"), p("Reset", .bool)]),
        64: ("Store Target List", "Scripting", [p("Variable ID")]),
        66: ("Set Orientation", "Movement", [p("Quick Change", .bool), p("Random", .bool), p("Turn Angle")]),
        67: ("Create Timed Event", "Timers", [p("Event ID"), p("Initial Min", ms), p("Initial Max", ms), p("Repeat Min", ms), p("Repeat Max", ms), p("Chance %")]),
        68: ("Play Movie", "Talk", [p("Movie ID")]),
        69: ("Move to Position", "Movement", [p("Point ID"), p("Transport", .bool), p("Controlled", .bool), p("Contact Distance")]),
        70: ("Respawn Target", "Lifecycle", [p("Object Respawn Time", .seconds)]),
        71: ("Equip Items", "Unit", [p("Equipment Set"), p("Slot Mask"), p("Main Hand", item), p("Off Hand", item), p("Ranged", item)]),
        72: ("Close Gossip", "Interaction", []),
        73: ("Trigger Timed Event", "Timers", [p("Event ID")]),
        74: ("Remove Timed Event", "Timers", [p("Event ID")]),
        75: ("Add Aura", "Spells", [p("Spell", spell)]),
        78: ("Reset Script", "Scripting", []),
        79: ("Set Ranged Movement", "Combat", [p("Attack Distance"), p("Attack Angle")]),
        80: ("Run Timed Action List", "Scripting", [p("List ID", .integer, "entryorguid of the source_type 9 script — usually entry × 100 + n"), p("Stop After Combat", .bool), p("Timer Type", .enumeration(timerType))]),
        81: ("Set NPC Flags", "Unit", [p("Flags", .flags(GameEnums.npcFlags))]),
        82: ("Add NPC Flags", "Unit", [p("Flags", .flags(GameEnums.npcFlags))]),
        83: ("Remove NPC Flags", "Unit", [p("Flags", .flags(GameEnums.npcFlags))]),
        84: ("Simple Talk", "Talk", [p("Text Group")]),
        85: ("Self Cast", "Spells", [p("Spell", spell), p("Cast Flags", .flags(castFlags)), p("Trigger Flags"), p("Targets Limit")]),
        86: ("Cross Cast", "Spells", [p("Spell", spell), p("Cast Flags", .flags(castFlags)), p("Caster Target Type"), p("Caster Param 1"), p("Caster Param 2"), p("Caster Param 3")]),
        87: ("Run Random Timed Action List", "Scripting", (0..<6).map { p("List \($0 + 1)") }),
        88: ("Run Random Timed Action List (range)", "Scripting", [p("Min List ID"), p("Max List ID")]),
        89: ("Random Move", "Movement", [p("Radius")]),
        97: ("Jump to Position", "Movement", [p("Speed XY"), p("Speed Z")]),
        101: ("Set Home Position", "Movement", []),
        103: ("Set Root", "Movement", [p("Rooted", .bool)]),
        107: ("Summon Creature Group", "Summons", [p("Group ID"), p("Attack Invoker", .bool)]),
        116: ("Set Corpse Delay", "Lifecycle", [p("Delay", .seconds)]),
        117: ("Disable Evade", "Combat", [p("Disabled", .bool)]),
        134: ("Invoker Cast", "Spells", [p("Spell", spell), p("Cast Flags", .flags(castFlags))]),
        232: ("Start Waypoint Path", "Movement", [p("Path ID"), p("Repeat", .bool), p("Path Source", .enumeration(EnumDef([(0, "waypoint_data"), (1, "waypoints (SmartAI)")])))]),
        233: ("Random Waypoint Path", "Movement", [p("Path ID 1"), p("Path ID 2"), p("Repeat", .bool)]),
        234: ("Stop Movement", "Movement", []),
        235: ("Pause Movement", "Movement", [p("Duration", ms)]),
        236: ("Resume Movement", "Movement", [p("Timer Override", ms)]),
    ]

    // MARK: Curated targets

    private static let targetOverrides: [Int64: (String, [FieldSpec?])] = [
        0: ("None", []),
        1: ("Self", []),
        2: ("Current Victim", []),
        3: ("Second on Threat", [p("Max Distance"), p("Player Only", .bool)]),
        4: ("Last on Threat", [p("Max Distance"), p("Player Only", .bool)]),
        5: ("Random on Threat", [p("Max Distance"), p("Player Only", .bool)]),
        6: ("Random on Threat (not top)", [p("Max Distance"), p("Player Only", .bool)]),
        7: ("Action Invoker", []),
        8: ("Position (x, y, z)", []),
        9: ("Creatures in Range", [p("Creature (0 = any)", creature), p("Min Distance"), p("Max Distance"), p("Alive", .enumeration(aliveState))]),
        10: ("Creature by GUID", [p("Spawn GUID"), p("Entry", creature)]),
        11: ("Creatures within Distance", [p("Creature (0 = any)", creature), p("Max Distance"), p("Alive", .enumeration(aliveState))]),
        12: ("Stored Targets", [p("Variable ID")]),
        13: ("Objects in Range", [p("Object (0 = any)", gameObject), p("Min Distance"), p("Max Distance")]),
        14: ("Object by GUID", [p("Spawn GUID"), p("Entry", gameObject)]),
        15: ("Objects within Distance", [p("Object (0 = any)", gameObject), p("Max Distance")]),
        16: ("Invoker's Party", [p("Include Pets", .bool)]),
        17: ("Players in Range", [p("Min Distance"), p("Max Distance"), p("Max Count")]),
        18: ("Players within Distance", [p("Max Distance")]),
        19: ("Closest Creature", [p("Creature (0 = any)", creature), p("Max Distance"), p("Dead", .bool)]),
        20: ("Closest Object", [p("Object (0 = any)", gameObject), p("Max Distance")]),
        21: ("Closest Player", [p("Max Distance")]),
        22: ("Invoker's Vehicle", []),
        23: ("Owner or Summoner", [p("Use Charmer/Owner", .bool)]),
        24: ("Whole Threat List", [p("Max Distance"), p("Player Only", .bool)]),
        25: ("Closest Enemy", [p("Max Distance"), p("Player Only", .bool)]),
        26: ("Closest Friendly", [p("Max Distance"), p("Player Only", .bool)]),
        27: ("Loot Recipients", []),
        28: ("Farthest", [p("Max Distance"), p("Player Only", .bool), p("In LOS", .bool), p("Min Distance")]),
        29: ("Vehicle Passenger", [p("Seat")]),
        201: ("Players with Aura", [p("Spell", spell), p("Negate", .bool), p("Max Distance"), p("Min Distance")]),
        202: ("Random Point", [p("Range"), p("Amount"), p("Around Self", .bool)]),
        204: ("Summoned Creatures", [p("Creature", creature), p("Alive", .enumeration(aliveState))]),
    ]

    // MARK: Build

    static let events: [SmartDef] = build(.event, SmartGenerated.events)
    static let actions: [SmartDef] = build(.action, SmartGenerated.actions)
    static let targets: [SmartDef] = build(.target, SmartGenerated.targets)

    static func defs(_ c: SmartDef.Category) -> [SmartDef] {
        switch c { case .event: return events; case .action: return actions; case .target: return targets }
    }
    static func def(_ c: SmartDef.Category, _ id: Int64) -> SmartDef? { defs(c).first { $0.id == id } }

    private static func build(_ c: SmartDef.Category, _ raw: [(Int64, String, String)]) -> [SmartDef] {
        raw.map { id, const, doc in
            let count = paramCount(c)
            var name = pretty(const)
            var group = "Other"
            var params: [FieldSpec?]
            switch c {
            case .event:
                if let o = eventOverrides[id] { name = o.0; group = o.1; params = o.2 } else { params = guess(doc, count) }
            case .action:
                if let o = actionOverrides[id] { name = o.0; group = o.1; params = o.2 } else { params = guess(doc, count) }
            case .target:
                group = "Targets"
                if let o = targetOverrides[id] { name = o.0; params = o.1 } else { params = guess(doc, count) }
            }
            // Bind specs to concrete columns
            let bound: [FieldSpec?] = (0..<count).map { i in
                guard i < params.count, let s = params[i] else { return nil }
                return FieldSpec(column(c, i), s.label, s.kind, help: s.help)
            }
            return SmartDef(category: c, id: id, constant: const, name: name, doc: doc, params: bound, group: group)
        }
    }

    static func pretty(_ const: String) -> String {
        const.split(separator: "_").map { w in
            let s = w.lowercased()
            switch s {
            case "ic": return "IC"
            case "ooc": return "OOC"
            case "los": return "LOS"
            case "pct": return "%"
            case "go", "gobject": return "Object"
            case "npc": return "NPC"
            case "ai": return "AI"
            default: return s.prefix(1).uppercased() + s.dropFirst()
            }
        }.joined(separator: " ")
    }

    /// Infers parameter labels and kinds from the source comment.
    private static func guess(_ doc: String, _ count: Int) -> [FieldSpec?] {
        let lower = doc.lowercased()
        if ["", "none", "no params", "no action", "internal usage"].contains(where: { lower.hasPrefix($0) && lower.count < 20 }) || lower == "none" { return [] }
        if lower.contains("don't use") || lower.contains("placeholder") { return [] }
        var parts = doc.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count > count { parts = Array(parts.prefix(count)) }
        return parts.map { raw in
            var label = raw
            if label.count > 34 { label = String(label.prefix(32)) + "…" }
            let l = raw.lowercased()
            let kind: FieldKind
            if l.contains("spell") { kind = spell }
            else if l.contains("quest") { kind = quest }
            else if l.contains("item") && !l.contains("count") { kind = item }
            else if l.contains("cooldown") || l.contains("repeat") || l.hasPrefix("initial") || l.contains("timer") || l.contains("(ms)") || l.contains("milliseconds") { kind = ms }
            else if l.hasPrefix("creature") || l.contains("creatureid") || l.contains("creature entry") { kind = creature }
            else if l.contains("gameobject") || l == "goentry" { kind = gameObject }
            else if l.hasPrefix("bool") || l.contains("(0/1)") || l.contains("on/off") { kind = .bool }
            else { kind = .integer }
            return FieldSpec("", label, kind, help: raw)
        }
    }

    // MARK: Event templates (quick add)

    struct Template: Identifiable {
        let id: String
        let title: String
        let icon: String
        let values: [String: SQLValue]
    }

    static let templates: [Template] = [
        Template(id: "cast", title: "Cast a spell in combat every few seconds", icon: "wand.and.stars", values: [
            "event_type": .integer(0), "event_param1": .integer(2000), "event_param2": .integer(4000), "event_param3": .integer(10000), "event_param4": .integer(15000),
            "action_type": .integer(11), "target_type": .integer(2)]),
        Template(id: "aggro", title: "Say a line when entering combat", icon: "text.bubble", values: [
            "event_type": .integer(4), "action_type": .integer(1), "target_type": .integer(7)]),
        Template(id: "flee", title: "Flee for help at 15% health", icon: "figure.run", values: [
            "event_type": .integer(2), "event_param1": .integer(0), "event_param2": .integer(15), "event_flags": .integer(1),
            "action_type": .integer(25), "action_param1": .integer(1), "target_type": .integer(1)]),
        Template(id: "enrage", title: "Enrage at 30% health (cast on self, once)", icon: "flame", values: [
            "event_type": .integer(2), "event_param1": .integer(0), "event_param2": .integer(30), "event_flags": .integer(1),
            "action_type": .integer(11), "action_param1": .integer(8599), "target_type": .integer(1)]),
        Template(id: "death", title: "Say a line on death", icon: "heart.slash", values: [
            "event_type": .integer(6), "action_type": .integer(1), "target_type": .integer(7)]),
        Template(id: "summon", title: "Summon helpers on aggro", icon: "person.3", values: [
            "event_type": .integer(4), "action_type": .integer(12), "action_param2": .integer(4), "action_param3": .integer(60000), "action_param4": .integer(1),
            "target_type": .integer(1)]),
        Template(id: "ooc", title: "Buff self out of combat", icon: "sparkles", values: [
            "event_type": .integer(1), "event_param1": .integer(1000), "event_param2": .integer(1000), "event_param3": .integer(600000), "event_param4": .integer(600000),
            "action_type": .integer(11), "action_param2": .integer(32), "target_type": .integer(1)]),
        Template(id: "gossip", title: "Do something when a gossip option is chosen", icon: "bubble.left.and.text.bubble.right", values: [
            "event_type": .integer(62), "action_type": .integer(72), "target_type": .integer(7)]),
        Template(id: "quest", title: "React when a player accepts a quest", icon: "exclamationmark.bubble", values: [
            "event_type": .integer(19), "action_type": .integer(1), "target_type": .integer(7)]),
    ]
}
