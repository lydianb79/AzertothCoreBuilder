import SwiftUI

/// Achievements and titles: browse the game's, give rewards, make new ones (server + client patch).
struct AchievementsView: View {
    @Environment(AppModel.self) private var app
    struct Entry: Identifiable, Hashable { let id: Int; var name: String; var description: String; var category: Int; var points: Int; var icon: Int; var reward: String; var custom: Bool }
    struct Criterion: Hashable { let id: Int; let type: Int; let asset: Int; let quantity: Int; let text: String }
    @State private var tab = 0
    @State private var entries: [Entry] = []
    @State private var criteria: [Int: [Criterion]] = [:]
    @State private var categories: [Int: String] = [:]
    @State private var titles: [(id: Int, name: String, mask: Int, custom: Bool)] = []
    @State private var selected: Int?
    @State private var selectedTitle: Int?
    @State private var query = ""
    var initial: Int? = nil

    var body: some View {
        SplitPane(.leading, key: "achievements.list", defaultWidth: 320, minWidth: 260, maxWidth: 460) {
            if tab == 0 {
                if let id = selected, let e = entries.first(where: { $0.id == id }) {
                    if e.custom, let i = (app.clientPatch.project.achievements ?? []).firstIndex(where: { $0.id == id }) {
                        CustomAchievementEditor(index: i, categories: categories) { Task { await load() } }.id(id)
                    } else {
                        AchievementDetail(entry: e, criteria: criteria[id] ?? [], category: categories[e.category] ?? "") { copy(e) }.id(id)
                    }
                } else {
                    ContentUnavailableView("Choose an achievement", systemImage: "trophy", description: Text("Give rewards (titles, items) to the game's achievements, or make your own."))
                }
            } else {
                if let id = selectedTitle, let i = (app.clientPatch.project.titles ?? []).firstIndex(where: { $0.id == id }) {
                    CustomTitleEditor(index: i) { Task { await load() } }.id(id)
                } else if let id = selectedTitle, let t = titles.first(where: { $0.id == id }) {
                    TitleDetail(id: t.id, name: t.name, mask: t.mask).id(id)
                } else {
                    ContentUnavailableView("Choose a title", systemImage: "rosette", description: Text("Titles show with the player's name. Achievements give them (reward TitleA / TitleH)."))
                }
            }
        } side: {
            VStack(spacing: 8) {
                Picker("", selection: $tab) { Text("Achievements").tag(0); Text("Titles").tag(1) }.pickerStyle(.segmented).labelsHidden()
                HStack {
                    TextField("Search", text: $query).textFieldStyle(.roundedBorder)
                    Button { Task { tab == 0 ? await newAchievement() : await newTitle() } } label: { Label("New", systemImage: "plus") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small).disabled(app.client == nil)
                }
                ScrollView { tab == 0 ? AnyView(achievementList) : AnyView(titleList) }
            }
            .padding(10)
        }
        .task { await load(); if selected == nil { selected = initial } }
    }

