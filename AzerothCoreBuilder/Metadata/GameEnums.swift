import Foundation

/// A list of named integer values (an enum column).
struct EnumDef: Sendable {
    let options: [(Int64, String)]
    init(_ options: [(Int64, String)]) { self.options = options }
    func name(for v: Int64) -> String? { options.first { $0.0 == v }?.1 }
}

/// A list of named bits (a bitmask column).
struct FlagDef: Sendable {
    let bits: [(UInt64, String)]
    init(_ bits: [(UInt64, String)]) { self.bits = bits }
    /// Convenience: names in bit order starting at 1<<0.
    init(sequential names: [String]) {
        bits = names.enumerated().compactMap { i, n in n.isEmpty ? nil : (UInt64(1) << UInt64(i), n) }
    }
    func summary(for v: Int64) -> String {
        let u = UInt64(bitPattern: v)
        if u == 0 { return "None" }
        let names = bits.filter { u & $0.0 != 0 }.map(\.1)
        let known = bits.reduce(UInt64(0)) { $0 | $1.0 }
        var s = names.joined(separator: ", ")
        if u & ~known != 0 { s += (s.isEmpty ? "" : ", ") + "0x" + String(u & ~known, radix: 16, uppercase: true) }
        return s
    }
}

enum GameEnums {
    // MARK: Shared

    static let classes = FlagDef([
        (1, "Warrior"), (2, "Paladin"), (4, "Hunter"), (8, "Rogue"), (16, "Priest"),
        (32, "Death Knight"), (64, "Shaman"), (128, "Mage"), (256, "Warlock"), (1024, "Druid"),
    ])
    static let races = FlagDef([
        (1, "Human"), (2, "Orc"), (4, "Dwarf"), (8, "Night Elf"), (16, "Undead"),
        (32, "Tauren"), (64, "Gnome"), (128, "Troll"), (512, "Blood Elf"), (1024, "Draenei"),
    ])
    static let unitClass = EnumDef([(1, "Warrior (health only)"), (2, "Paladin (health + mana)"), (4, "Rogue (more health)"), (8, "Mage (more mana)")])
    static let damageSchool = EnumDef([(0, "Physical"), (1, "Holy"), (2, "Fire"), (3, "Nature"), (4, "Frost"), (5, "Shadow"), (6, "Arcane")])
    static let expansion = EnumDef([(0, "Classic"), (1, "The Burning Crusade"), (2, "Wrath of the Lich King")])

