import SwiftUI

/// Icon of a spell (from the client), in a bevelled slot.
struct SpellBookIcon: View {
    @Environment(AppModel.self) private var app
    let path: String
    var size: CGFloat = 36
    var dimmed = false

    var body: some View {
        WowIconSlot(image: app.icons.icon(path), symbol: "sparkles", tint: .purple, size: size)
            .saturation(dimmed ? 0 : 1)
            .opacity(dimmed ? 0.55 : 1)
    }
}

/// The in-game spell tooltip: name, rank, cost, range, cast time, cooldown, reagents and description.
struct SpellTooltipCard: View {
    @Environment(AppModel.self) private var app
    let book: SpellBook
    let spell: SpellBook.Spell
    var extraLine: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(spell.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                if !spell.rank.isEmpty { Text(spell.rank).foregroundStyle(Color(white: 0.6)) }
            }
            if let extraLine { Text(extraLine).foregroundStyle(Color(white: 0.6)) }
            let cost = book.costText(spell), range = book.rangeText(spell)
            if cost != nil || range != nil { HStack { Text(cost ?? ""); Spacer(); Text(range ?? "") } }
            HStack {
                Text(book.castText(spell))
                Spacer()
                if spell.recovery > 0 || spell.categoryRecovery > 0 {
                    Text("\(SpellBook.timeText(ms: max(spell.recovery, spell.categoryRecovery))) cooldown")
                }
            }
            if !spell.reagents.isEmpty {
                Text("Reagents: " + spell.reagents.map { r in
                    let n = app.names.item(Int64(r.item))?.name ?? "Item \(r.item)"
                    return r.count > 1 ? "\(n) (\(r.count))" : n
                }.joined(separator: ", "))
                .fixedSize(horizontal: false, vertical: true)
            }
            let text = book.describe(spell)
            if !text.isEmpty {
                Text(text).foregroundStyle(Color(red: 1, green: 0.82, blue: 0))
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.white)
        .padding(10)
        .frame(width: 320, alignment: .leading)
        .background(Color(red: 0.04, green: 0.05, blue: 0.12).opacity(0.97))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(white: 0.75).opacity(0.6), lineWidth: 1.2))
    }
}

/// Shows the spell tooltip after hovering a moment.
struct SpellHover: ViewModifier {
    let book: SpellBook
    let spellID: Int
    var extraLine: String? = nil
    @State private var show = false
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                task?.cancel()
                if inside { task = Task { try? await Task.sleep(for: .milliseconds(350)); if !Task.isCancelled { show = true } } }
                else { show = false }
            }
            .popover(isPresented: $show, arrowEdge: .trailing) {
                if let s = book.spell(spellID) { SpellTooltipCard(book: book, spell: s, extraLine: extraLine) }
            }
    }
}

extension View {
    func spellTooltip(_ book: SpellBook, _ id: Int, extra: String? = nil) -> some View { modifier(SpellHover(book: book, spellID: id, extraLine: extra)) }
}

/// Spell link: icon + name; hover for the tooltip, click to open it on the Spells page.
struct SpellLink: View {
    @Environment(AppModel.self) private var app
    let book: SpellBook
    let id: Int
    var iconSize: CGFloat = 18
    /// Show this item's icon instead (recipes look like what they make)
    var itemIcon: Int64? = nil