    private var achievementList: some View {
        let q = query.lowercased()
        let list = entries.filter { q.isEmpty || $0.name.lowercased().contains(q) || String($0.id) == q }
        let groups = Dictionary(grouping: list) { $0.custom ? -1 : $0.category }
        let keys = groups.keys.sorted { a, b in a == -1 ? true : b == -1 ? false : (categories[a] ?? "") < (categories[b] ?? "") }
        return LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
            ForEach(keys, id: \.self) { k in
                Section {
                    ForEach(groups[k] ?? []) { e in
                        Button { selected = e.id } label: {
                            HStack(spacing: 8) {
                                SpellBookIcon(path: app.spellBook?.iconPath(icon: e.icon) ?? "", size: 24)
                                Text(e.name).foregroundStyle(selected == e.id ? Wow.gold : Wow.cream).lineLimit(1)
                                Spacer()
                                Text("\(e.points)").font(.caption).foregroundStyle(Wow.muted)
                            }
                            .padding(3)
                            .background(RoundedRectangle(cornerRadius: 4).fill(selected == e.id ? Wow.red.opacity(0.35) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text((k == -1 ? "Yours" : categories[k] ?? "Category \(k)").uppercased()).font(Wow.font(10.5)).tracking(1.2).foregroundStyle(Wow.goldDim)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5).background(Color.black.opacity(0.85))
                }
            }
        }
    }

    private var titleList: some View {
        let q = query.lowercased()
        return LazyVStack(alignment: .leading, spacing: 1) {
            ForEach(titles.filter { q.isEmpty || $0.name.lowercased().contains(q) }, id: \.id) { t in
                Button { selectedTitle = t.id } label: {
                    HStack {
                        Text(t.name.replacingOccurrences(of: "%s", with: "Name").trimmingCharacters(in: .whitespaces))
                            .foregroundStyle(selectedTitle == t.id ? Wow.gold : Wow.cream).lineLimit(1)
                        if t.custom { Badge(text: "YOURS", color: .pink) }
                        Spacer()
                    }
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 4).fill(selectedTitle == t.id ? Wow.red.opacity(0.35) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    func load() async {
        await app.ensureSpellBook()
        guard let chain = app.client else { return }
        let patch = app.clientPatch
        func open(_ n: String) -> DBCFile? { chain.read("DBFilesClient\\\(n).dbc", excluding: patch.project.patchName).flatMap { try? DBCFile(data: $0) } }
        var cats: [Int: String] = [:]
        if let c = open("Achievement_Category") { for r in 0..<c.recordCount { cats[Int(c.uint(r, 0))] = c.localized(r, 2) } }
        categories = cats
        var list: [Entry] = []
        if let a = open("Achievement") {
            for r in 0..<a.recordCount where a.uint(r, 41) & 1 == 0 {
                list.append(Entry(id: Int(a.uint(r, 0)), name: a.localized(r, 4), description: a.localized(r, 21), category: Int(a.uint(r, 38)),
                                  points: Int(a.uint(r, 39)), icon: Int(a.uint(r, 42)), reward: a.localized(r, 43), custom: false))
            }
        }
        for c in patch.project.achievements ?? [] {
            list.append(Entry(id: c.id, name: c.name, description: c.description, category: c.category, points: c.points, icon: c.iconID, reward: c.reward, custom: true))
        }
        entries = list.sorted { $0.name < $1.name }
        var crit: [Int: [Criterion]] = [:]
        if let c = open("Achievement_Criteria") {
            for r in 0..<c.recordCount {
                crit[Int(c.uint(r, 1)), default: []].append(Criterion(id: Int(c.uint(r, 0)), type: Int(c.uint(r, 2)), asset: Int(c.uint(r, 3)), quantity: Int(c.uint(r, 4)), text: c.localized(r, 9)))
            }
        }
        criteria = crit
        var tl: [(Int, String, Int, Bool)] = []
        if let t = open("CharTitles") { for r in 0..<t.recordCount { tl.append((Int(t.uint(r, 0)), t.localized(r, 2), Int(t.uint(r, 36)), false)) } }
        for t in patch.project.titles ?? [] { tl.append((t.id, t.name, t.maskID, true)) }
        titles = tl.sorted { ($0.3 ? 0 : 1, $0.1) < ($1.3 ? 0 : 1, $1.1) }
    }

    private func copy(_ e: Entry) {
        guard let chain = app.client else { return }
        let ids = app.clientPatch.nextAchievementIDs(chain: chain)
        var next = ids.criterion
        let cr = (criteria[e.id] ?? []).map { c -> CustomCriterion in defer { next += 1 }; return CustomCriterion(id: next, type: c.type, asset: c.asset, quantity: c.quantity, description: c.text) }
        add(CustomAchievement(id: ids.achievement, name: e.name + " (copy)", description: e.description, reward: e.reward, category: e.category, points: e.points, iconID: e.icon, criteria: cr))
    }

    private func newAchievement() async {
        guard let chain = app.client else { return }
        let ids = app.clientPatch.nextAchievementIDs(chain: chain)
        add(CustomAchievement(id: ids.achievement, name: "New Achievement", description: "Kill the creature.",
                              criteria: [CustomCriterion(id: ids.criterion, type: 0, asset: 0, quantity: 1, description: "")]))
    }

    /// New achievements start in the project only; Save sends them to the server.
    private func add(_ a: CustomAchievement) {
        app.clientPatch.project.achievements = (app.clientPatch.project.achievements ?? []) + [a]
        app.clientPatch.save()
        Task { await load(); selected = a.id }
    }

    private func newTitle() async {
        guard let chain = app.client else { return }
        let ids = app.clientPatch.nextAchievementIDs(chain: chain)
        guard ids.mask < 192 else { app.show(.error, "No title slots left (players can have 192 title bits)"); return }
        let t = CustomTitle(id: ids.title, maskID: ids.mask, name: "%s the Builder")
        app.clientPatch.project.titles = (app.clientPatch.project.titles ?? []) + [t]
        app.clientPatch.save()
        await load(); selectedTitle = t.id
    }
}

/// The reward table, shared by game and custom achievements.
private func rewardSpec(_ id: Int) -> KeyedTableSpec {
    KeyedTableSpec(table: "achievement_reward", key: "ID", title: "Reward",
                   help: "TitleA / TitleH: title ID for Alliance / Horde (see Titles). ItemID: sent by mail from the Sender creature, with Subject and Body.",
                   kinds: ["ItemID": .reference(.item), "Sender": .reference(.creature)])
}

private struct AchievementDetail: View {
    @Environment(AppModel.self) private var app
    let entry: AchievementsView.Entry
    let criteria: [AchievementsView.Criterion]
    let category: String
    let copy: () -> Void
    @State private var tables: KeyedTablesModel?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                AchievementHeader(name: entry.name, description: entry.description, points: entry.points, icon: entry.icon, subtitle: "\(category) · ID \(entry.id)") {
                    Button { copy() } label: { Label("Make Custom Copy", systemImage: "plus.square.on.square") }.buttonStyle(WowSecondaryButtonStyle())
                }
                if !entry.reward.isEmpty { Text(entry.reward).foregroundStyle(.green) }
                if !criteria.isEmpty {
                    Text("CRITERIA").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    ForEach(criteria, id: \.id) { c in CriterionLine(type: c.type, asset: c.asset, quantity: c.quantity, text: c.text) }
                }
                if let tables { KeyedTablesEditor(model: tables) }
            }
            .padding(20)
        }
        .task {
            guard let db = app.db else { return }
            let m = KeyedTablesModel(specs: [rewardSpec(entry.id)], key: Int64(entry.id), label: "achievement \(entry.name)")
            await m.load(db); tables = m
        }
    }
}

private struct AchievementHeader<Actions: View>: View {
    @Environment(AppModel.self) private var app
    let name: String, description: String, points: Int, icon: Int, subtitle: String
    @ViewBuilder let actions: () -> Actions
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            SpellBookIcon(path: app.spellBook?.iconPath(icon: icon) ?? "", size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(Wow.font(22)).foregroundStyle(Wow.gold)
                Text(description).foregroundStyle(Wow.cream)
                Text(subtitle).font(.caption).foregroundStyle(Wow.muted)
            }
            Spacer()
            VStack(spacing: 2) {
                Image(systemName: "shield.fill").font(.system(size: 30)).foregroundStyle(Wow.goldDark)
                    .overlay(Text("\(points)").font(.callout.bold()).foregroundStyle(.white))
            }
            actions()
        }
    }
}

private struct CriterionLine: View {
    let type: Int, asset: Int, quantity: Int, text: String
    var body: some View {
        let meta = AchievementMeta.types.first { $0.id == type }
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle").foregroundStyle(Wow.muted)
            Text(text.isEmpty ? AchievementMeta.typeName(type) : text).foregroundStyle(Wow.cream)
            Text(AchievementMeta.typeName(type)).font(.caption).foregroundStyle(Wow.muted)
            if let k = meta?.asset, asset > 0 { EntityLink(kind: k, id: Int64(asset)) }
            else if asset > 0 { Text("\(meta?.assetLabel ?? "Asset") \(asset)").font(.caption).foregroundStyle(Wow.muted) }
            if quantity > 1 { Text("× \(quantity)").font(.caption).foregroundStyle(Wow.muted) }
        }
    }
}

