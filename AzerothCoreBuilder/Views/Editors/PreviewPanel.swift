import SwiftUI

struct PreviewPanel: View {
    @Environment(AppModel.self) private var app
    let model: RecordEditorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("PREVIEW").font(Wow.font(11)).tracking(1.5).foregroundStyle(Wow.goldDim)
                switch model.def.kind {
                case .item:
                    ItemTooltip(model: model)
                    let inv = model.value("InventoryType").int ?? 0
                    if [13, 14, 15, 17, 21, 22, 23, 25, 26].contains(inv) {
                        ModelPreviewCard(kind: .item(inventoryType: inv), displayIDs: [model.value("displayid").int ?? 0], height: 260)
                    } else if ModelLibrary.armorSlot(inv) != nil {
                        ArmorPreviewCard(inventoryType: inv, displayID: model.value("displayid").int ?? 0)
                    }
                case .creature:
                    ModelPreviewCard(kind: .creature, displayIDs: creatureDisplays, equipItemIDs: equipment)
                    CreatureCard(model: model)
                case .quest: QuestPreview(model: model)
                case .gameObject:
                    ModelPreviewCard(kind: .gameObject, displayIDs: [model.value("displayId").int ?? 0], height: 260)
                    GameObjectCard(model: model)
                }
                if model.isDirty {
                    changesSummary
                }
            }
            .padding(16)
        }
    }

    /// creature_template_model display IDs (falls back to legacy modelid1…4 columns on older schemas).
    private var creatureDisplays: [Int64] {
        if let rows = model.related["models"]?.rows, !rows.isEmpty {
            return rows.compactMap { $0.values["CreatureDisplayID"]?.int }.filter { $0 > 0 }
        }
        return (1...4).compactMap { model.value("modelid\($0)").int }.filter { $0 > 0 }
    }

    /// First equipment set (creature_equip_template) — what the NPC holds by default.
    private var equipment: [Int64] {
        guard let rows = model.related["equip"]?.rows, !rows.isEmpty else { return [] }
        let set = rows.min { ($0.values["ID"]?.int ?? 0) < ($1.values["ID"]?.int ?? 0) }!
        return (1...3).map { set.values["ItemID\($0)"]?.int ?? 0 }
    }

    private var changesSummary: some View {
        let changed = model.changedColumns.keys.sorted()
        return VStack(alignment: .leading, spacing: 6) {
            Text("Unsaved").font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            if model.isNew { Label("New record", systemImage: "sparkles").font(.callout) }
            ForEach(changed.prefix(12), id: \.self) { c in
                HStack(spacing: 4) {
                    Circle().fill(.orange).frame(width: 5, height: 5)
                    Text(c).font(.caption.monospaced())
                    Spacer()
                    Text(model.values[c]?.description ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if changed.count > 12 { Text("+ \(changed.count - 12) more").font(.caption).foregroundStyle(.secondary) }
            ForEach(model.def.related.filter { model.isRelatedDirty($0.id) }) { r in
                Label(r.title, systemImage: r.icon).font(.caption)
            }
        }
        .card(padding: 12)
    }
}

// MARK: - Item tooltip

struct ItemTooltip: View {
    @Environment(AppModel.self) private var app
    let model: RecordEditorModel

    private func i(_ c: String) -> Int64 { model.value(c).int ?? 0 }
    private func d(_ c: String) -> Double { model.value(c).double ?? 0 }
    private func s(_ c: String) -> String { model.value(c).string }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if app.icons.isAvailable {
                ItemIconView(displayID: i("displayid"), quality: i("Quality"), size: 40).padding(.bottom, 4)
            }
            Text(model.displayName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.tooltipQualityColor(i("Quality")))
            if i("Flags") & 0x8 != 0 { line("Heroic", Theme.tooltipGreen) }
            if let bind = bindText { line(bind) }
            if i("maxcount") == 1 { line("Unique") }
            if i("startquest") > 0 { line("This Item Begins a Quest") }
            slotLine
            if i("armor") > 0 { line("\(i("armor")) Armor") }
            if i("block") > 0 { line("\(i("block")) Block") }
            damageLines
            ForEach(primaryStats, id: \.self) { line($0) }
            ForEach(resistances, id: \.self) { line($0) }
            ForEach(sockets, id: \.self) { line($0, .gray) }
            if i("MaxDurability") > 0 { line("Durability \(i("MaxDurability")) / \(i("MaxDurability"))") }
            if let classes = classText { line(classes) }
            if i("RequiredLevel") > 1 { line("Requires Level \(i("RequiredLevel"))") }
            if i("ItemLevel") > 0 { line("Item Level \(i("ItemLevel"))", Theme.tooltipGold) }
            ForEach(secondaryStats, id: \.self) { line($0, Theme.tooltipGreen) }
            ForEach(spellLines, id: \.self) { line($0, Theme.tooltipGreen) }
            if !s("description").isEmpty {
                Text("\"\(s("description"))\"").foregroundStyle(Theme.tooltipGold).italic().font(.system(size: 12))
            }
            if i("SellPrice") > 0 {
                HStack(spacing: 4) {
                    Text("Sell Price:").foregroundStyle(.white)
                    MoneyText(copper: i("SellPrice")).foregroundStyle(.white)
                }.font(.system(size: 12)).padding(.top, 2)
            }
        }
        .font(.system(size: 12))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.tooltipBackground))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(LinearGradient(colors: [Color(white: 0.75), Color(white: 0.35)], startPoint: .top, endPoint: .bottom), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        .environment(\.colorScheme, .dark)
    }

    private func line(_ text: String, _ color: Color = .white) -> some View {
        Text(text).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    private var bindText: String? {
        if i("Flags") & 0x8000000 != 0 { return "Binds to account" }
        switch i("bonding") {
        case 1: return "Binds when picked up"
        case 2: return "Binds when equipped"
        case 3: return "Binds when used"
        case 4, 5: return "Quest Item"
        default: return nil
        }
    }

    @ViewBuilder private var slotLine: some View {
        let inv = i("InventoryType")
        if inv > 0 {
            let slot = GameEnums.inventoryType.name(for: inv) ?? ""
            let sub = GameEnums.itemSubclasses[i("class")]?.first { $0.0 == i("subclass") }?.1 ?? ""
            HStack {
                Text(slot.replacingOccurrences(of: " (Bow)", with: "").replacingOccurrences(of: " (Gun/Wand)", with: ""))
                Spacer()
                if [2, 4].contains(i("class")) && !(i("class") == 4 && i("subclass") == 0) {
                    Text(sub.replacingOccurrences(of: " (1H)", with: "").replacingOccurrences(of: " (2H)", with: ""))
                }
            }.foregroundStyle(.white)
        } else if i("class") == 1, i("ContainerSlots") > 0 {
            line("\(i("ContainerSlots")) Slot Bag")
        }
    }

    @ViewBuilder private var damageLines: some View {
        if d("dmg_max1") > 0 {
            let speed = Double(i("delay")) / 1000
            let school = i("dmg_type1") == 0 ? "" : " \(GameEnums.damageSchool.name(for: i("dmg_type1")) ?? "")"
            HStack {
                Text("\(Int(d("dmg_min1"))) - \(Int(d("dmg_max1")))\(school) Damage")
                Spacer()
                if speed > 0 { Text(String(format: "Speed %.2f", speed)) }
            }.foregroundStyle(.white)
            if d("dmg_max2") > 0 {
                line("+ \(Int(d("dmg_min2"))) - \(Int(d("dmg_max2"))) \(GameEnums.damageSchool.name(for: i("dmg_type2")) ?? "") Damage")
            }
            if speed > 0 {
                let dps = (d("dmg_min1") + d("dmg_max1") + d("dmg_min2") + d("dmg_max2")) / 2 / speed
                line(String(format: "(%.1f damage per second)", dps))
            }
        }
    }

    private var stats: [(Int64, Int64)] {
        (1...10).compactMap { n in
            let v = i("stat_value\(n)")
            return v == 0 ? nil : (i("stat_type\(n)"), v)
        }
    }

    private var primaryStats: [String] {
        stats.filter { [0, 1, 3, 4, 5, 6, 7].contains($0.0) }.map { t, v in
            "\(v > 0 ? "+" : "")\(v) \(GameEnums.statType.name(for: t) ?? "Stat \(t)")"
        }
    }

    private var secondaryStats: [String] {
        stats.filter { ![0, 1, 3, 4, 5, 6, 7].contains($0.0) }.map { t, v in
            let name = (GameEnums.statType.name(for: t) ?? "stat \(t)").lowercased()
            return "Equip: Increases \(name) by \(v)."
        }
    }

    private var resistances: [String] {
        [("holy_res", "Holy"), ("fire_res", "Fire"), ("nature_res", "Nature"), ("frost_res", "Frost"), ("shadow_res", "Shadow"), ("arcane_res", "Arcane")]
            .compactMap { c, n in i(c) > 0 ? "+\(i(c)) \(n) Resistance" : nil }
    }

    private var sockets: [String] {
        (1...3).compactMap { n in
            let c = i("socketColor_\(n)")
            return c == 0 ? nil : "\(GameEnums.socketColor.name(for: c) ?? "") Socket"
        }
    }

    private var classText: String? {
        let mask = i("AllowableClass")
        guard mask > 0, mask & 0x5FF != 0x5FF else { return nil }
        return "Classes: " + GameEnums.classes.summary(for: mask)
    }

    private var spellLines: [String] {
        (1...5).compactMap { n in
            let id = i("spellid_\(n)")
            guard id > 0 else { return nil }
            let trigger: String
            switch i("spelltrigger_\(n)") {
            case 0: trigger = "Use"
            case 1: trigger = "Equip"
            case 2: trigger = "Chance on hit"
            case 6: trigger = "Use: Teaches"
            default: trigger = "Use"
            }
            let name = app.dbc.spells[id] ?? "spell \(id)"
            return "\(trigger): \(name)"
        }
    }
}

