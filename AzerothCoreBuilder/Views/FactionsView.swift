import SwiftUI

/// Factions and reputation: who gives reputation (kills, quests), rates, and new factions.
struct FactionsView: View {
    @Environment(AppModel.self) private var app
    struct Faction: Identifiable, Hashable { let id: Int; var name: String; var description: String; var parent: Int; var repIndex: Int; var base: Int; var custom: Bool }
    @State private var factions: [Faction] = []
    @State private var selected: Int?
    @State private var query = ""
    @State private var showAll = false
    var initial: Int? = nil

    var body: some View {
        SplitPane(.leading, key: "factions.list", defaultWidth: 300, minWidth: 240, maxWidth: 440) {
            if let id = selected, let f = factions.first(where: { $0.id == id }) {
                FactionDetail(faction: f, parentName: factions.first { $0.id == f.parent }?.name, reload: { Task { await load() } }).id(id)
            } else {
                ContentUnavailableView("Choose a faction", systemImage: "flag.2.crossed", description: Text("See who gives reputation with a faction — kills, quests — and change it, or make a new faction."))
            }
        } side: {
            VStack(spacing: 8) {
                HStack {
                    Text("Factions").font(Wow.font(18)).foregroundStyle(Wow.gold)
                    Spacer()
                    Button { Task { await newFaction() } } label: { Label("New", systemImage: "plus") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small).disabled(app.client == nil)
                }
                TextField("Search", text: $query).textFieldStyle(.roundedBorder)
                Toggle("Also factions without reputation", isOn: $showAll).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                ScrollView { list }
            }
            .padding(10)
        }
        .task { await load(); if selected == nil { selected = initial } }
    }