private struct CustomAchievementEditor: View {
    @Environment(AppModel.self) private var app
    let index: Int
    let categories: [Int: String]
    let changed: () -> Void
    @State private var a: CustomAchievement?
    @State private var saved: CustomAchievement?
    @State private var tables: KeyedTablesModel?
    @State private var pickIcon = false

    var body: some View {
        ScrollView {
            if let binding = Binding($a) {
                VStack(alignment: .leading, spacing: 14) {
                    AchievementHeader(name: binding.wrappedValue.name, description: binding.wrappedValue.description, points: binding.wrappedValue.points, icon: binding.wrappedValue.iconID,
                                      subtitle: "Yours · ID \(binding.wrappedValue.id)" + (saved == nil ? " · not on the server yet" : "")) {
                        HStack {
                            Button("Delete", role: .destructive) { Task { await delete() } }.buttonStyle(WowSecondaryButtonStyle())
                            Button("Save") { Task { await save() } }.buttonStyle(WowButtonStyle()).disabled(a == saved)
                        }
                    }
                    Grid(alignment: .leading, verticalSpacing: 8) {
                        GridRow { Text("Name").foregroundStyle(Wow.muted); TextField("", text: binding.name).textFieldStyle(.roundedBorder) }
                        GridRow { Text("Description").foregroundStyle(Wow.muted); TextField("", text: binding.description).textFieldStyle(.roundedBorder) }
                        GridRow { Text("Reward text").foregroundStyle(Wow.muted); TextField("Reward: Title \"%s the Builder\"", text: binding.reward).textFieldStyle(.roundedBorder) }
                        GridRow {
                            Text("Category").foregroundStyle(Wow.muted)
                            HStack {
                                Picker("", selection: binding.category) { ForEach(categories.sorted { $0.value < $1.value }, id: \.key) { Text($0.value).tag($0.key) } }.labelsHidden().fixedSize()
                                Text("Points").foregroundStyle(Wow.muted)
                                Picker("", selection: binding.points) { ForEach([0, 5, 10, 15, 20, 25, 50], id: \.self) { Text("\($0)").tag($0) } }.labelsHidden().fixedSize()
                                Text("For").foregroundStyle(Wow.muted)
                                Picker("", selection: binding.faction) { Text("Both").tag(-1); Text("Horde").tag(0); Text("Alliance").tag(1) }.labelsHidden().fixedSize()
                                Button("Icon…") { pickIcon = true }.buttonStyle(WowSecondaryButtonStyle())
                            }
                        }
                    }
                    HStack {
                        Text("CRITERIA").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                        Spacer()
                        Button { addCriterion() } label: { Label("Add", systemImage: "plus") }.buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                    }
                    Text("All criteria must be done (the server counts them as players play).").font(.caption).foregroundStyle(Wow.muted)
                    ForEach(binding.criteria) { $c in
                        HStack(spacing: 8) {
                            Picker("", selection: $c.type) { ForEach(AchievementMeta.types, id: \.id) { Text($0.name).tag($0.id) } }.labelsHidden().frame(width: 220)
                            let meta = AchievementMeta.types.first { $0.id == c.type }
                            if meta?.asset != nil || meta?.assetLabel != nil {
                                Text(meta?.asset.map { $0 == .creature ? "Creature" : $0 == .item ? "Item" : $0 == .quest ? "Quest" : "Object" } ?? meta?.assetLabel ?? "").font(.caption).foregroundStyle(Wow.muted)
                                TextField("", value: $c.asset, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 80)
                                if let k = meta?.asset, c.asset > 0 { EntityLink(kind: k, id: Int64(c.asset)) }
                            }
                            Text("×").foregroundStyle(Wow.muted)
                            TextField("", value: $c.quantity, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 60)
                            TextField("Shown text (optional)", text: $c.description).textFieldStyle(.roundedBorder)
                            Button { a?.criteria.removeAll { $0.id == c.id } } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                    if let tables { KeyedTablesEditor(model: tables) }
                }
                .padding(20)
            }
        }
        .task {
            let cur = app.clientPatch.project.achievements?[index]
            a = cur
            guard let db = app.db, let cur else { return }
            let r = try? await db.query("SELECT COUNT(*) FROM `achievement_dbc` WHERE `ID` = \(cur.id)")
            if (r?.rows.first?[0].int ?? 0) > 0 { saved = cur }
            let m = KeyedTablesModel(specs: [rewardSpec(cur.id)], key: Int64(cur.id), label: "achievement \(cur.name)")
            await m.load(db); tables = m
        }
        .sheet(isPresented: $pickIcon) {
            if let book = app.spellBook {
                SpellIconPicker(book: book) { id, custom in
                    if custom != nil { app.show(.error, "Your own icons work for spells only — pick a game icon") } else { a?.iconID = id }
                }
            }
        }
    }

    private func addCriterion() {
        guard let chain = app.client, var cur = a else { return }
        let next = max(app.clientPatch.nextAchievementIDs(chain: chain).criterion, (cur.criteria.map(\.id).max() ?? 0) + 1)
        cur.criteria.append(CustomCriterion(id: next, type: 0))
        a = cur
    }

    private func save() async {
        guard let db = app.db, let chain = app.client, let cur = a,
              let as_ = try? await db.schema("achievement_dbc"), let cs = try? await db.schema("achievement_criteria_dbc") else { return }
        let t = app.clientPatch.achievementTables(chain: chain, achievements: [cur], titles: [])
        guard let aw = t.achievements, let cw = t.criteria, let rec = aw.record(id: UInt32(cur.id)) else { return }
        var sql = ["DELETE FROM `achievement_dbc` WHERE `ID` = \(cur.id);", "DELETE FROM `achievement_criteria_dbc` WHERE `Achievement_Id` = \(cur.id);"]
        if let ins = SQLBuilder.insert("achievement_dbc", schema: as_, rows: [aw.serverRow(rec, schema: as_)]) { sql.append(ins) }
        let crows = cur.criteria.compactMap { c in cw.record(id: UInt32(c.id)).map { cw.serverRow($0, schema: cs) } }
        if let ins = SQLBuilder.insert("achievement_criteria_dbc", schema: cs, rows: crows) { sql.append(ins) }
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Achievement \(cur.name) (\(cur.id))", sql: sql.joined(separator: "\n"), database: db.worldName))
            app.clientPatch.project.achievements?[index] = cur
            app.clientPatch.save()
            saved = cur
            changed()
            app.show(.success, "Saved — restart the server, and rebuild the client patch")
        } catch { app.show(.error, error.localizedDescription) }
    }

    private func delete() async {
        guard let db = app.db, let cur = a else { return }
        let sql = ["DELETE FROM `achievement_dbc` WHERE `ID` = \(cur.id);", "DELETE FROM `achievement_criteria_dbc` WHERE `Achievement_Id` = \(cur.id);",
                   "DELETE FROM `achievement_reward` WHERE `ID` = \(cur.id);"]
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Deleted achievement \(cur.name) (\(cur.id))", sql: sql.joined(separator: "\n"), database: db.worldName))
            app.clientPatch.project.achievements?.removeAll { $0.id == cur.id }
            app.clientPatch.save()
            changed()
        } catch { app.show(.error, error.localizedDescription) }
    }
}