    var body: some View {
        Button { app.openSpell(Int64(id)) } label: {
            HStack(spacing: 5) {
                if let itemIcon, let info = app.names.item(itemIcon) {
                    ItemIconView(displayID: info.displayID, quality: info.quality, size: iconSize)
                } else {
                    SpellBookIcon(path: book.iconPath(spell: id), size: iconSize)
                }
                Text(book.spell(id)?.fullName ?? "Spell \(id)").foregroundStyle(Color(red: 0.55, green: 0.75, blue: 1)).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .spellTooltip(book, id)
    }
}

/// Waits for the client data, or explains how to get it.
struct SpellBookGate<Content: View>: View {
    @Environment(AppModel.self) private var app
    @ViewBuilder let content: (SpellBook) -> Content

    var body: some View {
        if let book = app.spellBook {
            content(book)
        } else if app.models == nil {
            ContentUnavailableView("Add your WoW client", systemImage: "folder.badge.questionmark",
                                   description: Text("Spells, talents and skills are read from your 3.3.5a client. Settings → Client Data."))
        } else {
            VStack(spacing: 10) {
                ProgressView().controlSize(.large)
                Text("Reading spells, skills and talents from the client…").font(Wow.font(13)).foregroundStyle(Wow.cream)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task { await app.ensureSpellBook() }
        }
    }
}

// MARK: - Spells page

struct SpellsView: View {
    var body: some View {
        SpellBookGate { book in SpellsBrowser(book: book) }
    }
}

private struct SpellsBrowser: View {
    @Environment(AppModel.self) private var app
    let book: SpellBook
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", classSpells = "Class", talents = "Talents", recipes = "Recipes", server = "Server Data", custom = "Custom"
        var id: String { rawValue }
    }
    @State private var query = ""
    @State private var filter: Filter = .all
    @State private var family = 0
    @State private var selected: Int?
    @State private var customSelected: Int?
    @State private var serverIDs: Set<Int> = []
    @State private var results: [Int] = []

    var body: some View {
        SplitPane(.leading, key: "spells.list", defaultWidth: 340, minWidth: 260, maxWidth: 520) {
            if filter == .custom, let id = customSelected, let cs = app.clientPatch.project.spells?.first(where: { $0.id == id }) {
                CustomSpellEditor(book: book, spell: cs).id(id)
            } else if filter != .custom, let id = selected, book.spell(id) != nil {
                SpellDetailView(book: book, spellID: id).id(id)
            } else if filter == .custom {
                ContentUnavailableView("Your custom spells", systemImage: "sparkles",
                                       description: Text("Open any spell and use Make Custom Copy to start one: it becomes a new spell with its own ID, sent to the server and the client patch."))
            } else {
                ContentUnavailableView("Choose a spell", systemImage: "wand.and.stars",
                                       description: Text("\(book.sortedIDs.count.formatted()) spells from your client. Search by name or ID."))
            }
        } side: {
            list
        }
        .task {
            if let f = app.spellFocus { selected = Int(f); query = String(f); app.spellFocus = nil }
            serverIDs = await Self.loadServerIDs(app)
            refresh()
        }
        .onChange(of: app.spellFocus) {
            if let f = app.spellFocus { selected = Int(f); query = String(f); app.spellFocus = nil; refresh() }
        }
        .onChange(of: app.customSpellFocus) {
            if let c = app.customSpellFocus { filter = .custom; customSelected = c; app.customSpellFocus = nil }
        }
    }

    private var list: some View {
        VStack(spacing: 8) {
            TextField("Search spells by name or ID", text: $query)
                .textFieldStyle(.roundedBorder)
                .onChange(of: query) { refresh() }
            Picker("", selection: $filter) { ForEach(Filter.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
                .onChange(of: filter) { refresh() }
            if filter == .classSpells || filter == .talents {
                Picker("Class", selection: $family) {
                    Text("Any class").tag(0)
                    ForEach(SpellBook.families.sorted { $0.value < $1.value }, id: \.key) { Text($0.value).tag($0.key) }
                }
                .onChange(of: family) { refresh() }
            }
            HStack {
                Text("\(results.count == 1000 ? "1,000+" : results.count.formatted()) spells").font(.caption).foregroundStyle(Wow.muted)
                Spacer()
            }
            ScrollView {
                if filter == .custom {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(app.clientPatch.project.spells ?? []) { cs in
                            Button { customSelected = cs.id } label: {
                                HStack(spacing: 8) {
                                    SpellBookIcon(path: book.iconPath(spell: cs.baseID), size: 26)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(cs.name).foregroundStyle(customSelected == cs.id ? Wow.gold : Wow.cream).lineLimit(1)
                                        Text("#\(cs.id) · from \(book.spell(cs.baseID)?.name ?? "spell \(cs.baseID)")").font(.caption).foregroundStyle(Wow.muted)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 3).padding(.horizontal, 6)
                                .background(RoundedRectangle(cornerRadius: 4).fill(customSelected == cs.id ? Wow.red.opacity(0.35) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(results, id: \.self) { id in row(id) }
                    }
                }
            }
        }
        .padding(10)
    }

    private func row(_ id: Int) -> some View {
        let s = book.spell(id)!
        return Button { selected = id } label: {
            HStack(spacing: 8) {
                SpellBookIcon(path: book.iconPath(icon: s.iconID), size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.name).foregroundStyle(selected == id ? Wow.gold : Wow.cream).lineLimit(1)
                    Text([s.rank, "#\(id)"].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(Wow.muted)
                }
                Spacer()
                if serverIDs.contains(id) {
                    Image(systemName: "server.rack").font(.caption2).foregroundStyle(Wow.goldDim).help("Has server-side data")
                }
            }
            .padding(.vertical, 3).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 4).fill(selected == id ? Wow.red.opacity(0.35) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func refresh() {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var ids: [Int]
        if let n = Int(q) {
            ids = book.sortedIDs.filter { String($0).hasPrefix(String(n)) }
            ids.sort { ($0 == n ? 0 : 1, $0) < ($1 == n ? 0 : 1, $1) }
        } else if q.isEmpty {
            ids = book.sortedIDs
        } else {
            let words = q.split(separator: " ")
            ids = book.sortedIDs.filter { id in let n = book.spell(id)!.name.lowercased(); return words.allSatisfy { n.contains($0) } }
        }
        switch filter {
        case .all: break
        case .classSpells:
            ids = ids.filter { id in
                guard let sk = book.skillsBySpell[id] else { return false }
                return sk.contains { book.skills[$0]?.category == 7 } && (family == 0 || book.spell(id)?.family == family)
            }
        case .talents:
            ids = ids.filter { book.talentBySpell[$0] != nil && (family == 0 || book.spell($0)?.family == family) }
        case .recipes:
            ids = ids.filter { id in
                (book.skillsBySpell[id]?.contains { [9, 11].contains(book.skills[$0]?.category ?? 0) } ?? false) && !(book.spell(id)?.createdItems.isEmpty ?? true)
            }
        case .server: ids = ids.filter { serverIDs.contains($0) }
        case .custom: break
        }
        results = Array(ids.prefix(1000))
        if selected == nil { selected = results.first }
    }

    /// Spells that have rows in any of the server tables.
    static func loadServerIDs(_ app: AppModel) async -> Set<Int> {
        guard let db = app.db else { return [] }
        var out = Set<Int>()
        for spec in SpellDetailView.serverTables {
            if let r = try? await db.query("SELECT DISTINCT ABS(\(SQL.ident(spec.key))) FROM \(SQL.ident(spec.table))") {
                for row in r.rows { if let v = row[0].int { out.insert(Int(v)) } }
            }
        }
        return out
    }
}

// MARK: - Spell detail

struct SpellDetailView: View {
    @Environment(AppModel.self) private var app
    let book: SpellBook
    let spellID: Int
    @State private var server: KeyedTablesModel?
    @State private var usage = Usage()

    struct Usage {
        var trainers: [(id: Int64, name: String, cost: Int64, level: Int64)] = []
        var items: [Int64] = []
        var creatures: [(id: Int64, name: String)] = []
        var quests: [(id: Int64, name: String)] = []
        var ranks: [Int] = []
        var loaded = false
    }

    static let serverTables: [KeyedTableSpec] = [
        KeyedTableSpec(table: "spell_proc", key: "SpellId", title: "Proc Rules",
                       help: "When an aura triggers: proc flags, chance, procs per minute, cooldown and charges. Overrides the client's proc data.",
                       reload: "reload spell_proc"),
        KeyedTableSpec(table: "spell_bonus_data", key: "entry", title: "Spell Power Scaling",
                       help: "How much spell power / attack power adds to direct damage and to damage over time (coefficients).",
                       reload: "reload spell_bonus_data"),
        KeyedTableSpec(table: "spell_linked_spell", key: "spell_trigger", title: "Linked Spells",
                       help: "Cast or remove another spell when this one is cast (type 0), hits (1) or its aura is applied / removed (2). A negative effect removes that aura.",
                       reload: "reload spell_linked_spell", kinds: ["spell_effect": .dbc(.spell)]),
        KeyedTableSpec(table: "spell_cooldown_overrides", key: "Id", title: "Cooldown Override",
                       help: "Replaces the client's cooldown, category cooldown and global cooldown (milliseconds)."),
        KeyedTableSpec(table: "spell_custom_attr", key: "spell_id", title: "Custom Attributes",
                       help: "Server-only behaviour flags (e.g. ignore armor, cone targeting, no initial threat)."),
        KeyedTableSpec(table: "spell_threat", key: "entry", title: "Threat",
                       help: "Extra threat: a flat amount, a multiplier and a share of attack power.", reload: "reload spell_threats"),
        KeyedTableSpec(table: "spell_area", key: "spell", title: "Area Auras",
                       help: "Auras applied automatically in an area, optionally depending on quests, race and gender (e.g. phasing).",
                       reload: "reload spell_area", kinds: ["area": .dbc(.area), "quest_start": .reference(.quest), "quest_end": .reference(.quest), "aura_spell": .dbc(.spell)]),
        KeyedTableSpec(table: "spell_required", key: "spell_id", title: "Required Spell",
                       help: "A spell the player must know before a trainer offers this one.", reload: "reload spell_required",
                       kinds: ["req_spell": .dbc(.spell)]),
        KeyedTableSpec(table: "spell_script_names", key: "spell_id", title: "Script",
                       help: "C++ spell script bound to this spell (core or module). Negative IDs apply to all ranks."),
        KeyedTableSpec(table: "skill_discovery_template", key: "spellId", title: "Discovery",
                       help: "This recipe can be discovered (learned at random) when crafting the required spell at the given skill.",
                       reload: "reload skill_discovery_template", kinds: ["reqspell": .dbc(.spell)]),
        KeyedTableSpec(table: "skill_extra_item_template", key: "spellId", title: "Extra Items (Specialization)",
                       help: "Chance for specialists to create additional items.", reload: "reload skill_extra_item_template",
                       kinds: ["requiredspecialization": .dbc(.spell)]),
        KeyedTableSpec(table: "skill_perfect_item_template", key: "spellId", title: "Perfect Item (Specialization)",
                       help: "Chance for specialists to create a better item instead.", reload: "reload skill_perfect_item_template",
                       kinds: ["requiredspecialization": .dbc(.spell), "perfectitemtype": .reference(.item)]),
    ]

    var body: some View {
        let s = book.spell(spellID)!
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(s)
                HStack(alignment: .top, spacing: 16) {
                    SpellTooltipCard(book: book, spell: s)
                    facts(s)
                }
                effects(s)
                usageSection(s)
                if let server { KeyedTablesEditor(model: server) }
            }
            .padding(18)
        }
        .task {
            for r in s.reagents { _ = app.names.item(Int64(r.item)) }
            for i in s.createdItems { _ = app.names.item(Int64(i)) }
            guard let db = app.db else { return }
            let m = KeyedTablesModel(specs: Self.serverTables, key: Int64(spellID), label: "spell \(s.fullName) (\(spellID))")
            server = m
            await m.load(db)
            usage = await Self.loadUsage(db, spellID)
        }
    }

    private func header(_ s: SpellBook.Spell) -> some View {
        HStack(spacing: 12) {
            SpellBookIcon(path: book.iconPath(icon: s.iconID), size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(s.name).font(Wow.font(22)).foregroundStyle(Wow.gold)
                HStack(spacing: 8) {
                    if !s.rank.isEmpty { Text(s.rank) }
                    Text("Spell \(String(spellID))").monospacedDigit()
                    if let t = book.talentBySpell[spellID], let tab = book.talentTabs.first(where: { $0.id == t.tab }) {
                        Badge(text: "TALENT · \(tab.name.uppercased())", color: .orange)
                    }
                }
                .font(.callout).foregroundStyle(Wow.muted)
            }
            Spacer()
            Button { Task { await makeCustomCopy() } } label: { Label("Make Custom Copy", systemImage: "plus.square.on.square") }
                .buttonStyle(WowSecondaryButtonStyle())
                .help("A new spell with its own ID, based on this one — edit its values, then it goes to the server and your client patch")
            Link(destination: URL(string: "https://www.wowhead.com/wotlk/spell=\(spellID)")!) {
                Label("Wowhead", systemImage: "arrow.up.right.square")
            }
        }
    }

    private func facts(_ s: SpellBook.Spell) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            fact("School", SpellBook.schoolText(s.schoolMask))
            if let f = SpellBook.families[s.family] { fact("Class", f) }
            if s.spellLevel > 0 { fact("Level", s.maxLevel > s.spellLevel ? "\(s.spellLevel)–\(s.maxLevel)" : "\(s.spellLevel)") }
            let d = book.durationMS(s)
            if d != 0 { fact("Duration", d < 0 ? "Until cancelled" : SpellBook.timeText(ms: d)) }
            if s.procChance > 0 && s.procChance < 101 { fact("Proc chance", "\(s.procChance)%") }
            if s.procCharges > 0 { fact("Charges", "\(s.procCharges)") }
            if s.stackAmount > 1 { fact("Stacks", "\(s.stackAmount)") }
            if s.maxTargets > 0 { fact("Max targets", "\(s.maxTargets)") }
            let skills = (book.skillsBySpell[spellID] ?? []).compactMap { book.skills[$0]?.name }.filter { !$0.isEmpty }
            if !skills.isEmpty { fact("Skill", Array(Set(skills)).sorted().joined(separator: ", ")) }
            if !s.createdItems.isEmpty {
                HStack(alignment: .top) {
                    Text("Creates").foregroundStyle(Wow.muted).frame(width: 90, alignment: .leading)
                    VStack(alignment: .leading) { ForEach(s.createdItems, id: \.self) { ItemLink(id: Int64($0)) } }
                }
            }
            if !s.reagents.isEmpty {
                HStack(alignment: .top) {
                    Text("Reagents").foregroundStyle(Wow.muted).frame(width: 90, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(s.reagents.enumerated()), id: \.offset) { _, r in
                            HStack(spacing: 4) { ItemLink(id: Int64(r.item), iconSize: 18); Text("× \(r.count)").foregroundStyle(Wow.muted) }
                        }
                    }
                }
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).foregroundStyle(Wow.muted).frame(width: 90, alignment: .leading)
            Text(v).foregroundStyle(Wow.cream).textSelection(.enabled)
        }
    }

    private func effects(_ s: SpellBook.Spell) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("EFFECTS").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            ForEach(Array(s.effects.enumerated()), id: \.offset) { i, e in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("\(i + 1)").font(.caption.weight(.bold)).foregroundStyle(.black)
                            .frame(width: 18, height: 18).background(Circle().fill(Wow.goldSoft))
                        Text(SpellBook.effectNames[e.type] ?? "Effect \(e.type)").foregroundStyle(Wow.cream)
                        if e.type == 6 || e.type == 27 || e.type == 35 || e.type >= 119 && e.type <= 143 && e.aura > 0 {
                            Text("· " + (SpellBook.auraNames[e.aura] ?? "Aura \(e.aura)")).foregroundStyle(Wow.goldSoft)
                        }
                    }
                    let parts = effectDetails(e)
                    if !parts.isEmpty {
                        Text(parts.joined(separator: "  ·  ")).font(.caption).foregroundStyle(Wow.muted).padding(.leading, 24)
                    }
                    if e.triggerSpell > 0 {
                        HStack(spacing: 4) { Text("Triggers").font(.caption).foregroundStyle(Wow.muted); SpellLink(book: book, id: e.triggerSpell, iconSize: 16) }
                            .padding(.leading, 24)
                    }
                    if e.itemType > 0 && (e.type == 24 || e.type == 157) {
                        HStack(spacing: 4) { Text("Creates").font(.caption).foregroundStyle(Wow.muted); ItemLink(id: Int64(e.itemType), iconSize: 16) }
                            .padding(.leading, 24)
                    }
                }
            }
        }
    }

