import SwiftUI

/// Dungeons, raids and battlegrounds: type and size, bosses, heroic versions, entrances and entry requirements.
struct InstancesView: View {
    @Environment(AppModel.self) private var app
    struct Instance: Identifiable { let id: Int64; var name: String; var type: Int; var difficulties: [(players: Int, reset: Int)] }
    @State private var list: [Instance] = []
    @State private var selected: Int64?
    @State private var query = ""
    var initial: Int64? = nil
    static let typeNames = [1: "Dungeons", 2: "Raids", 3: "Battlegrounds", 4: "Arenas"]

    var body: some View {
        SplitPane(.leading, key: "instances.list", defaultWidth: 300, minWidth: 240, maxWidth: 440) {
            if let id = selected, let i = list.first(where: { $0.id == id }) { InstanceDetail(instance: i).id(id) }
            else { ContentUnavailableView("Choose an instance", systemImage: "building.columns", description: Text("Everything about a dungeon or raid on one page.")) }
        } side: {
            VStack(spacing: 8) {
                Text("Dungeons & Raids").font(Wow.font(18)).foregroundStyle(Wow.gold).frame(maxWidth: .infinity, alignment: .leading)
                TextField("Search", text: $query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
                        ForEach([1, 2, 3, 4], id: \.self) { t in
                            let items = list.filter { $0.type == t && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
                            if !items.isEmpty {
                                Section {
                                    ForEach(items) { i in
                                        Button { selected = i.id } label: {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(i.name).foregroundStyle(selected == i.id ? Wow.gold : Wow.cream).lineLimit(1)
                                                Text("Map \(i.id) · \(i.difficulties.map { "\($0.players)" }.joined(separator: "/")) players").font(.caption).foregroundStyle(Wow.muted)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.vertical, 3).padding(.horizontal, 6)
                                            .background(RoundedRectangle(cornerRadius: 4).fill(selected == i.id ? Wow.red.opacity(0.35) : .clear))
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                } header: {
                                    Text((Self.typeNames[t] ?? "").uppercased()).font(Wow.font(10.5)).tracking(1.2).foregroundStyle(Wow.goldDim)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5).background(Color.black.opacity(0.85))
                                }
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
        .task { await load(); if selected == nil { selected = initial } }
    }

    private func load() async {
        guard let db = app.db else { return }
        let ids = ((try? await db.query("SELECT `map` FROM `instance_template`"))?.rows ?? []).compactMap { $0[0].int }
        var types: [Int64: Int] = [:], diffs: [Int64: [(Int, Int)]] = [:]
        if let chain = app.client {
            if let d = chain.read("DBFilesClient\\Map.dbc"), let f = try? DBCFile(data: d) {
                for r in 0..<f.recordCount { types[Int64(f.uint(r, 0))] = Int(f.uint(r, 2)) }
            }
            if let d = chain.read("DBFilesClient\\MapDifficulty.dbc"), let f = try? DBCFile(data: d) {
                for r in 0..<f.recordCount { diffs[Int64(f.uint(r, 1)), default: []].append((Int(f.uint(r, 21)), Int(f.uint(r, 20)))) }
            }
        }
        list = ids.map { Instance(id: $0, name: app.dbcName(.map, $0) ?? "Map \($0)", type: types[$0] ?? 1, difficulties: diffs[$0] ?? []) }
            .sorted { $0.name < $1.name }
    }
}

private struct InstanceDetail: View {
    @Environment(AppModel.self) private var app
    let instance: InstancesView.Instance
    @State private var bosses: [(order: Int, name: String, difficulty: Int, credit: Int64, creditType: Int64)] = []
    @State private var elites: [(entry: Int64, name: String, rank: Int64, heroic: [Int64], spawns: Int64)] = []
    @State private var entrances: [(id: Int64, name: String, map: Int64, x: Double, y: Double, z: Double)] = []
    @State private var tables: KeyedTablesModel?
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(instance.name).font(Wow.font(24)).foregroundStyle(Wow.gold)
                    Text(instance.difficulties.map { d in "\(d.players) players" + (d.reset > 0 ? " · resets every \(d.reset / 86400) day\(d.reset / 86400 == 1 ? "" : "s")" : "") }.joined(separator: "   |   "))
                        .foregroundStyle(Wow.muted)
                }
                section("ENTRANCES") {
                    if entrances.isEmpty { Text("No teleport leads here (entered another way, or a battleground).").foregroundStyle(Wow.muted) }
                    ForEach(entrances, id: \.id) { e in
                        HStack {
                            Text(e.name.isEmpty ? "Area trigger \(e.id)" : e.name).foregroundStyle(Wow.cream)
                            Spacer()
                            TeleportButton(map: e.map, x: e.x, y: e.y, z: e.z)
                        }
                    }
                }
                section("BOSSES") {
                    if bosses.isEmpty { Text("No boss encounters in the client data.").foregroundStyle(Wow.muted) }
                    ForEach(Array(bosses.enumerated()), id: \.offset) { i, b in
                        HStack {
                            Text("\(i + 1).").foregroundStyle(Wow.muted).frame(width: 24, alignment: .trailing)
                            Text(b.name).foregroundStyle(Wow.cream)
                            if b.difficulty > 0 { Badge(text: b.difficulty == 1 ? "HEROIC / 25" : "DIFFICULTY \(b.difficulty)", color: .purple) }
                            Spacer()
                            if b.credit > 0 && b.creditType == 0 { EntityLink(kind: .creature, id: b.credit) }
                        }
                    }
                }
                section("ELITES & HEROIC VERSIONS") {
                    Text("Creatures here use their heroic version (difficulty entry 1) in heroic / 25-player mode.").font(.caption).foregroundStyle(Wow.muted)
                    ForEach(elites, id: \.entry) { e in
                        HStack(spacing: 10) {
                            EntityLink(kind: .creature, id: e.entry, name: e.name)
                            Text(GameEnums.creatureRank.name(for: e.rank) ?? "").font(.caption).foregroundStyle(Wow.muted)
                            Text("× \(e.spawns)").font(.caption).foregroundStyle(Wow.muted)
                            Spacer()
                            if let h = e.heroic.first(where: { $0 > 0 }) {
                                Text("Heroic:").font(.caption).foregroundStyle(Wow.muted)
                                EntityLink(kind: .creature, id: h)
                            } else if instance.difficulties.count > 1 {
                                Button("Create Heroic Version") { Task { await makeHeroic(e.entry) } }
                                    .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small).disabled(busy)
                            }
                        }
                    }
                }
                if let tables { KeyedTablesEditor(model: tables) }
            }
            .padding(18)
        }
        .task { await load() }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            c()
        }
    }

