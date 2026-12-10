import SwiftUI

/// Tooltip data for creatures, quests and game objects, loaded the first time one is hovered.
@MainActor
@Observable
final class EntityInfoCache {
    struct Creature {
        var name = "", subname = "", minLevel: Int64 = 0, maxLevel: Int64 = 0, rank: Int64 = 0, type: Int64 = 0
        var faction: Int64 = 0, npcFlags: Int64 = 0, display: Int64 = 0, spawns: Int64 = 0, quests: Int64 = 0, lootRows: Int64 = 0
    }
    struct Quest {
        var title = "", level: Int64 = 0, minLevel: Int64 = 0, objectives = "", money: Int64 = 0
        var npcs: [(id: Int64, count: Int64)] = []
        var items: [(id: Int64, count: Int64)] = []
        var rewards: [(id: Int64, count: Int64)] = []
        var choices: [(id: Int64, count: Int64)] = []
        var givers: [String] = []
    }
    struct GameObject { var name = "", type: Int64 = 0, display: Int64 = 0, spawns: Int64 = 0 }

    private(set) var creatures: [Int64: Creature] = [:]
    private(set) var quests: [Int64: Quest] = [:]
    private(set) var objects: [Int64: GameObject] = [:]
    @ObservationIgnored private var loading: Set<String> = []

    func clear() { creatures = [:]; quests = [:]; objects = [:] }

    func has(_ kind: EntityKind, _ id: Int64) -> Bool {
        switch kind {
        case .creature: return creatures[id] != nil
        case .quest: return quests[id] != nil
        case .gameObject: return objects[id] != nil
        case .item: return true
        }
    }

    func load(_ kind: EntityKind, _ id: Int64, db: WorldDatabase, spawnColumn: String) async {
        let key = "\(kind.rawValue)\(id)"
        guard id > 0, !has(kind, id), loading.insert(key).inserted else { return }
        defer { loading.remove(key) }
        func rows(_ sql: String) async -> [[SQLValue]] { (try? await db.query(sql).rows) ?? [] }
        switch kind {
        case .creature:
            guard let r = await rows("SELECT name, subname, minlevel, maxlevel, `rank`, type, faction, npcflag, lootid FROM creature_template WHERE entry = \(id)").first else { return }
            var c = Creature(name: r[0].string, subname: r[1].string, minLevel: r[2].int ?? 0, maxLevel: r[3].int ?? 0, rank: r[4].int ?? 0,
                             type: r[5].int ?? 0, faction: r[6].int ?? 0, npcFlags: r[7].int ?? 0)
            c.display = await rows("SELECT CreatureDisplayID FROM creature_template_model WHERE CreatureID = \(id) ORDER BY Idx LIMIT 1").first?[0].int ?? 0
            c.spawns = await rows("SELECT COUNT(*) FROM creature WHERE \(SQL.ident(spawnColumn)) = \(id)").first?[0].int ?? 0
            c.quests = await rows("SELECT COUNT(*) FROM creature_queststarter WHERE id = \(id)").first?[0].int ?? 0
            if let loot = r[8].int, loot > 0 { c.lootRows = await rows("SELECT COUNT(*) FROM creature_loot_template WHERE Entry = \(loot)").first?[0].int ?? 0 }
            creatures[id] = c
        case .quest:
            var cols: [String] = ["LogTitle", "QuestLevel", "MinLevel", "LogDescription", "RewardMoney"]
            for k in 1...4 { cols += ["RequiredNpcOrGo\(k)", "RequiredNpcOrGoCount\(k)"] }
            for k in 1...6 { cols += ["RequiredItemId\(k)", "RequiredItemCount\(k)"] }
            for k in 1...4 { cols += ["RewardItem\(k)", "RewardAmount\(k)"] }
            for k in 1...6 { cols += ["RewardChoiceItemID\(k)", "RewardChoiceItemQuantity\(k)"] }
            guard let r = await rows("SELECT \(cols.map(SQL.ident).joined(separator: ",")) FROM quest_template WHERE ID = \(id)").first else { return }
            func i(_ c: Int) -> Int64 { r[c].int ?? 0 }
            var q = Quest(title: r[0].string, level: i(1), minLevel: i(2), objectives: r[3].string, money: i(4))
            for k in 0..<4 where i(5 + k * 2) != 0 { q.npcs.append((i(5 + k * 2), i(6 + k * 2))) }
            for k in 0..<6 where i(13 + k * 2) > 0 { q.items.append((i(13 + k * 2), i(14 + k * 2))) }
            for k in 0..<4 where i(25 + k * 2) > 0 { q.rewards.append((i(25 + k * 2), i(26 + k * 2))) }
            for k in 0..<6 where i(33 + k * 2) > 0 { q.choices.append((i(33 + k * 2), i(34 + k * 2))) }
            q.givers = await rows("SELECT c.name FROM creature_queststarter s JOIN creature_template c ON c.entry = s.id WHERE s.quest = \(id) LIMIT 4").map { $0[0].string }
            quests[id] = q
        case .gameObject:
            guard let r = await rows("SELECT name, type, displayId FROM gameobject_template WHERE entry = \(id)").first else { return }
            var g = GameObject(name: r[0].string, type: r[1].int ?? 0, display: r[2].int ?? 0)
            g.spawns = await rows("SELECT COUNT(*) FROM gameobject WHERE id = \(id)").first?[0].int ?? 0
            objects[id] = g
        case .item:
            break
        }
    }
}