    static let maps: [(Int64, String)] = [
        (0, "Eastern Kingdoms"), (1, "Kalimdor"), (530, "Outland"), (571, "Northrend"), (609, "Ebon Hold"),
        (13, "Testing"), (169, "Emerald Dream"), (369, "Deeprun Tram"), (451, "Development Land"),
        (30, "Alterac Valley"), (489, "Warsong Gulch"), (529, "Arathi Basin"), (566, "Eye of the Storm"),
        (607, "Strand of the Ancients"), (628, "Isle of Conquest"),
        (33, "Shadowfang Keep"), (34, "The Stockade"), (36, "Deadmines"), (43, "Wailing Caverns"),
        (47, "Razorfen Kraul"), (48, "Blackfathom Deeps"), (70, "Uldaman"), (90, "Gnomeregan"),
        (109, "Sunken Temple"), (129, "Razorfen Downs"), (189, "Scarlet Monastery"), (209, "Zul'Farrak"),
        (229, "Blackrock Spire"), (230, "Blackrock Depths"), (249, "Onyxia's Lair"), (289, "Scholomance"),
        (309, "Zul'Gurub"), (329, "Stratholme"), (349, "Maraudon"), (389, "Ragefire Chasm"),
        (409, "Molten Core"), (429, "Dire Maul"), (469, "Blackwing Lair"), (509, "Ruins of Ahn'Qiraj"),
        (531, "Temple of Ahn'Qiraj"), (532, "Karazhan"), (533, "Naxxramas"), (534, "Hyjal Summit"),
        (540, "Shattered Halls"), (542, "Blood Furnace"), (543, "Hellfire Ramparts"), (544, "Magtheridon's Lair"),
        (545, "The Steamvault"), (546, "The Underbog"), (547, "The Slave Pens"), (548, "Serpentshrine Cavern"),
        (550, "Tempest Keep"), (552, "The Arcatraz"), (553, "The Botanica"), (554, "The Mechanar"),
        (555, "Shadow Labyrinth"), (556, "Sethekk Halls"), (557, "Mana-Tombs"), (558, "Auchenai Crypts"),
        (560, "Old Hillsbrad Foothills"), (564, "Black Temple"), (565, "Gruul's Lair"), (568, "Zul'Aman"),
        (574, "Utgarde Keep"), (575, "Utgarde Pinnacle"), (576, "The Nexus"), (578, "The Oculus"),
        (580, "Sunwell Plateau"), (585, "Magisters' Terrace"), (595, "Culling of Stratholme"),
        (599, "Halls of Stone"), (600, "Drak'Tharon Keep"), (601, "Azjol-Nerub"), (602, "Halls of Lightning"),
        (603, "Ulduar"), (604, "Gundrak"), (608, "Violet Hold"), (615, "Obsidian Sanctum"),
        (616, "Eye of Eternity"), (619, "Ahn'kahet"), (624, "Vault of Archavon"), (631, "Icecrown Citadel"),
        (632, "Forge of Souls"), (649, "Trial of the Crusader"), (650, "Trial of the Champion"),
        (658, "Pit of Saron"), (668, "Halls of Reflection"), (724, "Ruby Sanctum"),
    ]
    static let mapEnum = EnumDef(maps)

    static let spawnMask = FlagDef([(1, "Normal / 10N"), (2, "Heroic / 25N"), (4, "10 Heroic"), (8, "25 Heroic")])

    // MARK: Creatures

    static let creatureRank = EnumDef([(0, "Normal"), (1, "Elite"), (2, "Rare Elite"), (3, "Boss"), (4, "Rare")])
    static let creatureType = EnumDef([
        (0, "None"), (1, "Beast"), (2, "Dragonkin"), (3, "Demon"), (4, "Elemental"), (5, "Giant"),
        (6, "Undead"), (7, "Humanoid"), (8, "Critter"), (9, "Mechanical"), (10, "Not specified"),
        (11, "Totem"), (12, "Non-combat Pet"), (13, "Gas Cloud"),
    ])
    static let creatureFamily = EnumDef([
        (0, "None"), (1, "Wolf"), (2, "Cat"), (3, "Spider"), (4, "Bear"), (5, "Boar"), (6, "Crocolisk"),
        (7, "Carrion Bird"), (8, "Crab"), (9, "Gorilla"), (11, "Raptor"), (12, "Tallstrider"),
        (15, "Felhunter"), (16, "Voidwalker"), (17, "Succubus"), (19, "Doomguard"), (20, "Scorpid"),
        (21, "Turtle"), (23, "Imp"), (24, "Bat"), (25, "Hyena"), (26, "Bird of Prey"), (27, "Wind Serpent"),
        (28, "Remote Control"), (29, "Felguard"), (30, "Dragonhawk"), (31, "Ravager"), (32, "Warp Stalker"),
        (33, "Sporebat"), (34, "Nether Ray"), (35, "Serpent"), (37, "Moth"), (38, "Chimaera"),
        (39, "Devilsaur"), (40, "Ghoul"), (41, "Silithid"), (42, "Worm"), (43, "Rhino"), (44, "Wasp"),
        (45, "Core Hound"), (46, "Spirit Beast"),
    ])
    static let movementType = EnumDef([(0, "Idle (stay in place)"), (1, "Random (wander)"), (2, "Waypoint path")])
    static let aiName = EnumDef([]) // free text, but suggestions:
    static let aiSuggestions = ["", "SmartAI", "NullCreatureAI", "AggressorAI", "ReactorAI", "PassiveAI", "CritterAI", "GuardAI", "PetAI", "TotemAI", "CombatAI", "ArcherAI", "TurretAI", "VehicleAI"]