// MARK: - Creature

struct CreatureCard: View {
    @Environment(AppModel.self) private var app
    let model: RecordEditorModel
    private func i(_ c: String) -> Int64 { model.value(c).int ?? 0 }

    var body: some View {
        VStack(spacing: 10) {
            // Nameplate
            VStack(spacing: 4) {
                Text(model.displayName)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(nameColor)
                    .shadow(color: .black, radius: 1)
                if let sub = model.subtitle {
                    Text("<\(sub)>").font(.system(size: 12, weight: .semibold)).foregroundStyle(nameColor).shadow(color: .black, radius: 1)
                }
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.6)).frame(height: 9)
                    RoundedRectangle(cornerRadius: 2).fill(nameColor.gradient).frame(height: 7).padding(1)
                }
                .frame(width: 150)
                .overlay(alignment: .leading) {
                    if i("rank") > 0 {
                        Image(systemName: i("rank") == 3 ? "crown.fill" : "star.fill")
                            .foregroundStyle(Theme.tooltipGold).font(.system(size: 11)).offset(x: -16)
                    }
                }
            }
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 10).fill(LinearGradient(colors: [Color(red: 0.2, green: 0.3, blue: 0.25), Color(red: 0.08, green: 0.12, blue: 0.1)], startPoint: .top, endPoint: .bottom)))

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                row("Level", i("minlevel") == i("maxlevel") ? "\(i("minlevel"))" : "\(i("minlevel"))–\(i("maxlevel"))")
                row("Type", GameEnums.creatureType.name(for: i("type")) ?? "—")
                row("Rank", GameEnums.creatureRank.name(for: i("rank")) ?? "—")
                row("Faction", app.dbcName(.factionTemplate, i("faction")).map { "\($0) (\(i("faction")))" } ?? "\(i("faction"))")
                if i("npcflag") != 0 { row("Offers", GameEnums.npcFlags.summary(for: i("npcflag"))) }
                if !model.value("AIName").string.isEmpty { row("AI", model.value("AIName").string) }
                if !model.value("ScriptName").string.isEmpty { row("Script", model.value("ScriptName").string) }
                if i("mingold") > 0 || i("maxgold") > 0 {
                    GridRow {
                        Text("Money").foregroundStyle(.secondary)
                        HStack(spacing: 4) { MoneyText(copper: i("mingold")); Text("–"); MoneyText(copper: i("maxgold")) }
                    }
                }
                if let models = model.related["models"]?.rows, !models.isEmpty {
                    row("Models", models.compactMap { $0.values["CreatureDisplayID"]?.string }.joined(separator: ", "))
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 12)
        }
    }

    private var nameColor: Color {
        let f = i("faction")
        if [14, 16, 7, 48, 22, 90, 91, 168].contains(f) { return Color(red: 1, green: 0.25, blue: 0.2) }
        if [35, 31, 188].contains(f) { return Color(red: 0.25, green: 1, blue: 0.3) }
        return Color(red: 1, green: 0.95, blue: 0.2)
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).lineLimit(3)
        }
    }
}

