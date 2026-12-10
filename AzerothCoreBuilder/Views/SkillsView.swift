import SwiftUI

/// Skills and professions from the client, with each profession's recipes, its trainers and the starting skills
/// the server gives new characters.
struct SkillsView: View {
    var body: some View {
        SpellBookGate { book in SkillsBrowser(book: book) }
    }
}

private struct SkillsBrowser: View {
    let book: SpellBook
    @AppStorage("skills.selected") private var selected = 164   // Blacksmithing
    static let categories: [(Int, String)] = [(11, "Professions"), (9, "Secondary Skills"), (7, "Class Skills"),
                                              (6, "Weapon Skills"), (8, "Armor"), (10, "Languages"), (-1, "Racial Traits")]

    /// Racial traits are filed with the secondary skills in the client; they get their own group here.
    static func group(_ s: SpellBook.Skill) -> Int { s.name.localizedCaseInsensitiveContains("racial") ? -1 : s.category }

    var body: some View {
        SplitPane(.leading, key: "skills.list", defaultWidth: 280, minWidth: 220, maxWidth: 420) {
            if book.skills[selected] != nil {
                SkillDetailView(book: book, skillID: selected).id(selected)
            } else {
                ContentUnavailableView("Choose a skill", systemImage: "hammer.circle.fill")
            }
        } side: {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                    ForEach(Self.categories, id: \.0) { cat in
                        let list = book.skills.values.filter { Self.group($0) == cat.0 && !$0.name.isEmpty && book.abilitiesBySkill[$0.id] != nil }
                            .sorted { $0.name < $1.name }
                        Section {
                            ForEach(list) { s in row(s) }
                        } header: {
                            Text(cat.1.uppercased()).font(Wow.font(10.5)).tracking(1.2).foregroundStyle(Wow.goldDim)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).padding(.horizontal, 6)
                                .background(Color.black.opacity(0.85))
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    private func row(_ s: SpellBook.Skill) -> some View {
        Button { selected = s.id } label: {
            HStack(spacing: 8) {
                SpellBookIcon(path: book.iconPath(icon: s.iconID), size: 24)
                Text(s.name).foregroundStyle(selected == s.id ? Wow.gold : Wow.cream).lineLimit(1)
                Spacer()
                Text("\(book.abilitiesBySkill[s.id]?.count ?? 0)").font(.caption).foregroundStyle(Wow.muted).monospacedDigit()
            }
            .padding(.vertical, 3).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 4).fill(selected == s.id ? Wow.red.opacity(0.35) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SkillDetailView: View {
    @Environment(AppModel.self) private var app
    let book: SpellBook
    let skillID: Int
    @State private var query = ""
    @State private var trainers: [(id: Int64, name: String, subname: String)] = []
    @State private var server: KeyedTablesModel?
    /// Skill needed to learn each recipe: from trainers, else from the recipe item ("Plans: …")
    @State private var learnAt: [Int: Int] = [:]
    @State private var recipeItems: [Int: Int64] = [:]
    /// Trainers of this profession (trainer table) and the one being edited
    @State private var trainerIDs: [(id: Int64, name: String)] = []
    @State private var editTrainer: Int64 = 0
    @State private var trainerModel: KeyedTablesModel?
    @State private var createFor: Int?

    static let trainerSpec = KeyedTableSpec(table: "trainer_spell", key: "TrainerId", title: "Trainer recipes",
                                            help: "What the trainer teaches", reload: "reload trainer")

    /// Recipe item subclass and name prefix per profession
    static let recipeKind: [Int: (subclass: Int64, prefix: String)] = [
        165: (1, "Pattern: "), 197: (2, "Pattern: "), 202: (3, "Schematic: "), 164: (4, "Plans: "), 185: (5, "Recipe: "),
        171: (6, "Recipe: "), 129: (7, "Manual: "), 333: (8, "Formula: "), 356: (9, "Recipe: "), 755: (10, "Design: "), 773: (11, "Technique: "),
    ]

    private var skill: SpellBook.Skill { book.skills[skillID]! }
    private var isProfession: Bool { [9, 11].contains(SkillsBrowser.group(skill)) }

    static let serverTables: [KeyedTableSpec] = [
        KeyedTableSpec(table: "playercreateinfo_skills", key: "skill", title: "Starting Skill",
                       help: "New characters of these races / classes start with this skill at the given rank (0 = the maximum for their level). Applies after a server restart.",
                       kinds: ["racemask": .flags(GameEnums.races), "classmask": .flags(GameEnums.classes)]),
    ]

    /// Abilities of this skill, newest rank only once, sorted by required skill
    private var abilities: [SpellBook.SkillAbility] {
        var seen = Set<Int>()
        let q = query.lowercased()
        return (book.abilitiesBySkill[skillID] ?? [])
            .filter { a in
                guard seen.insert(a.spell).inserted, let s = book.spell(a.spell), !s.name.isEmpty else { return false }
                if q.isEmpty { return true }
                if s.name.lowercased().contains(q) { return true }
                return s.createdItems.contains { app.names.item(Int64($0))?.name.lowercased().contains(q) == true }
            }
            .sorted { (learn($0), book.spell($0.spell)?.name ?? "") < (learn($1), book.spell($1.spell)?.name ?? "") }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    SpellBookIcon(path: book.iconPath(icon: skill.iconID), size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(skill.name).font(Wow.font(22)).foregroundStyle(Wow.gold)
                        Text("\(SkillsBrowser.categories.first { $0.0 == SkillsBrowser.group(skill) }?.1 ?? "Skill") · Skill \(skillID)")
                            .font(.callout).foregroundStyle(Wow.muted)
                    }
                }
                if !skill.description.isEmpty {
                    Text(skill.description).foregroundStyle(Wow.cream).fixedSize(horizontal: false, vertical: true)
                }
                if !trainers.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("TRAINERS (\(trainers.count))").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                        FlowLayout(spacing: 10) {
                            ForEach(trainers.prefix(60), id: \.id) { t in
                                Button { app.open(.creature, id: t.id) } label: {
                                    Text(t.name).foregroundStyle(Color(red: 0.55, green: 0.75, blue: 1))
                                }
                                .buttonStyle(.plain)
                                .help(t.subname)
                            }
                        }
                    }
                }
                if let server { KeyedTablesEditor(model: server) }
                if isProfession && !trainerIDs.isEmpty { trainerBar }
                recipes
            }
            .padding(18)
        }
        .task {
            guard let db = app.db else { return }
            let m = KeyedTablesModel(specs: Self.serverTables, key: Int64(skillID), label: "skill \(skill.name) (\(skillID))")
            server = m
            await m.load(db)
            let r = try? await db.query("""
                SELECT DISTINCT c.entry, c.name, c.subname FROM trainer t JOIN creature_default_trainer d ON d.TrainerId = t.Id
                JOIN creature_template c ON c.entry = d.CreatureId WHERE t.Type = 2 AND t.Requirement = \(skillID) ORDER BY c.name
                """)
            trainers = (r?.rows ?? []).map { ($0[0].int ?? 0, $0[1].string, $0[2].string) }
            var levels: [Int: Int] = [:], items: [Int: Int64] = [:]
            for row in (try? await db.query("SELECT entry, spellid_2, RequiredSkillRank FROM item_template WHERE class = 9 AND RequiredSkill = \(skillID) AND spellid_2 > 0"))?.rows ?? [] {
                if let sp = row[1].int { levels[Int(sp)] = Int(row[2].int ?? 0); items[Int(sp)] = row[0].int }
            }
            for row in (try? await db.query("SELECT SpellId, MIN(ReqSkillRank) FROM trainer_spell WHERE ReqSkillLine = \(skillID) GROUP BY SpellId"))?.rows ?? [] {
                if let sp = row[0].int { levels[Int(sp)] = Int(row[1].int ?? 0) }
            }
            learnAt = levels; recipeItems = items
            let t = try? await db.query("""
                SELECT t.`Id`, COALESCE(MIN(c.`name`), '') FROM `trainer` t LEFT JOIN `creature_default_trainer` d ON d.`TrainerId` = t.`Id`
                LEFT JOIN `creature_template` c ON c.`entry` = d.`CreatureId` WHERE t.`Type` = 2 AND t.`Requirement` = \(skillID) GROUP BY t.`Id` ORDER BY t.`Id`
                """)
            trainerIDs = (t?.rows ?? []).map { ($0[0].int ?? 0, $0[1].string) }
        }
        .onChange(of: editTrainer) {
            Task {
                guard editTrainer > 0, let db = app.db else { trainerModel = nil; return }
                let m = KeyedTablesModel(specs: [Self.trainerSpec], key: editTrainer, label: "trainer \(editTrainer) (\(skill.name))")
                await m.load(db)
                trainerModel = m
            }
        }
        .confirmationDialog("Create a recipe item?", isPresented: Binding(get: { createFor != nil }, set: { if !$0 { createFor = nil } }), presenting: createFor) { spell in
            Button("Create “\(recipeName(spell))”") { Task { await createRecipeItem(spell) } }
            Button("Cancel", role: .cancel) {}
        } message: { spell in
            Text("A new item that teaches \(book.spell(spell)?.name ?? "this recipe"), copied from a stock \(skill.name.lowercased()) recipe (look, price, binding). You can edit it afterwards.")
        }
    }

    // MARK: Trainer editing

    private var trainerBar: some View {
        HStack(spacing: 10) {
            Text("EDIT A TRAINER").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            Picker("", selection: $editTrainer) {
                Text("None — just browse").tag(Int64(0))
                ForEach(trainerIDs, id: \.id) { t in Text("Trainer \(t.id)\(t.name.isEmpty ? "" : " · \(t.name)")").tag(t.id) }
            }
            .labelsHidden().fixedSize()
            .help("Shared trainer lists (trainer table): every NPC using this trainer teaches what you switch on here")
            if let tm = trainerModel {
                let n = tm.tables["trainer_spell"]?.rows.count ?? 0
                Text("teaches \(n)").font(.caption).foregroundStyle(Wow.muted)
                Spacer()
                if tm.isDirty {
                    Badge(text: "UNSAVED", color: .orange)
                    Button("Revert") { tm.revert() }.buttonStyle(WowSecondaryButtonStyle())
                    Button("Save Trainer") { Task { await tm.save(app: app); await reloadLearnLevels() } }.buttonStyle(WowButtonStyle()).disabled(tm.saving)
                }
            } else {
                Spacer()
            }
        }
        .controlSize(.small)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.25)))
    }

    private func trainerRow(_ spell: Int) -> RelatedRow? {
        guard let t = trainerModel?.tables["trainer_spell"] else { return nil }
        let c = t.schema.resolve("SpellId") ?? "SpellId"
        return t.rows.first { $0.values[c]?.int == Int64(spell) }
    }

    @ViewBuilder
    private func trainerControls(_ a: SpellBook.SkillAbility) -> some View {
        if let tm = trainerModel, let t = tm.tables["trainer_spell"] {
            let row = trainerRow(a.spell)
            HStack(spacing: 6) {
                Toggle("Teaches", isOn: Binding(get: { row != nil }, set: { on in
                    if on {
                        tm.addRow(Self.trainerSpec)
                        guard let new = tm.tables["trainer_spell"]?.rows.last else { return }
                        let spec = Self.trainerSpec
                        tm.binding(spec, new.id, t.schema.resolve("SpellId") ?? "SpellId").wrappedValue = .integer(Int64(a.spell))
                        tm.binding(spec, new.id, t.schema.resolve("ReqSkillLine") ?? "ReqSkillLine").wrappedValue = .integer(Int64(skillID))
                        let lv = learnLevel(a) ?? max(1, a.trivialLow - 15)
                        tm.binding(spec, new.id, t.schema.resolve("ReqSkillRank") ?? "ReqSkillRank").wrappedValue = .integer(Int64(lv))
                        tm.binding(spec, new.id, t.schema.resolve("MoneyCost") ?? "MoneyCost").wrappedValue = .integer(Int64(max(10, lv * lv)))
                    } else if let row {
                        tm.remove(Self.trainerSpec, row.id)
                    }
                }))
                .toggleStyle(.checkbox)
                if let row {
                    FieldControl(spec: FieldSpec("MoneyCost", "Price", .money), column: t.schema.column("MoneyCost"),
                                 value: tm.binding(Self.trainerSpec, row.id, t.schema.resolve("MoneyCost") ?? "MoneyCost"), compact: true)
                        .frame(width: 150)
                    Text("at").font(.caption).foregroundStyle(Wow.muted)
                    IntegerField(value: tm.binding(Self.trainerSpec, row.id, t.schema.resolve("ReqSkillRank") ?? "ReqSkillRank"), width: 50)
                        .help("Skill needed to learn it")
                }
            }
        }
    }

    private func reloadLearnLevels() async {
        guard let db = app.db else { return }
        var levels = learnAt
        for row in (try? await db.query("SELECT SpellId, MIN(ReqSkillRank) FROM trainer_spell WHERE ReqSkillLine = \(skillID) GROUP BY SpellId"))?.rows ?? [] {
            if let sp = row[0].int { levels[Int(sp)] = Int(row[1].int ?? 0) }
        }
        learnAt = levels
    }

    // MARK: Recipe items

    private func recipeName(_ spell: Int) -> String {
        let prefix = Self.recipeKind[skillID]?.prefix ?? "Recipe: "
        let name = book.spell(spell)?.createdItems.first.flatMap { app.names.item(Int64($0))?.name } ?? book.spell(spell)?.name ?? "Recipe"
        return prefix + name
    }

    /// Copies a stock recipe item of this profession and points it at the recipe.
    private func createRecipeItem(_ spell: Int) async {
        guard let db = app.db, let kind = Self.recipeKind[skillID], let schema = try? await db.schema("item_template") else { return }
        do {
            guard var row = try await db.fetchRows("item_template", where: "`class` = 9 AND `subclass` = \(kind.subclass) AND `spellid_2` > 0", orderBy: "`entry`", limit: 1).first else {
                app.show(.error, "No stock \(skill.name) recipe item to copy"); return
            }
            let id = try await db.nextFreeID(table: "item_template", column: "entry", minimum: Prefs.customStart(.item))
            func set(_ c: String, _ v: SQLValue) { if let k = schema.resolve(c) { row[k] = v } }
            set("entry", .integer(id))
            set("name", .text(recipeName(spell)))
            set("description", .text(""))
            set("spellid_2", .integer(Int64(spell)))
            set("RequiredSkill", .integer(Int64(skillID)))
            let lv = learnAt[spell] ?? book.abilitiesBySkill[skillID]?.first { $0.spell == spell }.map { max(1, $0.trivialLow - 15) } ?? 1
            set("RequiredSkillRank", .integer(Int64(lv)))
            if let made = book.spell(spell)?.createdItems.first, let q = app.names.item(Int64(made))?.quality { set("Quality", .integer(max(1, min(4, q)))) }
            guard let sql = SQLBuilder.insert("item_template", schema: schema, rows: [row]) else { return }
            try await db.transaction([sql])
            app.journal.add(ChangeEntry(title: "Created recipe item \(recipeName(spell)) (\(id))", kind: .item, entityID: id, sql: sql, database: db.worldName))
            recipeItems[spell] = id
            learnAt[spell] = lv
            app.names.invalidate(.item, id)
            app.show(.success, "Created \(recipeName(spell)) (item \(id))")
        } catch {
            app.show(.error, error.localizedDescription)
        }
    }

    private var recipes: some View {
        let list = abilities
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(isProfession ? "RECIPES (\(list.count))" : "ABILITIES (\(list.count))").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                Spacer()
                TextField(isProfession ? "Filter recipes or items" : "Filter", text: $query)
                    .textFieldStyle(.roundedBorder).frame(width: 240)
            }
            if isProfession {
                HStack(spacing: 14) {
                    legend(.orange, "learnable"); legend(.yellow, "skill-ups likely"); legend(.green, "rarely"); legend(.gray, "never")
                }
                .font(.caption)
            }
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(list, id: \.spell) { a in recipeRow(a) }
            }
        }
    }

    /// Skill needed to learn: trainer / recipe item value, else the client's minimum. nil when unknown
    /// (drops and quest rewards: the client only says 1).
    private func learnLevel(_ a: SpellBook.SkillAbility) -> Int? {
        if let l = learnAt[a.spell] { return l }
        return a.reqSkill > 1 || a.trivialLow <= 1 ? a.reqSkill : nil
    }
    /// For sorting
    private func learn(_ a: SpellBook.SkillAbility) -> Int { learnLevel(a) ?? a.trivialLow }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) { Circle().fill(c).frame(width: 8, height: 8); Text(t).foregroundStyle(Wow.muted) }
    }

    private func recipeRow(_ a: SpellBook.SkillAbility) -> some View {
        let s = book.spell(a.spell)!
        return HStack(alignment: .center, spacing: 10) {
            if isProfession {
                // Skill levels: learnable / yellow / green / grey
                let green = a.trivialLow > 0 && a.trivialHigh > 0 ? (a.trivialLow + a.trivialHigh) / 2 : 0
                HStack(spacing: 3) {
                    if let l = learnLevel(a) { level(l, .orange) } else {
                        Text("–").font(.caption).foregroundStyle(.orange.opacity(0.6)).frame(minWidth: 26, alignment: .leading)
                            .help("Learned from a drop or quest; the skill needed isn't in the client data")
                    }
                    if a.trivialLow > 0 { level(a.trivialLow, .yellow) }
                    if green > 0 { level(green, .green) }
                    if a.trivialHigh > 0 { level(a.trivialHigh, .gray) }
                }
                .frame(width: 128, alignment: .leading)
            }
            SpellLink(book: book, id: a.spell, iconSize: 22, itemIcon: s.createdItems.first.map(Int64.init))
                .frame(width: 250, alignment: .leading)
            if let item = s.createdItems.first {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(Wow.muted)
                    ItemLink(id: Int64(item), iconSize: 20)
                }
                .frame(width: 230, alignment: .leading)
            }
            if !s.reagents.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(s.reagents.enumerated()), id: \.offset) { _, r in
                        ReagentChip(id: Int64(r.item), count: r.count)
                    }
                }
            }
            Spacer(minLength: 0)
            if a.learnOnGetSkill == 2 { Badge(text: "AUTO", color: .green).help("Learned automatically with the skill") }
            if isProfession { trainerControls(a) }
            if let item = recipeItems[a.spell] {
                Button { app.open(.item, id: item) } label: { Image(systemName: "scroll.fill").foregroundStyle(Wow.goldSoft) }
                    .buttonStyle(.plain)
                    .help("Also learned from a recipe item (\(app.names.name(.item, item) ?? "item \(item)")) — click to open it")
            } else if isProfession && Self.recipeKind[skillID] != nil && a.learnOnGetSkill != 2 && !(book.spell(a.spell)?.createdItems.isEmpty ?? true) {
                Button { createFor = a.spell } label: { Image(systemName: "doc.badge.plus").foregroundStyle(Wow.muted) }
                    .buttonStyle(.plain)
                    .help("Create a recipe item (\(recipeName(a.spell))) that teaches this")
            }
            if !isProfession, a.classMask > 0 {
                Text(TalentClassNames.names(a.classMask)).font(.caption).foregroundStyle(Wow.muted).lineLimit(1)
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.2)))
    }

    private func level(_ v: Int, _ c: Color) -> some View {
        Text("\(v)").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(c).frame(minWidth: 26, alignment: .leading)
    }
}