    static let npcFlags = FlagDef([
        (0x1, "Gossip"), (0x2, "Quest Giver"), (0x10, "Trainer"), (0x20, "Class Trainer"),
        (0x40, "Profession Trainer"), (0x80, "Vendor"), (0x100, "Vendor: Ammo"), (0x200, "Vendor: Food"),
        (0x400, "Vendor: Poison"), (0x800, "Vendor: Reagent"), (0x1000, "Repairer"), (0x2000, "Flight Master"),
        (0x4000, "Spirit Healer"), (0x8000, "Spirit Guide"), (0x10000, "Innkeeper"), (0x20000, "Banker"),
        (0x40000, "Petitioner"), (0x80000, "Tabard Designer"), (0x100000, "Battlemaster"),
        (0x200000, "Auctioneer"), (0x400000, "Stable Master"), (0x800000, "Guild Banker"),
        (0x1000000, "Spellclick"), (0x4000000, "Mailbox"),
    ])
    static let unitFlags = FlagDef([
        (0x1, "Server Controlled"), (0x2, "Non Attackable"), (0x4, "Remove Client Control"),
        (0x8, "Player Controlled"), (0x10, "Rename"), (0x20, "Preparation"), (0x40, "Unk 6"),
        (0x80, "Not Attackable 1"), (0x100, "Immune to PC"), (0x200, "Immune to NPC"), (0x400, "Looting"),
        (0x800, "Pet in Combat"), (0x1000, "PvP"), (0x2000, "Silenced"), (0x4000, "Cannot Swim"),
        (0x8000, "Swimming"), (0x10000, "Non Attackable 2"), (0x20000, "Pacified"), (0x40000, "Stunned"),
        (0x80000, "In Combat"), (0x100000, "Taxi Flight"), (0x200000, "Disarmed"), (0x400000, "Confused"),
        (0x800000, "Fleeing"), (0x1000000, "Possessed"), (0x2000000, "Not Selectable"), (0x4000000, "Skinnable"),
        (0x8000000, "Mount"), (0x10000000, "Unk 28"), (0x20000000, "Prevent Emotes"), (0x40000000, "Sheathe"),
        (0x80000000, "Immune"),
    ])
    static let unitFlags2 = FlagDef([
        (0x1, "Feign Death"), (0x2, "Hide Body"), (0x4, "Ignore Reputation"), (0x8, "Comprehend Language"),
        (0x10, "Mirror Image"), (0x20, "Instantly Appear Model"), (0x40, "Force Movement"),
        (0x80, "Disarm Offhand"), (0x100, "Disable Pred Stats"), (0x400, "Disarm Ranged"),
        (0x800, "Regenerate Power"), (0x1000, "Restrict Party Interaction"), (0x2000, "Prevent Spell Click"),
        (0x4000, "Allow Enemy Interact"), (0x8000, "Disable Turn"), (0x10000, "Unk 16"),
        (0x20000, "Play Death Anim"), (0x40000, "Allow Cheat Spells"),
    ])
    static let dynamicFlags = FlagDef([
        (0x1, "Lootable"), (0x2, "Track Unit"), (0x4, "Tapped"), (0x8, "Tapped by Player"),
        (0x10, "Special Info"), (0x20, "Dead"), (0x40, "Refer-a-Friend"), (0x80, "Tapped by All Threat List"),
    ])
    static let typeFlags = FlagDef([
        (0x1, "Tameable"), (0x2, "Ghost Visible"), (0x4, "Boss Mob"), (0x8, "Do Not Play Wound Anim"),
        (0x10, "No Faction Tooltip"), (0x20, "More Audible"), (0x40, "Spell Attackable"),
        (0x80, "Dead Interact"), (0x100, "Herb Loot"), (0x200, "Mining Loot"), (0x400, "Don't Log Death"),
        (0x800, "Mounted Combat"), (0x1000, "Aid Players"), (0x2000, "Is Pet Bar Used"),
        (0x4000, "Mask UID"), (0x8000, "Engineer Loot"), (0x10000, "Exotic"), (0x20000, "Use Model Collision Size"),
        (0x40000, "Allow Interaction While in Combat"), (0x80000, "Collide With Missiles"),
        (0x100000, "No Name Plate"), (0x200000, "Do Not Play Mounted Animations"), (0x400000, "Link All"),
        (0x800000, "Interact Only With Creator"), (0x1000000, "Do Not Play Unit Event Sounds"),
        (0x2000000, "Has No Shadow Blob"), (0x4000000, "Treat as Raid Unit"), (0x8000000, "Force Gossip"),
        (0x10000000, "Do Not Sheathe"), (0x20000000, "Do Not Target on Interaction"),
        (0x40000000, "Do Not Render Object Name"), (0x80000000, "Quest Boss"),
    ])
    static let flagsExtra = FlagDef([
        (0x1, "Instance Bind"), (0x2, "Civilian"), (0x4, "No Parry"), (0x8, "No Parry Hasten"),
        (0x10, "No Block"), (0x20, "No Crushing Blows"), (0x40, "No XP"), (0x80, "Trigger"),
        (0x100, "No Taunt"), (0x200, "No Move Flags Update"), (0x400, "Ghost Visibility"),
        (0x800, "Use Offhand Attack"), (0x1000, "No Sell Vendor"), (0x2000, "Ignore Combat"),
        (0x4000, "World Event"), (0x8000, "Guard"), (0x10000, "Ignore Feign Death"),
        (0x20000, "No Crit"), (0x40000, "No Skill Gains"), (0x80000, "Obeys Taunt Diminishing Returns"),
        (0x100000, "All Diminish"), (0x200000, "No Player Damage Requirement"), (0x400000, "Avoid AOE"),
        (0x800000, "No Dodge"), (0x1000000, "Module"), (0x2000000, "Dont Call Assistance"),
        (0x4000000, "Ignore All Assistance Calls"), (0x8000000, "Dont Override Entry SAI"),
        (0x10000000, "Dungeon Boss"), (0x20000000, "Ignore Pathfinding"), (0x40000000, "Immunity Knockback"),
        (0x80000000, "Hard Reset"),
    ])
    static let commonFactions = EnumDef([
        (7, "Creature (neutral, hostile when attacked)"), (14, "Monster (hostile)"), (16, "Monster (hostile, alt)"),
        (35, "Friendly to all"), (31, "Prey (critter)"), (188, "Ambient / critter"),
        (11, "Stormwind (Alliance)"), (12, "Stormwind guards"), (84, "Alliance generic"), (1078, "Alliance (TBC)"),
        (29, "Orgrimmar (Horde)"), (85, "Orgrimmar guards"), (83, "Horde generic"), (1801, "Horde (WotLK)"),
        (120, "Booty Bay"), (121, "Gadgetzan"), (634, "Argent Dawn"), (1770, "Argent Crusade"),
        (474, "Gadgetzan (Steamwheedle)"), (1731, "Kirin Tor"),
    ])