    private func effectDetails(_ e: SpellBook.Effect) -> [String] {
        var p: [String] = []
        if e.basePoints != 0 || e.dieSides > 1 { p.append("Value \(e.basePoints + 1 == e.basePoints + max(e.dieSides, 1) ? "\(e.basePoints + 1)" : "\(e.basePoints + 1)…\(e.basePoints + e.dieSides)")") }
        if e.amplitude > 0 { p.append("every \(SpellBook.timeText(ms: e.amplitude))") }
        if e.targetA > 0 { p.append("Target: \(SpellBook.targetNames[e.targetA] ?? "#\(e.targetA)")") }
        if let r = book.radii[e.radiusIndex], r > 0 { p.append("Radius \(r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)) yd") }
        if e.chainTargets > 1 { p.append("Chains to \(e.chainTargets)") }
        if e.misc != 0 { p.append("Misc \(e.misc)") }
        if e.pointsPerCombo != 0 { p.append(String(format: "+%.0f per combo point", e.pointsPerCombo)) }
        return p
    }

    @ViewBuilder
    private func usageSection(_ s: SpellBook.Spell) -> some View {
        if usage.loaded && (!usage.trainers.isEmpty || !usage.items.isEmpty || !usage.creatures.isEmpty || !usage.quests.isEmpty || usage.ranks.count > 1) {
            VStack(alignment: .leading, spacing: 8) {
                Text("WHERE IT'S USED").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                if usage.ranks.count > 1 {
                    group("Ranks") {
                        FlowLayout(spacing: 10) { ForEach(usage.ranks, id: \.self) { SpellLink(book: book, id: $0, iconSize: 16) } }
                    }
                }
                if !usage.trainers.isEmpty {
                    group("Taught by \(usage.trainers.count) trainer\(usage.trainers.count == 1 ? "" : "s")") {
                        FlowLayout(spacing: 10) {
                            ForEach(usage.trainers.prefix(30), id: \.id) { t in
                                Button { app.open(.creature, id: t.id) } label: {
                                    Text(t.name).foregroundStyle(Color(red: 0.55, green: 0.75, blue: 1))
                                }
                                .buttonStyle(.plain)
                                .help("Level \(t.level) · costs \(t.cost / 10000)g \((t.cost / 100) % 100)s \(t.cost % 100)c")
                            }
                        }
                    }
                }
                if !usage.items.isEmpty {
                    group("Items") { FlowLayout(spacing: 10) { ForEach(usage.items, id: \.self) { ItemLink(id: $0, iconSize: 16) } } }
                }
                if !usage.creatures.isEmpty {
                    group("Cast by creatures") {
                        FlowLayout(spacing: 10) {
                            ForEach(usage.creatures.prefix(30), id: \.id) { c in
                                Button { app.open(.creature, id: c.id) } label: { Text(c.name).foregroundStyle(Color(red: 0.55, green: 0.75, blue: 1)) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
                if !usage.quests.isEmpty {
                    group("Quest reward") {
                        FlowLayout(spacing: 10) {
                            ForEach(usage.quests, id: \.id) { q in
                                Button { app.open(.quest, id: q.id) } label: { Text(q.name).foregroundStyle(Color(red: 1, green: 0.82, blue: 0)) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.semibold)).foregroundStyle(Wow.cream)
            c()
        }
    }

    private func makeCustomCopy() async {
        guard let chain = app.client, let base = book.spell(spellID) else { return }
        var id = app.clientPatch.maxSpellID(chain: chain)
        if let m = try? await app.db?.query("SELECT COALESCE(MAX(`ID`), 0) FROM `spell_dbc`").rows.first?[0].int { id = max(id, Int(m)) }
        let cs = CustomSpell(id: id + 1, baseID: spellID, name: base.name + " (custom)", rank: base.rank,
                             description: base.description, tooltip: base.tooltip)
        app.clientPatch.project.spells = (app.clientPatch.project.spells ?? []) + [cs]
        app.clientPatch.save()
        app.customSpellFocus = cs.id
    }

    static func loadUsage(_ db: WorldDatabase, _ id: Int) async -> Usage {
        var u = Usage()
        func rows(_ sql: String) async -> [[SQLValue]] { (try? await db.query(sql).rows) ?? [] }
        for r in await rows("""
            SELECT c.entry, c.name, ts.MoneyCost, ts.ReqLevel FROM trainer_spell ts
            JOIN creature_default_trainer d ON d.TrainerId = ts.TrainerId JOIN creature_template c ON c.entry = d.CreatureId
            WHERE ts.SpellId = \(id) ORDER BY c.name LIMIT 200
            """) { u.trainers.append((r[0].int ?? 0, r[1].string, r[2].int ?? 0, r[3].int ?? 0)) }
        for r in await rows("""
            SELECT c.entry, c.name, t.MoneyCost, t.ReqLevel FROM npc_trainer t JOIN creature_template c ON c.entry = t.ID
            WHERE t.SpellID = \(id) ORDER BY c.name LIMIT 200
            """) where !u.trainers.contains(where: { $0.id == r[0].int }) { u.trainers.append((r[0].int ?? 0, r[1].string, r[2].int ?? 0, r[3].int ?? 0)) }
        u.items = await rows("SELECT entry FROM item_template WHERE \((1...5).map { "spellid_\($0) = \(id)" }.joined(separator: " OR ")) LIMIT 40").compactMap { $0[0].int }
        for r in await rows("SELECT c.entry, c.name FROM creature_template_spell s JOIN creature_template c ON c.entry = s.CreatureID WHERE s.Spell = \(id) LIMIT 60") {
            u.creatures.append((r[0].int ?? 0, r[1].string))
        }
        for r in await rows("SELECT ID, LogTitle FROM quest_template WHERE RewardSpell = \(id) OR RewardDisplaySpell = \(id) LIMIT 30") {
            u.quests.append((r[0].int ?? 0, r[1].string))
        }
        let first = await rows("SELECT first_spell_id FROM spell_ranks WHERE spell_id = \(id) LIMIT 1").first?[0].int
        if let first {
            u.ranks = await rows("SELECT spell_id FROM spell_ranks WHERE first_spell_id = \(first) ORDER BY `rank`").compactMap { $0[0].int.map(Int.init) }
        }
        u.loaded = true
        return u
    }
}