/// A reagent: icon with its count, tooltip on hover, click opens the item.
private struct ReagentChip: View {
    @Environment(AppModel.self) private var app
    let id: Int64
    let count: Int
    @State private var show = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        let info = app.names.item(id)
        Button { app.open(.item, id: id) } label: {
            ItemIconView(displayID: info?.displayID ?? 0, quality: info?.quality ?? 1, size: 24)
                .overlay(alignment: .bottomTrailing) {
                    if count > 1 {
                        Text("\(count)").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .shadow(color: .black, radius: 1).padding(1)
                    }
                }
        }
        .buttonStyle(.plain)
        .onHover { inside in
            task?.cancel()
            if inside { task = Task { try? await Task.sleep(for: .milliseconds(350)); if !Task.isCancelled { show = true } } } else { show = false }
        }
        .popover(isPresented: $show, arrowEdge: .bottom) {
            if let info { ItemHoverTooltip(id: id, info: info) }
        }
    }
}

enum TalentClassNames {
    static func names(_ mask: Int) -> String {
        let all = [(1, "Warrior"), (2, "Paladin"), (4, "Hunter"), (8, "Rogue"), (16, "Priest"), (32, "Death Knight"),
                   (64, "Shaman"), (128, "Mage"), (256, "Warlock"), (1024, "Druid")]
        let n = all.filter { mask & $0.0 != 0 }.map(\.1)
        return n.count == all.count ? "All classes" : n.joined(separator: ", ")
    }
}