private struct TitleDetail: View {
    @Environment(AppModel.self) private var app
    let id: Int, name: String, mask: Int
    @State private var givenBy: [(Int64, String)] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(name.replacingOccurrences(of: "%s", with: "Arthas").trimmingCharacters(in: .whitespaces)).font(Wow.font(24)).foregroundStyle(Wow.gold)
            Text("Title \(id) · bit \(mask)").foregroundStyle(Wow.muted)
            TitleGivers(id: id)
            Spacer()
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Achievements whose reward is this title.
private struct TitleGivers: View {
    @Environment(AppModel.self) private var app
    let id: Int
    @State private var list: [Int64] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("GIVEN BY").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            if list.isEmpty { Text("No achievement gives this title. Open an achievement and set TitleA / TitleH to \(id) in its Reward.").font(.callout).foregroundStyle(Wow.muted) }
            ForEach(list, id: \.self) { a in Text("Achievement \(a)").foregroundStyle(Wow.cream) }
        }
        .task {
            guard let db = app.db else { return }
            list = ((try? await db.query("SELECT `ID` FROM `achievement_reward` WHERE `TitleA` = \(id) OR `TitleH` = \(id)"))?.rows ?? []).compactMap { $0[0].int }
        }
    }
}

private struct CustomTitleEditor: View {
    @Environment(AppModel.self) private var app
    let index: Int
    let changed: () -> Void
    @State private var t: CustomTitle?
    @State private var saved: CustomTitle?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let b = Binding($t) {
                HStack {
                    Text(b.wrappedValue.name.replacingOccurrences(of: "%s", with: "Arthas").trimmingCharacters(in: .whitespaces)).font(Wow.font(24)).foregroundStyle(Wow.gold)
                    Spacer()
                    Button("Delete", role: .destructive) { Task { await delete() } }.buttonStyle(WowSecondaryButtonStyle())
                    Button("Save") { Task { await save() } }.buttonStyle(WowButtonStyle()).disabled(t == saved)
                }
                Text("Title \(b.wrappedValue.id) · bit \(b.wrappedValue.maskID)" + (saved == nil ? " · not on the server yet" : "")).foregroundStyle(Wow.muted)
                Grid(alignment: .leading, verticalSpacing: 8) {
                    GridRow { Text("Name").foregroundStyle(Wow.muted); TextField("%s the Builder", text: b.name).textFieldStyle(.roundedBorder).frame(width: 300) }
                    GridRow { Text("Female").foregroundStyle(Wow.muted); TextField("Same as above", text: b.nameFemale).textFieldStyle(.roundedBorder).frame(width: 300) }
                }
                Text("%s is the player's name: \"%s the Builder\" or \"Builder %s\".").font(.caption).foregroundStyle(Wow.muted)
                TitleGivers(id: b.wrappedValue.id)
            }
            Spacer()
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .task {
            let cur = app.clientPatch.project.titles?[index]
            t = cur
            guard let db = app.db, let cur else { return }
            if ((try? await db.query("SELECT COUNT(*) FROM `chartitles_dbc` WHERE `ID` = \(cur.id)"))?.rows.first?[0].int ?? 0) > 0 { saved = cur }
        }
    }

    private func save() async {
        guard let db = app.db, let chain = app.client, let cur = t, let s = try? await db.schema("chartitles_dbc") else { return }
        guard let w = app.clientPatch.achievementTables(chain: chain, achievements: [], titles: [cur]).titles, let rec = w.record(id: UInt32(cur.id)) else { return }
        var sql = ["DELETE FROM `chartitles_dbc` WHERE `ID` = \(cur.id);"]
        if let ins = SQLBuilder.insert("chartitles_dbc", schema: s, rows: [w.serverRow(rec, schema: s)]) { sql.append(ins) }
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Title \(cur.name) (\(cur.id))", sql: sql.joined(separator: "\n"), database: db.worldName))
            app.clientPatch.project.titles?[index] = cur
            app.clientPatch.save()
            saved = cur
            changed()
            app.show(.success, "Saved — restart the server, and rebuild the client patch")
        } catch { app.show(.error, error.localizedDescription) }
    }

    private func delete() async {
        guard let db = app.db, let cur = t else { return }
        let sql = "DELETE FROM `chartitles_dbc` WHERE `ID` = \(cur.id);"
        do {
            try await db.transaction([sql])
            app.journal.add(ChangeEntry(title: "Deleted title \(cur.name)", sql: sql, database: db.worldName))
            app.clientPatch.project.titles?.removeAll { $0.id == cur.id }
            app.clientPatch.save()
            changed()
        } catch { app.show(.error, error.localizedDescription) }
    }
}
