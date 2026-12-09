import SwiftUI

/// Fills a brand-new record; the record then opens in the editor for review (nothing is saved yet).
typealias WizardFill = @MainActor (RecordEditorModel) -> Void

/// Picks the wizard for a kind.
struct NewRecordWizard: View {
    let kind: EntityKind
    let create: (@escaping WizardFill) -> Void

    var body: some View {
        switch kind {
        case .creature: NPCWizard(create: create)
        case .item: ItemWizard(create: create)
        case .quest: QuestWizard(create: create)
        case .gameObject: EmptyView()
        }
    }
}

/// Shared wizard frame: title, form, Cancel / Create.
private struct WizardFrame<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let subtitle: String
    let icon: String
    let canCreate: Bool
    let create: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                IconTile(symbol: icon, color: .orange, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Wow.font(19)).foregroundStyle(Wow.gold)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(18)
            Divider()
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) { content() }
                    .padding(18)
            }
            Divider()
            HStack {
                Text("You can change everything in the editor afterwards — nothing is saved until you press Save.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { create(); dismiss() }
                    .buttonStyle(WowButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
            .padding(14)
        }
        .frame(width: 680, height: 620)
        .background(WowBackground())
    }
}

@MainActor private func label(_ t: String) -> some View {
    Text(t).foregroundStyle(Wow.muted).frame(minWidth: 120, alignment: .trailing).gridColumnAlignment(.trailing)
}

@MainActor private func set(_ m: RecordEditorModel, _ column: String, _ v: SQLValue) {
    if m.schema?.resolve(column) != nil { m.binding(column).wrappedValue = v }
}

// MARK: - NPC

private struct NPCWizard: View {
    let create: (@escaping WizardFill) -> Void

    enum Role: String, CaseIterable, Identifiable {
        case ambient = "Ambient (no role)", questGiver = "Quest Giver", vendor = "Vendor", repair = "Vendor + Repairs", trainer = "Trainer",
             innkeeper = "Innkeeper", banker = "Banker", flightMaster = "Flight Master", `guard` = "Guard",
             mob = "Hostile Mob", elite = "Elite Mob", rare = "Rare Elite", boss = "Boss"
        var id: String { rawValue }
        var npcflag: Int64 {
            switch self {
            case .questGiver: return 0x2
            case .vendor: return 0x80 | 0x1
            case .repair: return 0x80 | 0x1000 | 0x1
            case .trainer: return 0x10 | 0x1
            case .innkeeper: return 0x10000 | 0x1
            case .banker: return 0x20000 | 0x1
            case .flightMaster: return 0x2000 | 0x1
            default: return 0
            }
        }
        var rank: Int64 { switch self { case .elite: return 1; case .rare: return 2; case .boss: return 3; default: return 0 } }
        var hostile: Bool { [.mob, .elite, .rare, .boss].contains(self) }
    }
    static let factions: [(Int64, String)] = [(12, "Stormwind (Alliance)"), (29, "Orgrimmar (Horde)"), (35, "Friendly to everyone"),
                                              (7, "Neutral creature"), (14, "Hostile monster"), (16, "Hostile (aggressive)")]

    @State private var name = ""
    @State private var subname = ""
    @State private var role: Role = .ambient
    @State private var minLevel: Int64 = 10
    @State private var maxLevel: Int64 = 10
    @State private var faction: Int64 = 12
    @State private var display: SQLValue = .integer(0)