    // MARK: Items

    static let itemQuality = EnumDef([(0, "Poor"), (1, "Common"), (2, "Uncommon"), (3, "Rare"), (4, "Epic"), (5, "Legendary"), (6, "Artifact"), (7, "Heirloom")])
    static let itemClass = EnumDef([
        (0, "Consumable"), (1, "Container"), (2, "Weapon"), (3, "Gem"), (4, "Armor"), (5, "Reagent"),
        (6, "Projectile"), (7, "Trade Goods"), (9, "Recipe"), (11, "Quiver"), (12, "Quest"), (13, "Key"),
        (15, "Miscellaneous"), (16, "Glyph"),
    ])
    static let itemSubclasses: [Int64: [(Int64, String)]] = [
        0: [(0, "Consumable"), (1, "Potion"), (2, "Elixir"), (3, "Flask"), (4, "Scroll"), (5, "Food & Drink"), (6, "Item Enhancement"), (7, "Bandage"), (8, "Other")],
        1: [(0, "Bag"), (1, "Soul Bag"), (2, "Herb Bag"), (3, "Enchanting Bag"), (4, "Engineering Bag"), (5, "Gem Bag"), (6, "Mining Bag"), (7, "Leatherworking Bag"), (8, "Inscription Bag")],
        2: [(0, "Axe (1H)"), (1, "Axe (2H)"), (2, "Bow"), (3, "Gun"), (4, "Mace (1H)"), (5, "Mace (2H)"), (6, "Polearm"), (7, "Sword (1H)"), (8, "Sword (2H)"), (10, "Staff"), (13, "Fist Weapon"), (14, "Miscellaneous"), (15, "Dagger"), (16, "Thrown"), (18, "Crossbow"), (19, "Wand"), (20, "Fishing Pole")],
        3: [(0, "Red"), (1, "Blue"), (2, "Yellow"), (3, "Purple"), (4, "Green"), (5, "Orange"), (6, "Meta"), (7, "Simple"), (8, "Prismatic")],
        4: [(0, "Miscellaneous"), (1, "Cloth"), (2, "Leather"), (3, "Mail"), (4, "Plate"), (6, "Shield"), (7, "Libram"), (8, "Idol"), (9, "Totem"), (10, "Sigil")],
        5: [(0, "Reagent")],
        6: [(2, "Arrow"), (3, "Bullet")],
        7: [(0, "Trade Goods"), (1, "Parts"), (2, "Explosives"), (3, "Devices"), (4, "Jewelcrafting"), (5, "Cloth"), (6, "Leather"), (7, "Metal & Stone"), (8, "Meat"), (9, "Herb"), (10, "Elemental"), (11, "Other"), (12, "Enchanting"), (13, "Materials"), (14, "Armor Enchantment"), (15, "Weapon Enchantment")],
        9: [(0, "Book"), (1, "Leatherworking"), (2, "Tailoring"), (3, "Engineering"), (4, "Blacksmithing"), (5, "Cooking"), (6, "Alchemy"), (7, "First Aid"), (8, "Enchanting"), (9, "Fishing"), (10, "Jewelcrafting")],
        11: [(2, "Quiver"), (3, "Ammo Pouch")],
        12: [(0, "Quest")],
        13: [(0, "Key"), (1, "Lockpick")],
        15: [(0, "Junk"), (1, "Reagent"), (2, "Pet"), (3, "Holiday"), (4, "Other"), (5, "Mount")],
        16: [(1, "Warrior"), (2, "Paladin"), (3, "Hunter"), (4, "Rogue"), (5, "Priest"), (6, "Death Knight"), (7, "Shaman"), (8, "Mage"), (9, "Warlock"), (11, "Druid")],
    ]
    static let inventoryType = EnumDef([
        (0, "Non-equippable"), (1, "Head"), (2, "Neck"), (3, "Shoulder"), (4, "Shirt"), (5, "Chest"),
        (6, "Waist"), (7, "Legs"), (8, "Feet"), (9, "Wrists"), (10, "Hands"), (11, "Finger"), (12, "Trinket"),
        (13, "One-Hand"), (14, "Shield"), (15, "Ranged (Bow)"), (16, "Back"), (17, "Two-Hand"), (18, "Bag"),
        (19, "Tabard"), (20, "Robe"), (21, "Main Hand"), (22, "Off Hand"), (23, "Held In Off-hand"),
        (24, "Ammo"), (25, "Thrown"), (26, "Ranged (Gun/Wand)"), (27, "Quiver"), (28, "Relic"),
    ])
    static let bonding = EnumDef([(0, "No bounds"), (1, "Binds when picked up"), (2, "Binds when equipped"), (3, "Binds when used"), (4, "Quest item"), (5, "Quest item (alt)")])
    static let statType = EnumDef([
        (0, "Mana"), (1, "Health"), (3, "Agility"), (4, "Strength"), (5, "Intellect"), (6, "Spirit"), (7, "Stamina"),
        (12, "Defense Rating"), (13, "Dodge Rating"), (14, "Parry Rating"), (15, "Block Rating"),
        (16, "Hit Melee Rating"), (17, "Hit Ranged Rating"), (18, "Hit Spell Rating"), (19, "Crit Melee Rating"),
        (20, "Crit Ranged Rating"), (21, "Crit Spell Rating"), (28, "Haste Melee Rating"), (29, "Haste Ranged Rating"),
        (30, "Haste Spell Rating"), (31, "Hit Rating"), (32, "Crit Rating"), (35, "Resilience Rating"),
        (36, "Haste Rating"), (37, "Expertise Rating"), (38, "Attack Power"), (39, "Ranged Attack Power"),
        (41, "Spell Healing Done"), (42, "Spell Damage Done"), (43, "Mana Regeneration"), (44, "Armor Penetration Rating"),
        (45, "Spell Power"), (46, "Health Regen"), (47, "Spell Penetration"), (48, "Block Value"),
    ])
    static let spellTrigger = EnumDef([(0, "On Use"), (1, "On Equip"), (2, "Chance on Hit"), (4, "Soulstone"), (5, "Use (no delay)"), (6, "Learn Spell")])
    static let sheath = EnumDef([(0, "None"), (1, "Two-hand (back, diagonal)"), (2, "Staff (back)"), (3, "One-hand (side)"), (4, "Shield (back)"), (5, "Enchanter's Rod"), (6, "Off-hand (side)")])
    static let material = EnumDef([(-1, "Consumable"), (0, "Not defined"), (1, "Metal"), (2, "Wood"), (3, "Liquid"), (4, "Jewelry"), (5, "Chain"), (6, "Plate"), (7, "Cloth"), (8, "Leather")])
    static let socketColor = EnumDef([(0, "None"), (1, "Meta"), (2, "Red"), (4, "Yellow"), (8, "Blue")])
    static let itemFlags = FlagDef([
        (0x1, "No Pickup"), (0x2, "Conjured"), (0x4, "Has Loot (openable)"), (0x8, "Heroic Tooltip"),
        (0x10, "Deprecated"), (0x20, "No User Destroy"), (0x40, "Playercast"), (0x80, "No Equip Cooldown"),
        (0x100, "Multi-loot Quest"), (0x200, "Is Wrapper"), (0x400, "Uses Resources"), (0x800, "Multi Drop"),
        (0x1000, "Item Purchase Record (refundable)"), (0x2000, "Petition"), (0x4000, "Has Text"),
        (0x8000, "No Disenchant"), (0x10000, "Real Duration"), (0x20000, "No Creator"), (0x40000, "Is Prospectable"),
        (0x80000, "Unique Equippable"), (0x100000, "Ignore for Auras"), (0x200000, "Ignore Default Arena Restrictions"),
        (0x400000, "No Durability Loss"), (0x800000, "Use When Shapeshifted"), (0x1000000, "Has Quest Glow"),
        (0x2000000, "Hide Unusable Recipe"), (0x4000000, "Not Useable in Arena"), (0x8000000, "Bind to Account"),
        (0x10000000, "No Reagent Cost"), (0x20000000, "Is Millable"), (0x40000000, "Report to Guild Chat"),
        (0x80000000, "No Progressive Loot"),
    ])
    static let itemFlagsExtra = FlagDef([(0x1, "Horde Only"), (0x2, "Alliance Only"), (0x4, "Extended Cost Ignores Gold"), (0x100, "Need Roll Disabled"), (0x200, "Caster Weapon")])
    static let itemFlagsCustom = FlagDef([(0x1, "Duration Real Time"), (0x2, "Ignore Quest Status"), (0x4, "Follow Loot Rules")])
    static let bagFamily = FlagDef([
        (0x1, "Arrows"), (0x2, "Bullets"), (0x4, "Soul Shards"), (0x8, "Leatherworking"), (0x10, "Inscription"),
        (0x20, "Herbs"), (0x40, "Enchanting"), (0x80, "Engineering"), (0x100, "Keys"), (0x200, "Gems"),
        (0x400, "Mining"), (0x800, "Soulbound Equipment"), (0x1000, "Vanity Pets"), (0x2000, "Currency"),
        (0x4000, "Quest Items"),
    ])
    static let foodType = EnumDef([(0, "None"), (1, "Meat"), (2, "Fish"), (3, "Cheese"), (4, "Bread"), (5, "Fungus"), (6, "Fruit"), (7, "Raw Meat"), (8, "Raw Fish")])
    static let reputationRank = EnumDef([(0, "Hated"), (1, "Hostile"), (2, "Unfriendly"), (3, "Neutral"), (4, "Friendly"), (5, "Honored"), (6, "Revered"), (7, "Exalted")])

