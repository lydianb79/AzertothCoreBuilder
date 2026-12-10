import SwiftUI

/// The in-game item tooltip: name in quality colour, binding, slot and type, armor or damage, stats, effects,
/// requirements, flavour text and sell price.
struct ItemHoverTooltip: View {
    @Environment(AppModel.self) private var app
    let id: Int64
    let info: ItemInfo

    private static let green = Color(red: 0.12, green: 1, blue: 0.12)
    private static let flavor = Color(red: 1, green: 0.82, blue: 0)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 8) {
                ItemIconView(displayID: info.displayID, quality: info.quality, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.qualityColor(info.quality))
                        .fixedSize(horizontal: false, vertical: true)
                    if info.itemLevel > 0 && (info.itemClass == 2 || info.itemClass == 4) {
                        Text("Item Level \(info.itemLevel)").foregroundStyle(Self.flavor)
                    }
                }
            }
            .padding(.bottom, 2)
            if let b = bindText { line(b) }
            if info.startQuest > 0 { line("This Item Begins a Quest") }
            if slot != nil || type != nil { pair(slot ?? "", type ?? "") }
            if info.dmgMax > 0 {
                pair("\(Int(info.dmgMin)) - \(Int(info.dmgMax)) Damage", info.delay > 0 ? String(format: "Speed %.2f", Double(info.delay) / 1000) : "")
                if info.delay > 0 {
                    line(String(format: "(%.1f damage per second)", (info.dmgMin + info.dmgMax) / 2 / (Double(info.delay) / 1000)))
                }
            }
            if info.armor > 0 { line("\(info.armor) Armor") }
            ForEach(Array(info.stats.enumerated()), id: \.offset) { _, s in
                line("\(s.value > 0 ? "+" : "")\(s.value) \(statName(s.type))", color: s.type <= 7 ? .white : Self.green)
            }
            if info.durability > 0 { line("Durability \(info.durability) / \(info.durability)") }
            if info.requiredLevel > 1 { line("Requires Level \(info.requiredLevel)") }
            ForEach(Array(info.spells.enumerated()), id: \.offset) { _, sp in
                line("\(trigger(sp.trigger)): \(app.dbcName(.spell, sp.id) ?? "Spell \(sp.id)")", color: Self.green)
            }
            if !info.description.isEmpty { line("\"\(info.description)\"", color: Self.flavor) }
            if info.stackable > 1 { line("Stacks to \(info.stackable)", color: .secondary) }
            if info.sellPrice > 0 { SellPrice(copper: info.sellPrice).padding(.top, 2) }
            Text("Item \(String(id)) · click to open").font(.caption2).foregroundStyle(.tertiary).padding(.top, 4)
        }
        .font(.system(size: 12))
        .foregroundStyle(.white)
        .padding(10)
        .frame(width: 300, alignment: .leading)
        .background(Color(red: 0.04, green: 0.05, blue: 0.12).opacity(0.97))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(white: 0.75).opacity(0.6), lineWidth: 1.2))
    }

    private func line(_ t: String, color: Color = .white) -> some View {
        Text(t).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    private func pair(_ l: String, _ r: String) -> some View {
        HStack { Text(l); Spacer(); Text(r) }
    }

    private var bindText: String? {
        switch info.bonding {
        case 1: return "Binds when picked up"
        case 2: return "Binds when equipped"
        case 3: return "Binds when used"
        case 4, 5: return "Quest Item"
        default: return nil
        }
    }

    private var slot: String? {
        guard info.inventoryType > 0 else { return nil }
        let names: [Int64: String] = [1: "Head", 2: "Neck", 3: "Shoulder", 4: "Shirt", 5: "Chest", 6: "Waist", 7: "Legs", 8: "Feet",
                                      9: "Wrist", 10: "Hands", 11: "Finger", 12: "Trinket", 13: "One-Hand", 14: "Off Hand", 15: "Ranged",
                                      16: "Back", 17: "Two-Hand", 18: "Bag", 19: "Tabard", 20: "Chest", 21: "Main Hand", 22: "Off Hand",
                                      23: "Held In Off-hand", 24: "Projectile", 25: "Thrown", 26: "Ranged", 28: "Relic"]
        return names[info.inventoryType]
    }

    private var type: String? {
        guard info.itemClass == 2 || info.itemClass == 4 else { return nil }
        let sub = GameEnums.itemSubclasses[info.itemClass]?.first { $0.0 == info.subclass }?.1
        if info.itemClass == 4 && (info.subclass == 0 || info.inventoryType == 16) { return nil }   // misc / cloaks
        return sub
    }

    private func statName(_ t: Int64) -> String {
        let n: [Int64: String] = [0: "Mana", 1: "Health", 3: "Agility", 4: "Strength", 5: "Intellect", 6: "Spirit", 7: "Stamina",
                                  12: "Defense Rating", 13: "Dodge Rating", 14: "Parry Rating", 15: "Block Rating",
                                  16: "Melee Hit Rating", 17: "Ranged Hit Rating", 18: "Spell Hit Rating", 19: "Melee Crit Rating",
                                  20: "Ranged Crit Rating", 21: "Spell Crit Rating", 28: "Melee Haste Rating", 29: "Ranged Haste Rating",
                                  30: "Spell Haste Rating", 31: "Hit Rating", 32: "Critical Strike Rating", 35: "Resilience Rating",
                                  36: "Haste Rating", 37: "Expertise Rating", 38: "Attack Power", 39: "Ranged Attack Power",
                                  41: "Spell Healing", 42: "Spell Damage", 43: "Mana Regeneration", 44: "Armor Penetration Rating",
                                  45: "Spell Power", 46: "Health Regeneration", 47: "Spell Penetration", 48: "Block Value"]
        return n[t] ?? GameEnums.statType.name(for: t) ?? "Stat \(t)"
    }

    private func trigger(_ t: Int64) -> String {
        switch t {
        case 1: return "Equip"
        case 2: return "Chance on hit"
        case 6: return "Teaches"
        default: return "Use"
        }
    }
}