/// Small tooltip panel in the in-game style.
private struct TooltipFrame<C: View>: View {
    @ViewBuilder let content: () -> C
    var body: some View {
        VStack(alignment: .leading, spacing: 3, content: content)
            .font(.system(size: 12))
            .foregroundStyle(.white)
            .padding(10)
            .frame(width: 300, alignment: .leading)
            .background(Color(red: 0.04, green: 0.05, blue: 0.12).opacity(0.97))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(white: 0.75).opacity(0.6), lineWidth: 1.2))
    }
}

struct CreatureTooltip: View {
    @Environment(AppModel.self) private var app
    let id: Int64
    let c: EntityInfoCache.Creature

    var body: some View {
        TooltipFrame {
            HStack(alignment: .top, spacing: 8) {
                ModelThumbnail(kind: .creature, kindKey: "c", displayID: c.display, size: 44) {
                    IconTile(symbol: EntityKind.creature.icon, color: EntityKind.creature.tint, size: 44)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(red: 1, green: 0.82, blue: 0))
                    if !c.subname.isEmpty { Text("<\(c.subname)>").foregroundStyle(Color(white: 0.75)) }
                }
            }
            let lv = c.minLevel == c.maxLevel ? "Level \(c.minLevel)" : "Level \(c.minLevel)–\(c.maxLevel)"
            let rank = c.rank > 0 ? " \(GameEnums.creatureRank.name(for: c.rank) ?? "")" : ""
            Text("\(lv)\(rank) \(GameEnums.creatureType.name(for: c.type) ?? "")")
            if let f = app.dbcName(.factionTemplate, c.faction) { Text(f).foregroundStyle(Color(white: 0.75)) }
            let roles = roleNames
            if !roles.isEmpty { Text(roles.joined(separator: " · ")).foregroundStyle(Color(red: 0.12, green: 1, blue: 0.12)) }
            Text("\(c.spawns) spawn\(c.spawns == 1 ? "" : "s")" + (c.quests > 0 ? " · starts \(c.quests) quest\(c.quests == 1 ? "" : "s")" : "")
                 + (c.lootRows > 0 ? " · \(c.lootRows) loot rows" : ""))
                .foregroundStyle(Color(white: 0.75))
            Text("Creature \(String(id)) · click to open").font(.caption2).foregroundStyle(.tertiary).padding(.top, 3)
        }
    }

    private var roleNames: [String] {
        let f = c.npcFlags
        var out: [String] = []
        if f & 0x1 != 0 { out.append("Gossip") }
        if f & 0x2 != 0 { out.append("Quest Giver") }
        if f & 0x10 != 0 { out.append("Trainer") }
        if f & 0x80 != 0 { out.append("Vendor") }
        if f & 0x1000 != 0 { out.append("Repair") }
        if f & 0x2000 != 0 { out.append("Flight Master") }
        if f & 0x10000 != 0 { out.append("Innkeeper") }
        if f & 0x20000 != 0 { out.append("Banker") }
        if f & 0x200000 != 0 { out.append("Auctioneer") }
        return out
    }
}

struct QuestTooltip: View {
    @Environment(AppModel.self) private var app
    let id: Int64
    let q: EntityInfoCache.Quest