    // MARK: Quests

    static let questFlags = FlagDef([
        (0x1, "Stay Alive"), (0x2, "Party Accept"), (0x4, "Exploration"), (0x8, "Sharable"),
        (0x10, "Has Condition"), (0x20, "Hide Reward POI"), (0x40, "Raid"), (0x80, "TBC"),
        (0x100, "No Money From XP"), (0x200, "Hidden Rewards"), (0x400, "Tracking"),
        (0x800, "Deprecate Reputation"), (0x1000, "Daily"), (0x2000, "Flags PvP"), (0x4000, "Unavailable"),
        (0x8000, "Weekly"), (0x10000, "Auto Complete"), (0x20000, "Display Item in Tracker"),
        (0x40000, "Objective Text"), (0x80000, "Auto Accept"),
    ])
    static let questSpecialFlags = FlagDef([(0x1, "Repeatable"), (0x2, "Explore / Event"), (0x4, "Auto Accept"), (0x8, "DF Quest"), (0x10, "Monthly"), (0x20, "Cast Spell"), (0x80, "No Loot Mode (raid loot)")])
    static let questType = EnumDef([(0, "Auto-complete"), (1, "Disabled"), (2, "Enabled (normal)")])
    static let questInfo = EnumDef([(0, "Normal"), (1, "Group"), (21, "Life"), (41, "PvP"), (62, "Raid"), (81, "Dungeon"), (82, "World Event"), (83, "Legendary"), (84, "Escort"), (85, "Heroic"), (88, "Raid (10)"), (89, "Raid (25)")])
    static let rewardXPDifficulty = EnumDef((0...8).map { (Int64($0), "Tier \($0)") })