/// Gold / silver / copper.
struct SellPrice: View {
    let copper: Int64
    var label = "Sell Price:"
    var body: some View {
        HStack(spacing: 6) {
            Text(label)
            let g = copper / 10000, s = (copper / 100) % 100, c = copper % 100
            if g > 0 { coin(g, Color(red: 1, green: 0.84, blue: 0)) }
            if s > 0 { coin(s, Color(white: 0.8)) }
            if c > 0 || copper == 0 { coin(c, Color(red: 0.8, green: 0.5, blue: 0.25)) }
        }
    }
    private func coin(_ v: Int64, _ color: Color) -> some View {
        HStack(spacing: 2) { Text("\(v)"); Circle().fill(color).frame(width: 8, height: 8) }
    }
}

/// Item icon + name in quality colour; hovering shows the item tooltip, clicking opens the item.
struct ItemLink: View {
    @Environment(AppModel.self) private var app
    let id: Int64
    var iconSize: CGFloat = 20
    @State private var hovering = false
    @State private var showTip = false
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        let info = app.names.item(id)
        let name = info?.name ?? app.names.name(.item, id)
        Button { app.open(.item, id: id) } label: {
            HStack(spacing: 5) {
                if let info { ItemIconView(displayID: info.displayID, quality: info.quality, size: iconSize) }
                Text(name == nil ? "…" : (name!.isEmpty ? "Not found" : name!))
                    .lineLimit(1)
                    .foregroundStyle(name == "" ? Color.red : Theme.qualityColor(info?.quality ?? 1))
                    .underline(hovering, color: Theme.qualityColor(info?.quality ?? 1).opacity(0.6))
            }
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovering = inside
            hoverTask?.cancel()
            if inside {
                hoverTask = Task { try? await Task.sleep(for: .milliseconds(350)); if !Task.isCancelled && info != nil { showTip = true } }
            } else {
                showTip = false
            }
        }
        .popover(isPresented: $showTip, arrowEdge: .trailing) {
            if let info { ItemHoverTooltip(id: id, info: info) }
        }
    }
}