    private var list: some View {
        let q = query.lowercased()
        let parents = Set(factions.map(\.parent))
        let visible = factions.filter { (showAll || $0.repIndex >= 0 || parents.contains($0.id)) && (q.isEmpty || $0.name.lowercased().contains(q)) }
        let headers = Dictionary(grouping: visible) { $0.parent }
        func rows(_ parent: Int, _ depth: Int) -> [(Faction, Int)] {
            (headers[parent] ?? []).sorted { $0.name < $1.name }.flatMap { f in [(f, depth)] + (depth < 3 ? rows(f.id, depth + 1) : []) }
        }
        let flat = q.isEmpty ? rows(0, 0) : visible.map { ($0, 0) }
        return LazyVStack(alignment: .leading, spacing: 1) {
            ForEach(flat, id: \.0.id) { f, depth in
                Button { selected = f.id } label: {
                    HStack(spacing: 6) {
                        if f.custom { Circle().fill(.pink).frame(width: 6, height: 6) }
                        Text(f.name.isEmpty ? "Faction \(f.id)" : f.name)
                            .font(f.repIndex < 0 ? Wow.font(12) : .body)
                            .foregroundStyle(selected == f.id ? Wow.gold : (f.repIndex < 0 ? Wow.goldDim : Wow.cream)).lineLimit(1)
                        Spacer()
                    }
                    .padding(.leading, CGFloat(depth) * 14).padding(.vertical, 3).padding(.horizontal, 4)
                    .background(RoundedRectangle(cornerRadius: 4).fill(selected == f.id ? Wow.red.opacity(0.35) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    func load() async {
        guard let chain = app.client else { return }
        var out: [Faction] = []
        if let d = chain.read("DBFilesClient\\Faction.dbc", excluding: app.clientPatch.project.patchName), let f = try? DBCFile(data: d) {
            for r in 0..<f.recordCount {
                out.append(Faction(id: Int(f.uint(r, 0)), name: f.localized(r, 23), description: f.localized(r, 40), parent: Int(f.uint(r, 18)),
                                   repIndex: Int(Int32(bitPattern: f.uint(r, 1))), base: Int(Int32(bitPattern: f.uint(r, 10))), custom: false))
            }
        }
        for c in app.clientPatch.project.factions ?? [] {
            out.append(Faction(id: c.id, name: c.name, description: c.description, parent: c.parent, repIndex: c.reputationIndex, base: c.baseReputation, custom: true))
        }
        factions = out
    }

    private func newFaction() async {
        guard let chain = app.client else { return }
        let ids = app.clientPatch.nextFactionIDs(chain: chain)
        guard ids.index <= ReputationMeta.maxIndex else { app.show(.error, "No reputation slots left (players have \(ReputationMeta.maxIndex + 1))"); return }
        let f = CustomFaction(id: ids.faction, reputationIndex: ids.index, templateID: ids.template, name: "New Faction", description: "")
        app.clientPatch.project.factions = (app.clientPatch.project.factions ?? []) + [f]
        app.clientPatch.save()
        await load()
        selected = f.id
    }
}

private struct FactionDetail: View {
    @Environment(AppModel.self) private var app
    let faction: FactionsView.Faction
    let parentName: String?
    let reload: () -> Void
    @State private var kills: [(creature: Int64, value: Int64, max: Int64, slot: Int)] = []
    @State private var quests: [(quest: Int64, value: Int64)] = []
    @State private var members = 0
    @State private var tables: KeyedTablesModel?
    @State private var pickCreature = false
    @State private var pickQuest = false
    @State private var killValue = 10
    @State private var questValue = 250

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if faction.custom, let i = app.clientPatch.project.factions?.firstIndex(where: { $0.id == faction.id }) {
                    CustomFactionEditor(index: i, reload: reload)
                } else {
                    Text(faction.name).font(Wow.font(24)).foregroundStyle(Wow.gold)
                    if !faction.description.isEmpty { Text(faction.description).foregroundStyle(Wow.cream).fixedSize(horizontal: false, vertical: true) }
                    Text("Faction \(faction.id)" + (parentName.map { " · under \($0)" } ?? "") + (faction.repIndex >= 0 ? " · starts at \(ReputationMeta.rank(faction.base)) (\(faction.base))" : " · no reputation (a header or creature-only faction)"))
                        .font(.callout).foregroundStyle(Wow.muted)
                }
                if members > 0 { Text("\(members) creature types belong to this faction.").font(.callout).foregroundStyle(Wow.muted) }
                if faction.repIndex >= 0 {
                    section("REPUTATION FOR KILLS (\(kills.count))") {
                        HStack {
                            Text("Add a creature worth").foregroundStyle(Wow.muted)
                            TextField("", value: $killValue, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                            Button("Choose Creature…") { pickCreature = true }.buttonStyle(WowSecondaryButtonStyle())
                        }
                        .controlSize(.small)
                        ForEach(kills.prefix(100), id: \.creature) { k in
                            HStack {
                                EntityLink(kind: .creature, id: k.creature)
                                Text("+\(k.value) up to \(ReputationMeta.ranks[safe: Int(k.max)]?.name ?? "Exalted")").font(.caption).foregroundStyle(Wow.muted)
                                Spacer()
                                Button { Task { await removeKill(k.creature, slot: k.slot) } } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                            }
                        }
                    }
                    section("REPUTATION FROM QUESTS (\(quests.count))") {
                        HStack {
                            Text("Add a quest worth").foregroundStyle(Wow.muted)
                            TextField("", value: $questValue, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                            Button("Choose Quest…") { pickQuest = true }.buttonStyle(WowSecondaryButtonStyle())
                        }
                        .controlSize(.small)
                        ForEach(quests.prefix(150), id: \.quest) { q in
                            HStack {
                                EntityLink(kind: .quest, id: q.quest)
                                Text(q.value != 0 ? "\(q.value > 0 ? "+" : "")\(q.value)" : "by quest level").font(.caption).foregroundStyle(Wow.muted)
                                Spacer()
                            }
                        }
                    }
                }
                if let tables { KeyedTablesEditor(model: tables) }
            }
            .padding(20)
        }
        .task { await load() }
        .sheet(isPresented: $pickCreature) { EntityPickerSheet(kind: .creature) { id in Task { await addKill(id) } } }
        .sheet(isPresented: $pickQuest) { EntityPickerSheet(kind: .quest) { id in Task { await addQuest(id) } } }
    }

    private func section<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) { Text(t).font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim); c() }
    }

    private func load() async {
        guard let db = app.db else { return }
        let id = faction.id
        kills = ((try? await db.query("""
            SELECT `creature_id`, IF(`RewOnKillRepFaction1` = \(id), `RewOnKillRepValue1`, `RewOnKillRepValue2`), IF(`RewOnKillRepFaction1` = \(id), `MaxStanding1`, `MaxStanding2`),
            IF(`RewOnKillRepFaction1` = \(id), 1, 2) FROM `creature_onkill_reputation` WHERE `RewOnKillRepFaction1` = \(id) OR `RewOnKillRepFaction2` = \(id) ORDER BY 2 DESC
            """))?.rows ?? []).map { ($0[0].int ?? 0, $0[1].int ?? 0, $0[2].int ?? 7, Int($0[3].int ?? 1)) }
        let cases = (1...5).map { "IF(`RewardFactionID\($0)` = \(id), `RewardFactionOverride\($0)` DIV 100, 0)" }.joined(separator: " + ")
        quests = ((try? await db.query("SELECT `ID`, \(cases) FROM `quest_template` WHERE \((1...5).map { "`RewardFactionID\($0)` = \(id)" }.joined(separator: " OR ")) ORDER BY `ID`"))?.rows ?? [])
            .map { ($0[0].int ?? 0, $0[1].int ?? 0) }
        // Creatures whose faction template belongs to this faction
        if let chain = app.client {
            var templates: [Int] = (app.clientPatch.project.factions ?? []).filter { $0.id == id }.map(\.templateID)
            if let d = chain.read("DBFilesClient\\FactionTemplate.dbc"), let f = try? DBCFile(data: d) {
                templates += (0..<f.recordCount).filter { Int(f.uint($0, 1)) == id }.map { Int(f.uint($0, 0)) }
            }
            if !templates.isEmpty {
                members = Int((try? await db.query("SELECT COUNT(*) FROM `creature_template` WHERE `faction` IN (\(templates.map(String.init).joined(separator: ",")))"))?.rows.first?[0].int ?? 0)
            }
        }
        let m = KeyedTablesModel(specs: [
            KeyedTableSpec(table: "reputation_reward_rate", key: "faction", title: "Reputation Rates", help: "Multipliers for reputation from quests, kills and spells (1 = normal)."),
            KeyedTableSpec(table: "reputation_spillover_template", key: "faction", title: "Spillover", help: "Gaining reputation here also gives some with up to four other factions (rate, and up to which rank)."),
        ], key: Int64(id), label: "faction \(faction.name)")
        await m.load(db)
        tables = m
    }

    private func run(_ sql: [String], _ title: String) async {
        guard let db = app.db else { return }
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: title, sql: sql.joined(separator: "\n"), database: db.worldName))
            app.show(.success, "Saved — restart the server (or .reload creature_onkill_reputation)")
            await load()
        } catch { app.show(.error, error.localizedDescription) }
    }

    private func addKill(_ creature: Int64) async {
        guard creature > 0, let db = app.db else { return }
        let existing = try? await db.query("SELECT `RewOnKillRepFaction1`, `RewOnKillRepFaction2` FROM `creature_onkill_reputation` WHERE `creature_id` = \(creature)")
        let sql: String
        if let r = existing?.rows.first {
            if (r[0].int ?? 0) == 0 { sql = "UPDATE `creature_onkill_reputation` SET `RewOnKillRepFaction1` = \(faction.id), `RewOnKillRepValue1` = \(killValue), `MaxStanding1` = 7 WHERE `creature_id` = \(creature);" }
            else if (r[1].int ?? 0) == 0 { sql = "UPDATE `creature_onkill_reputation` SET `RewOnKillRepFaction2` = \(faction.id), `RewOnKillRepValue2` = \(killValue), `MaxStanding2` = 7 WHERE `creature_id` = \(creature);" }
            else { app.show(.error, "That creature already gives reputation with two factions"); return }
        } else {
            sql = "INSERT INTO `creature_onkill_reputation` (`creature_id`, `RewOnKillRepFaction1`, `RewOnKillRepValue1`, `MaxStanding1`) VALUES (\(creature), \(faction.id), \(killValue), 7);"
        }
        await run([sql], "Killing creature \(creature) gives \(killValue) reputation with \(faction.name)")
    }

    private func removeKill(_ creature: Int64, slot: Int) async {
        await run(["UPDATE `creature_onkill_reputation` SET `RewOnKillRepFaction\(slot)` = 0, `RewOnKillRepValue\(slot)` = 0 WHERE `creature_id` = \(creature);",
                   "DELETE FROM `creature_onkill_reputation` WHERE `creature_id` = \(creature) AND `RewOnKillRepFaction1` = 0 AND `RewOnKillRepFaction2` = 0;"],
                  "Creature \(creature) no longer gives reputation with \(faction.name)")
    }

    private func addQuest(_ quest: Int64) async {
        guard quest > 0, let db = app.db,
              let r = try? await db.query("SELECT \((1...5).map { "`RewardFactionID\($0)`" }.joined(separator: ", ")) FROM `quest_template` WHERE `ID` = \(quest)"),
              let row = r.rows.first else { return }
        guard let slot = (1...5).first(where: { (row[$0 - 1].int ?? 0) == 0 || (row[$0 - 1].int ?? 0) == Int64(faction.id) }) else {
            app.show(.error, "That quest already rewards five factions"); return
        }
        await run(["UPDATE `quest_template` SET `RewardFactionID\(slot)` = \(faction.id), `RewardFactionValue\(slot)` = 0, `RewardFactionOverride\(slot)` = \(questValue * 100) WHERE `ID` = \(quest);"],
                  "Quest \(quest) gives \(questValue) reputation with \(faction.name)")
    }
}