    // MARK: Game Objects

    static let gameObjectType = EnumDef([
        (0, "Door"), (1, "Button"), (2, "Quest Giver"), (3, "Chest"), (4, "Binder"), (5, "Generic"),
        (6, "Trap"), (7, "Chair"), (8, "Spell Focus"), (9, "Text"), (10, "Goober"), (11, "Transport"),
        (12, "Area Damage"), (13, "Camera"), (14, "Map Object"), (15, "MO Transport"), (16, "Duel Arbiter"),
        (17, "Fishing Node"), (18, "Summoning Ritual"), (19, "Mailbox"), (20, "Auction House"),
        (21, "Guard Post"), (22, "Spell Caster"), (23, "Meeting Stone"), (24, "Flag Stand"), (25, "Fishing Hole"),
        (26, "Flag Drop"), (27, "Mini Game"), (28, "Lottery Kiosk"), (29, "Capture Point"), (30, "Aura Generator"),
        (31, "Dungeon Difficulty"), (32, "Barber Chair"), (33, "Destructible Building"), (34, "Guild Bank"),
        (35, "Trap Door"),
    ])
    static let gameObjectFlags = FlagDef([(0x1, "In Use"), (0x2, "Locked"), (0x4, "Interact Condition"), (0x8, "Transport"), (0x10, "Not Selectable"), (0x20, "No Despawn"), (0x40, "Triggered"), (0x200, "Damaged"), (0x400, "Destroyed")])
    static let gameObjectState = EnumDef([(0, "Active (open)"), (1, "Ready (closed)"), (2, "Alternative")])

