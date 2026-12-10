import SwiftUI

/// Everywhere an item comes from: creature drops (also through shared loot tables), skinning and pickpocketing,
/// chests, containers, disenchanting / prospecting / milling, fishing, vendors, quests and recipes.
struct ItemSourcesView: View {
    @Environment(AppModel.self) private var app
    let itemID: Int64

    struct Line: Identifiable {
        let id = UUID()
        var kind: EntityKind?
        var entity: Int64 = 0
        var name = ""
        var detail = ""
        var spell: Int = 0
    }
    struct Group: Identifiable {
        let id = UUID()
        var title: String, icon: String, help: String
        var lines: [Line]
    }
    @State private var groups: [Group] = []
    @State private var loading = true
    @State private var expanded: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if loading {
                    ProgressView("Looking everywhere…").frame(maxWidth: .infinity).padding(40)
                } else if groups.isEmpty {
                    EmptyStateView(symbol: "questionmark.circle", title: "No sources",
                                   message: "Nothing drops, sells, rewards or creates this item. Players can only get it with a GM command.")
                } else {
                    ForEach(groups) { g in section(g) }
                }
            }
            .padding(18)
        }
        .task { await load() }
    }

    private func section(_ g: Group) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: g.icon).foregroundStyle(Wow.goldSoft)
                Text(g.title).font(Wow.font(15)).foregroundStyle(Wow.gold)
                Text("\(g.lines.count)").font(.caption).foregroundStyle(Wow.muted)
                Spacer()
            }
            if !g.help.isEmpty { Text(g.help).font(.caption).foregroundStyle(Wow.muted) }
            let all = expanded.contains(g.title) || g.lines.count <= 15
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(all ? g.lines : Array(g.lines.prefix(12))) { l in
                    HStack(spacing: 10) {
                        if l.spell > 0, let book = app.spellBook {
                            SpellLink(book: book, id: l.spell, iconSize: 18).frame(width: 280, alignment: .leading)
                        } else if let k = l.kind {
                            EntityLink(kind: k, id: l.entity, name: l.name.isEmpty ? nil : l.name).frame(width: 280, alignment: .leading)
                        } else {
                            Text(l.name).foregroundStyle(Wow.cream).frame(width: 280, alignment: .leading)
                        }
                        Text(l.detail).font(.callout).foregroundStyle(Wow.muted).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2).padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.2)))
                }
            }
            if !all {
                Button("Show all \(g.lines.count)") { expanded.insert(g.title) }
                    .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.25)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Wow.goldDark.opacity(0.6)))
    }

    static func chanceText(_ chance: Double, group: Int64, quest: Bool, min: Int64 = 1, max: Int64 = 1) -> String {
        var t = chance > 0 ? LootSimulation.pct(chance) : (group > 0 ? "equal share of group \(group)" : "never (0 %)")
        if chance > 0 && group > 0 { t += " in group \(group)" }
        if quest { t += " · quest only" }
        if max > 1 { t += " · \(min)–\(max)" }
        return t
    }

    private func load() async {
        guard let db = app.db else { return }
        await app.ensureSpellBook()
        let I = itemID
        func rows(_ sql: String) async -> [[SQLValue]] { (try? await db.query(sql).rows) ?? [] }
        func lootLines(_ sql: String, _ kind: EntityKind) async -> [Line] {
            await rows(sql).map { r in
                Line(kind: kind, entity: r[0].int ?? 0, name: r[1].string,
                     detail: Self.chanceText(r[2].double ?? 0, group: r[3].int ?? 0, quest: (r[4].int ?? 0) != 0, min: r[5].int ?? 1, max: r[6].int ?? 1))
            }
        }
        let lootCols = "l.Chance, l.GroupId, l.QuestRequired, l.MinCount, l.MaxCount"
        var out: [Group] = []

        let drops = await lootLines("SELECT c.entry, c.name, \(lootCols) FROM creature_loot_template l JOIN creature_template c ON c.lootid = l.Entry WHERE l.Item = \(I) AND l.Reference = 0 ORDER BY l.Chance DESC, c.name LIMIT 300", .creature)
        if !drops.isEmpty { out.append(Group(title: "Dropped by", icon: "pawprint.fill", help: "Chance per kill, from the creature's own loot table.", lines: drops)) }

        // Through shared loot tables
        var shared: [Line] = []
        for r in await rows("SELECT Entry, Chance, GroupId, QuestRequired FROM reference_loot_template WHERE Item = \(I) AND Reference = 0 LIMIT 25") {
            let ref = r[0].int ?? 0
            let inner = Self.chanceText(r[1].double ?? 0, group: r[2].int ?? 0, quest: (r[3].int ?? 0) != 0)
            let users = await rows("SELECT c.entry, c.name FROM creature_loot_template l JOIN creature_template c ON c.lootid = l.Entry WHERE l.Reference = \(ref) ORDER BY c.name LIMIT 40")
            let total = await rows("SELECT COUNT(*) FROM creature_loot_template WHERE Reference = \(ref)").first?[0].int ?? 0
            shared.append(Line(kind: nil, name: "Shared loot \(ref)", detail: "\(inner) of the shared table · used by \(total) creature loot table\(total == 1 ? "" : "s")"))
            for u in users { shared.append(Line(kind: .creature, entity: u[0].int ?? 0, name: u[1].string, detail: "   via shared loot \(ref)")) }
        }
        if !shared.isEmpty { out.append(Group(title: "Dropped through shared loot tables", icon: "square.stack.3d.down.right.fill", help: "World drops and boss tables reach many creatures through reference_loot_template. Use the loot simulator on a creature for the real rate.", lines: shared)) }

        let skin = await lootLines("SELECT c.entry, c.name, \(lootCols) FROM skinning_loot_template l JOIN creature_template c ON c.skinloot = l.Entry WHERE l.Item = \(I) LIMIT 100", .creature)
        if !skin.isEmpty { out.append(Group(title: "Skinned / gathered from", icon: "scissors", help: "", lines: skin)) }
        let pick = await lootLines("SELECT c.entry, c.name, \(lootCols) FROM pickpocketing_loot_template l JOIN creature_template c ON c.pickpocketloot = l.Entry WHERE l.Item = \(I) LIMIT 100", .creature)
        if !pick.isEmpty { out.append(Group(title: "Pickpocketed from", icon: "hand.raised.fill", help: "", lines: pick)) }
        let objects = await lootLines("SELECT g.entry, g.name, \(lootCols) FROM gameobject_loot_template l JOIN gameobject_template g ON g.Data1 = l.Entry AND g.type IN (3, 25) WHERE l.Item = \(I) LIMIT 100", .gameObject)
        if !objects.isEmpty { out.append(Group(title: "Found in objects", icon: "shippingbox.fill", help: "Chests, ore veins, herbs and fishing pools.", lines: objects)) }
        let boxes = await lootLines("SELECT i.entry, i.name, \(lootCols) FROM item_loot_template l JOIN item_template i ON i.entry = l.Entry WHERE l.Item = \(I) LIMIT 100", .item)
        if !boxes.isEmpty { out.append(Group(title: "Contained in", icon: "bag.fill", help: "Bags, boxes, clams and other items that can be opened.", lines: boxes)) }

        var processing: [Line] = []
        for r in await rows("SELECT i.entry, i.name, d.Chance FROM disenchant_loot_template d JOIN item_template i ON i.DisenchantID = d.Entry WHERE d.Item = \(I) LIMIT 30") {
            processing.append(Line(kind: .item, entity: r[0].int ?? 0, detail: "Disenchanting · \(LootSimulation.pct(r[2].double ?? 0))"))
        }
        for (table, verb) in [("prospecting_loot_template", "Prospecting"), ("milling_loot_template", "Milling")] {
            for r in await rows("SELECT Entry, Chance FROM \(table) WHERE Item = \(I) LIMIT 30") {
                processing.append(Line(kind: .item, entity: r[0].int ?? 0, detail: "\(verb) · \(LootSimulation.pct(r[1].double ?? 0))"))
            }
        }
        if !processing.isEmpty { out.append(Group(title: "Made by processing", icon: "sparkles", help: "", lines: processing)) }

        let fishing = await rows("SELECT Entry, Chance FROM fishing_loot_template WHERE Item = \(I) LIMIT 50").map { r in
            Line(kind: nil, name: app.dbcName(.area, r[0].int ?? 0) ?? "Area \(r[0].int ?? 0)", detail: "Fishing · \(LootSimulation.pct(r[1].double ?? 0))")
        }
        if !fishing.isEmpty { out.append(Group(title: "Fished in", icon: "fish.fill", help: "", lines: fishing)) }

        let price = await rows("SELECT BuyPrice FROM item_template WHERE entry = \(I)").first?[0].int ?? 0
        let vendors = await rows("SELECT c.entry, c.name, v.maxcount, v.ExtendedCost FROM npc_vendor v JOIN creature_template c ON c.entry = v.entry WHERE v.item = \(I) ORDER BY c.name LIMIT 100").map { r in
            var d = r[3].int.map { $0 > 0 ? "Extended cost \($0)" : "" } ?? ""
            if d.isEmpty { d = price > 0 ? "\(price / 10000)g \((price / 100) % 100)s \(price % 100)c" : "free" }
            if let m = r[2].int, m > 0 { d += " · limited stock (\(m))" }
            return Line(kind: .creature, entity: r[0].int ?? 0, name: r[1].string, detail: d)
        }
        if !vendors.isEmpty { out.append(Group(title: "Sold by", icon: "cart.fill", help: "", lines: vendors)) }

        let rewardWhere = ((1...4).map { "RewardItem\($0) = \(I)" } + (1...6).map { "RewardChoiceItemID\($0) = \(I)" }).joined(separator: " OR ")
        var quests = await rows("SELECT ID, LogTitle FROM quest_template WHERE \(rewardWhere) LIMIT 60").map { r in
            Line(kind: .quest, entity: r[0].int ?? 0, name: r[1].string, detail: "Reward")
        }
        quests += await rows("SELECT ID, LogTitle FROM quest_template WHERE StartItem = \(I) LIMIT 30").map { r in
            Line(kind: .quest, entity: r[0].int ?? 0, name: r[1].string, detail: "Given when the quest starts")
        }
        if !quests.isEmpty { out.append(Group(title: "Quests", icon: "exclamationmark.bubble.fill", help: "", lines: quests)) }

        if let book = app.spellBook {
            let makers = book.spells.values.filter { $0.createdItems.contains(Int(I)) }.sorted { $0.name < $1.name }.prefix(40)
            let lines = makers.map { s -> Line in
                let skill = (book.skillsBySpell[s.id] ?? []).compactMap { book.skills[$0]?.name }.first ?? ""
                let reagents = s.reagents.map { "\(app.names.item(Int64($0.item))?.name ?? "item \($0.item)") ×\($0.count)" }.joined(separator: ", ")
                return Line(kind: nil, detail: [skill, reagents].filter { !$0.isEmpty }.joined(separator: " · "), spell: s.id)
            }
            if !lines.isEmpty { out.append(Group(title: "Created by", icon: "hammer.circle.fill", help: "Recipes and spells that make this item.", lines: Array(lines))) }
        }
        groups = out
        loading = false
    }
}