private struct CustomFactionEditor: View {
    @Environment(AppModel.self) private var app
    let index: Int
    let reload: () -> Void
    @State private var f: CustomFaction?
    @State private var saved: CustomFaction?
    @State private var headers: [(Int, String)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let b = Binding($f) {
                HStack {
                    TextField("Name", text: b.name).font(Wow.font(24)).textFieldStyle(.plain).foregroundStyle(Wow.gold)
                    Button("Delete", role: .destructive) { Task { await delete() } }.buttonStyle(WowSecondaryButtonStyle())
                    Button("Save") { Task { await save() } }.buttonStyle(WowButtonStyle()).disabled(f == saved)
                }
                .controlSize(.small)
                Text("Your faction \(b.wrappedValue.id) · reputation slot \(b.wrappedValue.reputationIndex) · creature faction \(b.wrappedValue.templateID)" + (saved == nil ? " · not on the server yet" : ""))
                    .font(.callout).foregroundStyle(Wow.muted)
                Grid(alignment: .leading, verticalSpacing: 8) {
                    GridRow { Text("Description").foregroundStyle(Wow.muted); TextField("Shown in the reputation window", text: b.description).textFieldStyle(.roundedBorder) }
                    GridRow {
                        Text("Listed under").foregroundStyle(Wow.muted)
                        Picker("", selection: b.parent) { Text("Other").tag(0); ForEach(headers, id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden().fixedSize()
                    }
                    GridRow {
                        Text("Players start at").foregroundStyle(Wow.muted)
                        Picker("", selection: b.baseReputation) { ForEach(ReputationMeta.ranks.dropFirst(), id: \.from) { Text($0.name).tag($0.from) } }.labelsHidden().fixedSize()
                    }
                    GridRow {
                        Text("Its creatures").foregroundStyle(Wow.muted)
                        Picker("", selection: b.reaction) { ForEach(CustomFaction.Reaction.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
                    }
                }
                Text("Give a creature this faction by setting its Faction field to \(b.wrappedValue.templateID). Players' reputation decides how it treats them: Hostile and below, it attacks.")
                    .font(.caption).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            let cur = app.clientPatch.project.factions?[index]
            f = cur
            if let chain = app.client, let d = chain.read("DBFilesClient\\Faction.dbc"), let fa = try? DBCFile(data: d) {
                let parents = Set((0..<fa.recordCount).map { Int(fa.uint($0, 18)) })
                headers = (0..<fa.recordCount).filter { parents.contains(Int(fa.uint($0, 0))) }.map { (Int(fa.uint($0, 0)), fa.localized($0, 23)) }.sorted { $0.1 < $1.1 }
            }
            guard let db = app.db, let cur else { return }
            if ((try? await db.query("SELECT COUNT(*) FROM `faction_dbc` WHERE `ID` = \(cur.id)"))?.rows.first?[0].int ?? 0) > 0 { saved = cur }
        }
    }

    private func save() async {
        guard let db = app.db, let chain = app.client, let cur = f,
              let fs = try? await db.schema("faction_dbc"), let ts = try? await db.schema("factiontemplate_dbc") else { return }
        let t = app.clientPatch.factionTables(chain: chain, factions: [cur])
        guard let fw = t.factions, let tw = t.templates, let fr = fw.record(id: UInt32(cur.id)), let tr = tw.record(id: UInt32(cur.templateID)) else { return }
        var sql = ["DELETE FROM `faction_dbc` WHERE `ID` = \(cur.id);", "DELETE FROM `factiontemplate_dbc` WHERE `ID` = \(cur.templateID);"]
        if let i = SQLBuilder.insert("faction_dbc", schema: fs, rows: [fw.serverRow(fr, schema: fs)]) { sql.append(i) }
        if let i = SQLBuilder.insert("factiontemplate_dbc", schema: ts, rows: [tw.serverRow(tr, schema: ts)]) { sql.append(i) }
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Faction \(cur.name) (\(cur.id))", sql: sql.joined(separator: "\n"), database: db.worldName))
            app.clientPatch.project.factions?[index] = cur
            app.clientPatch.save()
            saved = cur
            reload()
            app.show(.success, "Saved — restart the server, and rebuild the client patch")
        } catch { app.show(.error, error.localizedDescription) }
    }

    private func delete() async {
        guard let db = app.db, let cur = f else { return }
        let sql = ["DELETE FROM `faction_dbc` WHERE `ID` = \(cur.id);", "DELETE FROM `factiontemplate_dbc` WHERE `ID` = \(cur.templateID);"]
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Deleted faction \(cur.name)", sql: sql.joined(separator: "\n"), database: db.worldName))
            app.clientPatch.project.factions?.removeAll { $0.id == cur.id }
            app.clientPatch.save()
            reload()
        } catch { app.show(.error, error.localizedDescription) }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