    /// Human-readable meaning of the Data0…Data23 fields for the most common GO types.
    static let gameObjectDataLabels: [Int64: [Int: String]] = [
        0: [0: "Start Open", 1: "Lock ID", 2: "Auto-close Time (ms)", 3: "No Damage Immune", 4: "Open Text ID", 5: "Close Text ID"],
        1: [0: "Start Open", 1: "Lock ID", 2: "Auto-close Time", 3: "Linked Trap", 4: "No Damage Immune", 5: "Large", 6: "Open Text ID", 7: "Close Text ID", 8: "LOS OK"],
        2: [0: "Lock ID", 1: "Quest List", 2: "Page Material", 3: "Gossip ID", 4: "Custom Anim", 5: "No Damage Immune", 6: "Open Text ID", 7: "LOS OK", 8: "Allow Mounted", 9: "Large"],
        3: [0: "Lock ID", 1: "Loot ID (gameobject_loot_template)", 2: "Restock Time (s)", 3: "Consumable", 4: "Min Restock", 5: "Max Restock", 6: "Looted Event", 7: "Linked Trap", 8: "Quest ID", 9: "Min Level", 10: "LOS OK", 11: "Leave Loot", 12: "Not in Combat", 13: "Log Loot", 14: "Open Text ID", 15: "Group Loot Rules", 16: "Floating Tooltip"],
        5: [0: "Floating Tooltip", 1: "Highlight", 2: "Server Only", 3: "Large", 4: "Float on Water", 5: "Quest ID"],
        6: [0: "Lock ID", 1: "Level", 2: "Diameter", 3: "Spell ID", 4: "Type (0 trap, 1 activate, 2 spawn)", 5: "Cooldown (s)", 6: "Auto Close", 7: "Start Delay", 8: "Server Only", 9: "Stealthed", 10: "Large", 11: "Invisible", 12: "Open Text ID", 13: "Close Text ID", 14: "Ignore Totems"],
        7: [0: "Slots", 1: "Height", 2: "Only Creator Use", 3: "Trigger Event"],
        8: [0: "Spell Focus Type", 1: "Diameter", 2: "Linked Trap", 3: "Server Only", 4: "Quest ID", 5: "Large", 6: "Floating Tooltip"],
        9: [0: "Page ID", 1: "Language", 2: "Page Material", 3: "Allow Mounted"],
        10: [0: "Lock ID", 1: "Quest ID", 2: "Event ID", 3: "Auto-close Time", 4: "Custom Anim", 5: "Consumable", 6: "Cooldown", 7: "Page ID", 8: "Language", 9: "Page Material", 10: "Spell ID", 11: "No Damage Immune", 12: "Linked Trap", 13: "Large", 14: "Open Text ID", 15: "Close Text ID", 16: "LOS OK", 17: "Allow Mounted", 18: "Floating Tooltip", 19: "Gossip ID", 20: "World State Sets State"],
        13: [0: "Lock ID", 1: "Cinematic ID", 2: "Event ID", 3: "Open Text ID"],
        18: [0: "Casters", 1: "Spell", 2: "Anim Spell", 3: "Ritual Persistent", 4: "Caster Target Spell", 5: "Caster Target Spell Targets", 6: "Casters Grouped", 7: "Ritual No Target Check"],
        22: [0: "Spell", 1: "Charges", 2: "Party Only", 3: "Allow Mounted", 4: "Large"],
        23: [0: "Min Level", 1: "Max Level", 2: "Area ID"],
        25: [0: "Radius", 1: "Loot ID", 2: "Min Restock", 3: "Max Restock", 4: "Lock ID"],
    ]

    // MARK: Loot

    static let lootMode = FlagDef([(1, "Default"), (2, "Hard Mode 1"), (4, "Hard Mode 2"), (8, "Hard Mode 3"), (16, "Hard Mode 4")])
}