    private func load() async {
        guard let db = app.db else { return }
        let m = instance.id
        // Bosses: DungeonEncounter.dbc, credit from instance_encounters
        var credits: [Int64: (Int64, Int64)] = [:]
        for r in (try? await db.query("SELECT `entry`, `creditType`, `creditEntry` FROM `instance_encounters`"))?.rows ?? [] { credits[r[0].int ?? 0] = (r[1].int ?? 0, r[2].int ?? 0) }
        if let chain = app.client, let d = chain.read("DBFilesClient\\DungeonEncounter.dbc"), let f = try? DBCFile(data: d) {
            var out: [(Int, String, Int, Int64, Int64)] = []
            for r in 0..<f.recordCount where Int64(f.uint(r, 1)) == m {
                let id = Int64(f.uint(r, 0))
                out.append((Int(f.uint(r, 3)), f.localized(r, 5), Int(f.uint(r, 2)), credits[id]?.1 ?? 0, credits[id]?.0 ?? 0))
            }
            bosses = out.sorted { ($0.2, $0.0) < ($1.2, $1.0) }.map { ($0.0, $0.1, $0.2, $0.3, $0.4) }
        }
        let ce = SQL.ident(await db.spawnEntryColumn("creature"))
        elites = ((try? await db.query("""
            SELECT t.`entry`, t.`name`, t.`rank`, t.`difficulty_entry_1`, t.`difficulty_entry_2`, t.`difficulty_entry_3`, COUNT(*) FROM `creature` c
            JOIN `creature_template` t ON t.`entry` = c.\(ce) WHERE c.`map` = \(m) AND t.`rank` >= 1 GROUP BY t.`entry` ORDER BY t.`rank` DESC, t.`name` LIMIT 150
            """))?.rows ?? []).map { ($0[0].int ?? 0, $0[1].string, $0[2].int ?? 0, [$0[3].int ?? 0, $0[4].int ?? 0, $0[5].int ?? 0], $0[6].int ?? 0) }
        entrances = ((try? await db.query("""
            SELECT t.`ID`, t.`Name`, a.`map`, a.`x`, a.`y`, a.`z` FROM `areatrigger_teleport` t JOIN `areatrigger` a ON a.`entry` = t.`ID` WHERE t.`target_map` = \(m)
            """))?.rows ?? []).map { ($0[0].int ?? 0, $0[1].string, $0[2].int ?? 0, $0[3].double ?? 0, $0[4].double ?? 0, $0[5].double ?? 0) }
        let t = KeyedTablesModel(specs: [
            KeyedTableSpec(table: "instance_template", key: "map", title: "Instance Settings", help: "Parent map, C++ instance script, whether mounts are allowed."),
            KeyedTableSpec(table: "dungeon_access_template", key: "map_id", title: "Entry Requirements",
                           help: "Level range and average item level per difficulty (0 normal, 1 heroic / 25, 2 10-heroic, 3 25-heroic)."),
            KeyedTableSpec(table: "dungeon_access_requirements", key: "dungeon_access_id", title: "Required Quests, Items, Achievements",
                           help: "requirement_type 0 = achievement, 1 = quest, 2 = item; dungeon_access_id is the id of a row above.",
                           filter: "`dungeon_access_id` IN (SELECT `id` FROM `dungeon_access_template` WHERE `map_id` = \(m))"),
        ], key: m, label: "instance \(instance.name)")
        await t.load(db)
        tables = t
    }