// MARK: - Quest

struct QuestPreview: View {
    @Environment(AppModel.self) private var app
    let model: RecordEditorModel
    private func i(_ c: String) -> Int64 { model.value(c).int ?? 0 }
    private func s(_ c: String) -> String { model.value(c).string }

    private static let parchment = Color(red: 0.96, green: 0.91, blue: 0.79)
    private static let ink = Color(red: 0.25, green: 0.15, blue: 0.05)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.displayName).font(.system(size: 16, weight: .bold, design: .serif))
            if !s("QuestDescription").isEmpty {
                Text(render(s("QuestDescription"))).font(.system(size: 12, design: .serif))
            }
            Text("Quest Objectives").font(.system(size: 13, weight: .bold, design: .serif)).padding(.top, 4)
            Text(render(s("LogDescription").isEmpty ? "—" : s("LogDescription"))).font(.system(size: 12, design: .serif))
            ForEach(objectives, id: \.self) { o in
                Text("• \(o)").font(.system(size: 12, design: .serif))
            }
            if hasRewards {
                Text("Rewards").font(.system(size: 13, weight: .bold, design: .serif)).padding(.top, 4)
                ForEach(rewardItems, id: \.self) { Text("• \($0)").font(.system(size: 12, design: .serif)) }
                if i("RewardMoney") > 0 {
                    HStack { Text("You will receive:").font(.system(size: 12, design: .serif)); MoneyText(copper: i("RewardMoney")).font(.system(size: 12)) }
                }
            }
            Divider().overlay(Self.ink.opacity(0.3))
            HStack {
                Text("Level \(i("QuestLevel") == -1 ? "scaling" : "\(i("QuestLevel"))")")
                Spacer()
                Text("Min \(i("MinLevel"))")
            }.font(.caption).opacity(0.7)
        }
        .foregroundStyle(Self.ink)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Self.parchment))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Self.ink.opacity(0.25)))
        .environment(\.colorScheme, .light)
    }

    private func render(_ t: String) -> String {
        t.replacingOccurrences(of: "$B", with: "\n").replacingOccurrences(of: "$b", with: "\n")
            .replacingOccurrences(of: "$N", with: "Adventurer").replacingOccurrences(of: "$n", with: "Adventurer")
            .replacingOccurrences(of: "$C", with: "Warrior").replacingOccurrences(of: "$c", with: "warrior")
            .replacingOccurrences(of: "$R", with: "Human").replacingOccurrences(of: "$r", with: "human")
    }

    private var objectives: [String] {
        var out: [String] = []
        for n in 1...4 {
            let id = i("RequiredNpcOrGo\(n)"), c = i("RequiredNpcOrGoCount\(n)")
            guard id != 0, c > 0 else { continue }
            let custom = s("ObjectiveText\(n)")
            let name = id > 0 ? app.names.name(.creature, id) : app.names.name(.gameObject, -id)
            out.append("\(custom.isEmpty ? (name ?? "#\(id)") + " slain" : custom): 0/\(c)")
        }
        for n in 1...6 {
            let id = i("RequiredItemId\(n)"), c = i("RequiredItemCount\(n)")
            guard id > 0, c > 0 else { continue }
            out.append("\(app.names.name(.item, id) ?? "#\(id)"): 0/\(c)")
        }
        return out
    }

    private var rewardItems: [String] {
        var out: [String] = []
        for n in 1...4 where i("RewardItem\(n)") > 0 {
            out.append("\(i("RewardAmount\(n)"))× \(app.names.name(.item, i("RewardItem\(n)")) ?? "#\(i("RewardItem\(n)"))")")
        }
        let choices = (1...6).filter { i("RewardChoiceItemID\($0)") > 0 }
        if !choices.isEmpty {
            out.append("Choose one of: " + choices.map { app.names.name(.item, i("RewardChoiceItemID\($0)")) ?? "#\(i("RewardChoiceItemID\($0)"))" }.joined(separator: ", "))
        }
        if i("RewardSpell") > 0 { out.append("Spell: \(app.dbc.spells[i("RewardSpell")] ?? "#\(i("RewardSpell"))")") }
        return out
    }

    private var hasRewards: Bool { !rewardItems.isEmpty || i("RewardMoney") > 0 }
}

// MARK: - Game object

struct GameObjectCard: View {
    let model: RecordEditorModel
    private func i(_ c: String) -> Int64 { model.value(c).int ?? 0 }

    var body: some View {
        let type = i("type")
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ModelThumbnail(kind: .gameObject, kindKey: "g", displayID: i("displayId"), size: 34) {
                    GameObjectTypeIcon(type: type, size: 34)
                }
                VStack(alignment: .leading) {
                    Text(model.displayName).wowHeadline()
                    Text(GameEnums.gameObjectType.name(for: type) ?? "Type \(type)").foregroundStyle(.secondary)
                }
            }
            if let labels = GameEnums.gameObjectDataLabels[type] {
                Text("Type data").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                    ForEach(labels.keys.sorted(), id: \.self) { k in
                        GridRow {
                            Text("Data\(k)").font(.caption.monospaced()).foregroundStyle(.tertiary)
                            Text(labels[k]!).font(.caption)
                            Text("\(i("Data\(k)"))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Text("No field guide for this type yet — see the AzerothCore wiki for gameobject_template.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .card(padding: 12)
    }
}


/// Icon for a game object type (chest, door, mailbox …) — real WoW icons when the client is set.
struct GameObjectTypeIcon: View {
    let type: Int64
    var size: CGFloat = 34
    static let icons: [Int64: String] = [
        0: "INV_Misc_Key_03", 1: "INV_Misc_Gear_08", 2: "INV_Misc_Note_01", 3: "INV_Box_02", 5: "INV_Misc_Gear_01",
        6: "Spell_Fire_FlameBolt", 7: "INV_Misc_Gear_01", 8: "INV_Misc_Rune_01", 9: "INV_Misc_Book_09", 10: "INV_Misc_Gear_08",
        11: "Ability_Mount_Gryphon_01", 15: "Ability_Mount_Gryphon_01", 18: "INV_Misc_Rune_01", 19: "INV_Letter_15",
        22: "INV_Misc_Rune_01", 25: "INV_Misc_Food_15", 33: "INV_Crate_04",
    ]
    var body: some View {
        let image = WowAssets.shared.icons?.icon(Self.icons[type] ?? "INV_Box_01")
        WowIconSlot(image: image, symbol: "cube.fill", tint: .teal, size: size)
    }
}