    var body: some View {
        TooltipFrame {
            Text(q.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(red: 1, green: 0.82, blue: 0))
            Text("Level \(q.level > 0 ? String(q.level) : "scales")" + (q.minLevel > 0 ? " · requires \(q.minLevel)" : "")).foregroundStyle(Color(white: 0.75))
            if !q.objectives.isEmpty {
                Text(q.objectives).lineLimit(4).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
            }
            ForEach(Array(q.npcs.enumerated()), id: \.offset) { _, n in
                let kind: EntityKind = n.id < 0 ? .gameObject : .creature
                Text("• \(app.names.name(kind, abs(n.id)) ?? "…") \(kind == .creature ? "slain" : "used"): \(n.count)").foregroundStyle(Color(white: 0.85))
            }
            ForEach(Array(q.items.enumerated()), id: \.offset) { _, it in
                Text("• \(app.names.name(.item, it.id) ?? "…"): \(it.count)").foregroundStyle(Color(white: 0.85))
            }
            if !q.rewards.isEmpty || !q.choices.isEmpty || q.money > 0 {
                Text("Rewards").foregroundStyle(Color(red: 1, green: 0.82, blue: 0)).padding(.top, 3)
                ForEach(Array(q.rewards.enumerated()), id: \.offset) { _, it in reward(it) }
                if !q.choices.isEmpty {
                    Text("Choose one:").foregroundStyle(Color(white: 0.75))
                    ForEach(Array(q.choices.enumerated()), id: \.offset) { _, it in reward(it) }
                }
                if q.money > 0 { SellPrice(copper: q.money, label: "Money:") }
            }
            if !q.givers.isEmpty { Text("From: " + q.givers.joined(separator: ", ")).foregroundStyle(Color(white: 0.75)).padding(.top, 2) }
            Text("Quest \(String(id)) · click to open").font(.caption2).foregroundStyle(.tertiary).padding(.top, 3)
        }
    }
}

extension QuestTooltip {
    fileprivate func reward(_ it: (id: Int64, count: Int64)) -> some View {
        let info = app.names.item(it.id)
        return Text("\(info?.name ?? "…")\(it.count > 1 ? " × \(it.count)" : "")").foregroundStyle(Theme.qualityColor(info?.quality ?? 1))
    }
}

struct GameObjectTooltip: View {
    let id: Int64
    let g: EntityInfoCache.GameObject
    var body: some View {
        TooltipFrame {
            HStack(alignment: .top, spacing: 8) {
                ModelThumbnail(kind: .gameObject, kindKey: "g", displayID: g.display, size: 44) {
                    GameObjectTypeIcon(type: g.type, size: 44)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.name).font(.system(size: 14, weight: .semibold))
                    Text(GameEnums.gameObjectType.name(for: g.type) ?? "Type \(g.type)").foregroundStyle(Color(white: 0.75))
                }
            }
            Text("\(g.spawns) spawn\(g.spawns == 1 ? "" : "s")").foregroundStyle(Color(white: 0.75))
            Text("Game object \(String(id)) · click to open").font(.caption2).foregroundStyle(.tertiary).padding(.top, 3)
        }
    }
}

/// Hover tooltip for any entity (items use their own item tooltip).
struct EntityHover: ViewModifier {
    @Environment(AppModel.self) private var app
    let kind: EntityKind
    let id: Int64
    @State private var show = false
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                task?.cancel()
                guard inside else { show = false; return }
                task = Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled, let db = app.db else { return }
                    let col = await db.spawnEntryColumn("creature")
                    await app.entityInfo.load(kind, id, db: db, spawnColumn: col)
                    if !Task.isCancelled && app.entityInfo.has(kind, id) { show = true }
                }
            }
            .popover(isPresented: $show, arrowEdge: .trailing) {
                switch kind {
                case .creature: if let c = app.entityInfo.creatures[id] { CreatureTooltip(id: id, c: c) }
                case .quest: if let q = app.entityInfo.quests[id] { QuestTooltip(id: id, q: q) }
                case .gameObject: if let g = app.entityInfo.objects[id] { GameObjectTooltip(id: id, g: g) }
                case .item: if let i = app.names.item(id) { ItemHoverTooltip(id: id, info: i) }
                }
            }
    }
}

extension View {
    func entityTooltip(_ kind: EntityKind, _ id: Int64) -> some View { modifier(EntityHover(kind: kind, id: id)) }
}

/// Name of a creature / quest / game object (or item): click opens it, hover shows its tooltip.
struct EntityLink: View {
    @Environment(AppModel.self) private var app
    let kind: EntityKind
    let id: Int64
    var name: String? = nil

    var body: some View {
        if kind == .item {
            ItemLink(id: id)
        } else {
            let n = name ?? app.names.name(kind, id)
            Button { app.open(kind, id: id) } label: {
                HStack(spacing: 3) {
                    Image(systemName: kind.icon).font(.caption2).foregroundStyle(kind.tint)
                    Text(n == nil ? "…" : (n!.isEmpty ? "Not found" : n!)).lineLimit(1)
                        .foregroundStyle(n == "" ? Color.red : (kind == .quest ? Color(red: 1, green: 0.82, blue: 0) : Color(red: 0.55, green: 0.75, blue: 1)))
                }
            }
            .buttonStyle(.plain)
            .entityTooltip(kind, id)
        }
    }
}