    var body: some View {
        WizardFrame(title: "New NPC", subtitle: "A creature with a role, level, faction and look", icon: "person.badge.plus",
                    canCreate: !name.trimmingCharacters(in: .whitespaces).isEmpty, create: make) {
            GridRow { label("Name"); TextField("e.g. Marla Thornbrook", text: $name).textFieldStyle(.roundedBorder) }
            GridRow { label("Title"); TextField("shown as <Title>, e.g. Blacksmith", text: $subname).textFieldStyle(.roundedBorder) }
            GridRow {
                label("Role")
                Picker("", selection: $role) { ForEach(Role.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().frame(width: 260).frame(maxWidth: .infinity, alignment: .leading)
            }
            GridRow {
                label("Level")
                HStack {
                    Stepper(value: $minLevel, in: 1...83) { Text("\(minLevel)").monospacedDigit().frame(width: 28) }
                    Text("to")
                    Stepper(value: $maxLevel, in: 1...83) { Text("\(maxLevel)").monospacedDigit().frame(width: 28) }
                }
                .onChange(of: minLevel) { if maxLevel < minLevel { maxLevel = minLevel } }
            }
            GridRow {
                label("Faction")
                Picker("", selection: $faction) { ForEach(Self.factions, id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden().frame(width: 260).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: role) { if role.hostile && faction != 14 && faction != 16 { faction = 14 } }
            GridRow { label("Look"); DisplayField(catalog: .creature, value: $display) }
        }
    }

    private func make() {
        let (name, subname, role, lo, hi, faction, display) = (name, subname, role, minLevel, maxLevel, faction, display.int ?? 0)
        create { m in
            set(m, "name", .text(name))
            set(m, "subname", .text(subname))
            set(m, "minlevel", .integer(lo)); set(m, "maxlevel", .integer(hi))
            set(m, "faction", .integer(faction))
            set(m, "npcflag", .integer(role.npcflag))
            set(m, "rank", .integer(role.rank))
            set(m, "type", .integer(7))   // humanoid
            if role == .`guard` { set(m, "flags_extra", .integer(0x8000)) }
            if role == .boss { set(m, "HealthModifier", .double(20)); set(m, "DamageModifier", .double(3)) }
            else if role == .rare || role == .elite { set(m, "HealthModifier", .double(3)); set(m, "DamageModifier", .double(1.5)) }
            if display > 0, let spec = m.def.related.first(where: { $0.id == "models" }) {
                m.addRelatedRow(spec, prefill: ["CreatureDisplayID": .integer(display), "DisplayScale": .double(1), "Probability": .double(1)])
            }
        }
    }
}

// MARK: - Item

private struct ItemWizard: View {
    let create: (@escaping WizardFill) -> Void

    struct Preset: Identifiable, Hashable {
        let id: String
        let cls: Int64, subclass: Int64, slot: Int64
        var speed: Double = 0          // weapons
        var sheath: Int64 = 0
        var material: Int64 = 1
        var stat: Int64 = 4            // main stat: 3 agility, 4 strength, 5 intellect
        var armorFactor: Double = 0    // armor
        var stack: Int64 = 1
    }
    static let weapons: [Preset] = [
        .init(id: "One-Hand Sword", cls: 2, subclass: 7, slot: 13, speed: 2.6, sheath: 3),
        .init(id: "Two-Hand Sword", cls: 2, subclass: 8, slot: 17, speed: 3.4, sheath: 1),
        .init(id: "One-Hand Axe", cls: 2, subclass: 0, slot: 13, speed: 2.6, sheath: 3),
        .init(id: "Two-Hand Axe", cls: 2, subclass: 1, slot: 17, speed: 3.4, sheath: 1),
        .init(id: "One-Hand Mace", cls: 2, subclass: 4, slot: 13, speed: 2.6, sheath: 3),
        .init(id: "Two-Hand Mace", cls: 2, subclass: 5, slot: 17, speed: 3.4, sheath: 1),
        .init(id: "Dagger", cls: 2, subclass: 15, slot: 13, speed: 1.8, sheath: 3, stat: 3),
        .init(id: "Staff", cls: 2, subclass: 10, slot: 17, speed: 3.0, sheath: 2, material: 2, stat: 5),
        .init(id: "Polearm", cls: 2, subclass: 6, slot: 17, speed: 3.4, sheath: 1),
        .init(id: "Bow", cls: 2, subclass: 2, slot: 15, speed: 2.8, material: 2, stat: 3),
        .init(id: "Wand", cls: 2, subclass: 19, slot: 26, speed: 1.6, material: 2, stat: 5),
        .init(id: "Shield", cls: 4, subclass: 6, slot: 14, sheath: 4, armorFactor: 6.5),
    ]
    static let materials: [(String, Int64, Int64, Double, Int64)] = [   // name, subclass, material, armor/ilvl, stat
        ("Cloth", 1, 7, 0.35, 5), ("Leather", 2, 8, 0.75, 3), ("Mail", 3, 5, 1.6, 3), ("Plate", 4, 6, 2.8, 4),
    ]
    static let slots: [(String, Int64, Double)] = [   // name, inventory type, size
        ("Chest", 5, 1.0), ("Legs", 7, 1.0), ("Head", 1, 0.85), ("Shoulders", 3, 0.75), ("Hands", 10, 0.65),
        ("Feet", 8, 0.7), ("Waist", 6, 0.55), ("Wrists", 9, 0.45), ("Back (cloak)", 16, 0.4),
    ]
    enum Category: String, CaseIterable, Identifiable {
        case weapon = "Weapon", armor = "Armor", ring = "Ring", neck = "Necklace", trinket = "Trinket",
             potion = "Potion / Food", quest = "Quest Item", junk = "Junk", bag = "Bag"
        var id: String { rawValue }
    }

    @State private var name = ""
    @State private var category: Category = .weapon
    @State private var weapon = "One-Hand Sword"
    @State private var material = "Leather"
    @State private var slot = "Chest"
    @State private var quality: Int64 = 2
    @State private var itemLevel: Int64 = 20
    @State private var display: SQLValue = .integer(0)

    var body: some View {
        WizardFrame(title: "New Item", subtitle: "Stats, armor, damage and prices are worked out from type, quality and item level",
                    icon: "shield.lefthalf.filled", canCreate: !name.trimmingCharacters(in: .whitespaces).isEmpty, create: make) {
            GridRow { label("Name"); TextField("e.g. Thornbrook Cleaver", text: $name).textFieldStyle(.roundedBorder) }
            GridRow {
                label("Type")
                Picker("", selection: $category) { ForEach(Category.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().frame(width: 220).frame(maxWidth: .infinity, alignment: .leading)
            }
            if category == .weapon {
                GridRow {
                    label("Weapon")
                    Picker("", selection: $weapon) { ForEach(Self.weapons) { Text($0.id).tag($0.id) } }.labelsHidden().frame(width: 220).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if category == .armor {
                GridRow {
                    label("Armor")
                    HStack {
                        Picker("", selection: $material) { ForEach(Self.materials, id: \.0) { Text($0.0).tag($0.0) } }.labelsHidden().frame(width: 120)
                        Picker("", selection: $slot) { ForEach(Self.slots, id: \.0) { Text($0.0).tag($0.0) } }.labelsHidden().frame(width: 150)
                    }
                }
            }
            GridRow {
                label("Quality")
                Picker("", selection: $quality) {
                    ForEach(GameEnums.itemQuality.options.prefix(6), id: \.0) { Text($0.1).foregroundStyle(Theme.tooltipQualityColor($0.0)).tag($0.0) }
                }
                .labelsHidden().frame(width: 220).frame(maxWidth: .infinity, alignment: .leading)
            }
            GridRow {
                label("Item Level")
                Stepper(value: $itemLevel, in: 1...300) { Text("\(itemLevel)  (required level \(requiredLevel))").monospacedDigit() }
            }
            GridRow { label("Look"); DisplayField(catalog: .item, value: $display) }
        }
    }

    private var requiredLevel: Int64 { [.junk, .quest, .potion, .bag].contains(category) ? 0 : max(1, min(80, itemLevel - 5)) }

    private func make() {
        let name = name, category = category, quality = quality, ilvl = itemLevel, req = requiredLevel, display = display.int ?? 0
        let w = Self.weapons.first { $0.id == weapon }!
        let mat = Self.materials.first { $0.0 == material }!
        let sl = Self.slots.first { $0.0 == slot }!
        create { m in
            let q = Double(quality), lvl = Double(ilvl)
            let qMult = [0.8, 1.0, 1.1, 1.2, 1.3, 1.45, 1.45][min(6, Int(quality))]
            set(m, "name", .text(name))
            set(m, "Quality", .integer(quality))
            set(m, "ItemLevel", .integer(ilvl))
            set(m, "RequiredLevel", .integer(req))
            if display > 0 { set(m, "displayid", .integer(display)) }
            set(m, "SellPrice", .integer(Int64(lvl * lvl * (q + 1) * 3)))
            set(m, "BuyPrice", .integer(Int64(lvl * lvl * (q + 1) * 12)))
            set(m, "bonding", .integer(quality >= 4 ? 1 : (quality >= 2 ? 2 : 0)))
            @MainActor func stats(_ budget: Double, main: Int64) {
                guard quality >= 2, budget >= 1 else { return }
                set(m, "StatsCount", .integer(2))
                set(m, "stat_type1", .integer(7)); set(m, "stat_value1", .integer(Int64((budget * 0.6).rounded())))      // stamina
                set(m, "stat_type2", .integer(main)); set(m, "stat_value2", .integer(Int64(max(1, budget * 0.4).rounded())))
            }
            let budget = lvl * (q - 1) * 0.22
            switch category {
            case .weapon:
                set(m, "class", .integer(w.cls)); set(m, "subclass", .integer(w.subclass)); set(m, "InventoryType", .integer(w.slot))
                set(m, "Material", .integer(w.material)); set(m, "sheath", .integer(w.sheath))
                if w.cls == 2 {
                    let twoHand = w.slot == 17
                    let dps = (lvl * 0.6 + 2) * qMult * (twoHand ? 1.3 : 1.0)
                    set(m, "delay", .integer(Int64(w.speed * 1000)))
                    set(m, "dmg_min1", .double((dps * w.speed * 0.75).rounded()))
                    set(m, "dmg_max1", .double((dps * w.speed * 1.25).rounded()))
                    set(m, "MaxDurability", .integer(twoHand ? 100 : 75))
                    stats(budget * (twoHand ? 1.4 : 1.0), main: w.stat)
                } else {   // shield
                    set(m, "armor", .integer(Int64(lvl * w.armorFactor * qMult)))
                    set(m, "block", .integer(Int64(lvl * 0.5)))
                    set(m, "MaxDurability", .integer(85))
                    stats(budget * 0.6, main: 7)
                }
            case .armor:
                let cloak = sl.1 == 16
                set(m, "class", .integer(4)); set(m, "subclass", .integer(cloak ? 1 : mat.1)); set(m, "InventoryType", .integer(sl.1))
                set(m, "Material", .integer(cloak ? 7 : mat.2))
                set(m, "armor", .integer(Int64(lvl * (cloak ? 0.3 : mat.3) * sl.2 * qMult + 2)))
                set(m, "MaxDurability", .integer(cloak ? 0 : Int64(100 * sl.2)))
                stats(budget * sl.2, main: cloak ? 3 : mat.4)
            case .ring, .neck, .trinket:
                set(m, "class", .integer(4)); set(m, "subclass", .integer(0))
                set(m, "InventoryType", .integer(category == .ring ? 11 : (category == .neck ? 2 : 12)))
                set(m, "Material", .integer(4))
                stats(budget * 0.55, main: 5)
            case .potion:
                set(m, "class", .integer(0)); set(m, "subclass", .integer(1)); set(m, "stackable", .integer(20)); set(m, "Material", .integer(3))
                set(m, "bonding", .integer(0))
            case .quest:
                set(m, "class", .integer(12)); set(m, "subclass", .integer(0)); set(m, "bonding", .integer(4))
                set(m, "stackable", .integer(20)); set(m, "SellPrice", .integer(0)); set(m, "BuyPrice", .integer(0))
            case .junk:
                set(m, "class", .integer(15)); set(m, "subclass", .integer(0)); set(m, "Quality", .integer(0)); set(m, "bonding", .integer(0))
                set(m, "stackable", .integer(20))
            case .bag:
                set(m, "class", .integer(1)); set(m, "subclass", .integer(0)); set(m, "InventoryType", .integer(18))
                set(m, "ContainerSlots", .integer(Int64(min(22, 6 + ilvl / 8 * 2))))
                set(m, "Material", .integer(7))
            }
        }
    }
}

// MARK: - Quest

private struct QuestWizard: View {
    let create: (@escaping WizardFill) -> Void

    enum Objective: String, CaseIterable, Identifiable {
        case kill = "Kill creatures", collect = "Collect items", deliver = "Talk to / deliver"
        var id: String { rawValue }
    }

    @State private var title = ""
    @State private var giver: SQLValue = .integer(0)
    @State private var ender: SQLValue = .integer(0)
    @State private var enderSame = true
    @State private var level: Int64 = 10
    @State private var objective: Objective = .kill
    @State private var target: SQLValue = .integer(0)
    @State private var targetItem: SQLValue = .integer(0)
    @State private var count: Int64 = 8
    @State private var story = ""
    @State private var summary = ""
    @State private var thanks = ""
    @State private var money: SQLValue = .integer(0)
    @State private var xpTier: Int64 = 5
    @State private var rewardItem: SQLValue = .integer(0)

    var body: some View {
        WizardFrame(title: "New Quest", subtitle: "Giver, objective, texts and rewards", icon: "exclamationmark.bubble.fill",
                    canCreate: !title.trimmingCharacters(in: .whitespaces).isEmpty, create: make) {
            GridRow { label("Title"); TextField("e.g. Wolves at the Door", text: $title).textFieldStyle(.roundedBorder) }
            GridRow { label("Quest Giver"); ReferenceField(kind: .creature, value: $giver) }
            GridRow {
                label("Turned In At")
                VStack(alignment: .leading) {
                    Toggle("Same NPC", isOn: $enderSame).toggleStyle(.checkbox)
                    if !enderSame { ReferenceField(kind: .creature, value: $ender) }
                }
            }
            GridRow {
                label("Level")
                Stepper(value: $level, in: 1...80) { Text("\(level)  (can be taken from level \(max(1, level - 4)))").monospacedDigit() }
            }
            GridRow {
                label("Objective")
                Picker("", selection: $objective) { ForEach(Objective.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if objective != .deliver {
                GridRow {
                    label(objective == .kill ? "Creature" : "Item")
                    HStack {
                        if objective == .kill { ReferenceField(kind: .creature, value: $target) } else { ReferenceField(kind: .item, value: $targetItem) }
                        Stepper(value: $count, in: 1...100) { Text("× \(count)").monospacedDigit() }.fixedSize()
                    }
                }
            }
            GridRow { label("Story"); TextEditor(text: $story).font(.body).frame(height: 70).scrollContentBackground(.hidden).background(Color.black.opacity(0.35)) }
            GridRow { label("Objective Text"); TextField("e.g. Kill 8 Prowlers and return to Marla.", text: $summary).textFieldStyle(.roundedBorder) }
            GridRow { label("On Completion"); TextField("What the NPC says when you return", text: $thanks).textFieldStyle(.roundedBorder) }
            GridRow { label("Money"); MoneyField(value: $money) }
            GridRow {
                label("Experience")
                Picker("", selection: $xpTier) { ForEach(0...8, id: \.self) { Text("Tier \($0)\($0 == 5 ? " (normal)" : "")").tag(Int64($0)) } }.labelsHidden().frame(width: 160).frame(maxWidth: .infinity, alignment: .leading)
            }
            GridRow { label("Reward Item"); ReferenceField(kind: .item, value: $rewardItem) }
        }
    }

    private func make() {
        let giverID = giver.int ?? 0
        let title = title, giver = giverID, ender = enderSame ? giverID : (ender.int ?? 0), level = level
        let objective = objective, target = target.int ?? 0, item = targetItem.int ?? 0, count = count
        let story = story, summary = summary, thanks = thanks, money = money, xp = xpTier, reward = rewardItem.int ?? 0
        create { m in
            set(m, "LogTitle", .text(title))
            set(m, "QuestLevel", .integer(level)); set(m, "MinLevel", .integer(max(1, level - 4)))
            set(m, "QuestDescription", .text(story))
            set(m, "LogDescription", .text(summary))
            set(m, "QuestCompletionLog", .text(ender > 0 ? "Return to the quest giver." : ""))
            set(m, "Flags", .integer(8))    // sharable
            set(m, "RewardMoney", money)
            set(m, "RewardXPDifficulty", .integer(xp))
            if reward > 0 { set(m, "RewardItem1", .integer(reward)); set(m, "RewardAmount1", .integer(1)) }
            switch objective {
            case .kill:
                if target > 0 { set(m, "RequiredNpcOrGo1", .integer(target)); set(m, "RequiredNpcOrGoCount1", .integer(count)) }
            case .collect:
                if item > 0 { set(m, "RequiredItemId1", .integer(item)); set(m, "RequiredItemCount1", .integer(count)) }
            case .deliver: break
            }
            if !thanks.isEmpty { m.extBinding("quest_offer_reward", "RewardText").wrappedValue = .text(thanks) }
            if let s = m.def.related.first(where: { $0.id == "cstarter" }), giver > 0 { m.addRelatedRow(s, prefill: ["id": .integer(giver)]) }
            if let s = m.def.related.first(where: { $0.id == "cender" }), ender > 0 { m.addRelatedRow(s, prefill: ["id": .integer(ender)]) }
        }
    }
}