    /// Copies a creature as its heroic version (more health and damage) and links it.
    private func makeHeroic(_ entry: Int64) async {
        guard let db = app.db, let schema = try? await db.schema("creature_template") else { return }
        busy = true; defer { busy = false }
        do {
            guard var row = try await db.fetchRows("creature_template", where: "`entry` = \(entry)").first else { return }
            let id = try await db.nextFreeID(table: "creature_template", column: "entry", minimum: Prefs.customStart(.creature))
            func set(_ c: String, _ v: SQLValue) { if let k = schema.resolve(c) { row[k] = v } }
            func mul(_ c: String, _ f: Double) { if let k = schema.resolve(c) { row[k] = .double((row[k]?.double ?? 1) * f) } }
            set("entry", .integer(id))
            set("difficulty_entry_1", .integer(0)); set("difficulty_entry_2", .integer(0)); set("difficulty_entry_3", .integer(0))
            set("name", .text((row[schema.resolve("name") ?? "name"]?.string ?? "") + " (1)"))
            mul("HealthModifier", 1.5); mul("DamageModifier", 1.5)
            var sql = [SQLBuilder.insert("creature_template", schema: schema, rows: [row])!]
            if let ms = try? await db.schema("creature_template_model") {
                let models = try await db.fetchRows("creature_template_model", where: "`CreatureID` = \(entry)").map { r -> [String: SQLValue] in
                    var v = r; v[ms.resolve("CreatureID") ?? "CreatureID"] = .integer(id); return v
                }
                if let ins = SQLBuilder.insert("creature_template_model", schema: ms, rows: models) { sql.append(ins) }
            }
            sql.append("UPDATE `creature_template` SET `difficulty_entry_1` = \(id) WHERE `entry` = \(entry);")
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Heroic version \(id) of creature \(entry)", kind: .creature, entityID: id, sql: sql.joined(separator: "\n"), database: db.worldName))
            app.show(.success, "Created heroic version \(id) (1.5× health and damage) — open it to fine-tune")
            await load()
        } catch { app.show(.error, error.localizedDescription) }
    }
}
