import SwiftUI

/// Mounts and companion pets: a wizard that makes the creature, the spell and the item together.
struct MountsView: View {
    @Environment(AppModel.self) private var app
    @State private var selected: Int?
    @State private var creating = true

    var body: some View {
        let mounts = app.clientPatch.project.mounts ?? []
        SplitPane(.leading, key: "mounts.list", defaultWidth: 280, minWidth: 220, maxWidth: 400) {
            if !creating, let m = mounts.first(where: { $0.id == selected }) { MountSummary(mount: m).id(m.id) }
            else { MountWizard { m in selected = m.spellID; creating = false } }
        } side: {
            VStack(alignment: .leading, spacing: 8) {
                Text("Mounts & Pets").font(Wow.font(18)).foregroundStyle(Wow.gold)
                Button { creating = true; selected = nil } label: { Label("New Mount or Pet", systemImage: "plus") }
                    .buttonStyle(WowSecondaryButtonStyle())
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(mounts) { m in
                            Button { selected = m.id; creating = false } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(m.name).foregroundStyle(selected == m.id && !creating ? Wow.gold : Wow.cream).lineLimit(1)
                                    Text("\(m.kind.title) · spell \(m.spellID)").font(.caption).foregroundStyle(Wow.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).padding(5)
                                .background(RoundedRectangle(cornerRadius: 4).fill(selected == m.id && !creating ? Wow.red.opacity(0.35) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if mounts.isEmpty { Text("Nothing made yet.").font(.callout).foregroundStyle(Wow.muted) }
                Spacer(minLength: 0)
            }
            .padding(10)
        }
    }
}

private struct MountSummary: View {
    @Environment(AppModel.self) private var app
    let mount: CustomMount
    @State private var preview: NSImage?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(mount.name).font(Wow.font(24)).foregroundStyle(Wow.gold)
                Text(mount.kind.title).foregroundStyle(Wow.muted)
                HStack(alignment: .top, spacing: 24) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow { Text("Item").foregroundStyle(Wow.muted); ItemLink(id: mount.itemID) }
                        GridRow { Text("Spell").foregroundStyle(Wow.muted); Button("\(mount.spellID)") { app.spellFocus = Int64(mount.spellID); app.section = .spells }.buttonStyle(.borderless) }
                        GridRow { Text("Creature").foregroundStyle(Wow.muted); EntityLink(kind: .creature, id: mount.creatureID) }
                        GridRow { Text("Look").foregroundStyle(Wow.muted); Text("Display \(mount.displayID)").foregroundStyle(Wow.cream) }
                    }
                    Spacer()
                    MountPreview(displayID: mount.displayID, looks: [])
                }
                Text("Players learn it by using the item. They need the client patch (rebuild it under Client Patch) — without it the spell is unknown to the game. The server needs a restart for the new spell.")
                    .font(.callout).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
    }
}

/// 3D picture of a creature display, built with the patch's creature looks in memory.
struct MountPreview: View {
    @Environment(AppModel.self) private var app
    let displayID: Int
    let looks: [CreatureLook]
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().interpolation(.high) }
            else { RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.3)).overlay { if failed { Text("No preview").foregroundStyle(Wow.muted) } else { ProgressView() } } }
        }
        .frame(width: 300, height: 300)
        .background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.3)))
        .task(id: [displayID] + looks.map(\.hashValue)) { await render() }
    }

    private func render() async {
        guard let chain = app.client else { failed = true; return }
        image = nil; failed = false
        var overlay: [String: Data] = [:]
        let all = (app.clientPatch.project.creatureLooks ?? []).filter { l in !looks.contains { $0.displayID == l.displayID } } + looks
        if let c = app.clientPatch.creatureDisplayTable(chain: chain, looks: all) {
            overlay["DBFilesClient\\CreatureDisplayInfo.dbc"] = c.table.data()
            for f in c.files { overlay[f.name] = f.data }
        }
        let lib = ModelLibrary(chain: overlay.isEmpty ? chain : chain.withOverlay(overlay))
        let id = Int64(displayID)
        let mesh = await Task.detached { try? lib.mesh(kind: .creature, displayID: id) }.value
        if let mesh, let img = ModelScene.snapshot(mesh, size: CGSize(width: 600, height: 600)) { image = img } else { failed = true }
    }
}

struct MountWizardTemplate: Identifiable, Hashable { let item: Int64; let itemName: String; let spell: Int; let display: Int64; let flying: Bool; let pet: Bool; var id: Int64 { item } }

private struct MountWizard: View {
    @Environment(AppModel.self) private var app
    let done: (CustomMount) -> Void

    typealias Template = MountWizardTemplate
    @State private var templates: [Template] = []
    @State private var kind: CustomMount.Kind = .ground
    @State private var template: Template?
    @State private var query = ""
    @State private var name = ""
    @State private var itemName = ""
    @State private var speed = 100
    @State private var quality = 3
    @State private var gold = 10
    @State private var riding = 75
    /// Creature display the new creature uses (template's, another one, or a new recoloured look)
    @State private var baseDisplay = 0
    @State private var look: CreatureLook?
    @State private var originals: [Int: CGImage] = [:]
    @State private var recoloring: Int?
    @State private var pickDisplay = false
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("New Mount or Pet").font(Wow.font(24)).foregroundStyle(Wow.gold)
                Picker("", selection: $kind) { ForEach(CustomMount.Kind.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 420)
                    .onChange(of: kind) { template = nil; speed = kind == .flying ? 280 : 100; riding = kind == .flying ? 225 : (kind == .pet ? 0 : 75) }
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 16) {
                        step("1", "Start from") { templatePicker }
                        if let t = template {
                            step("2", "Name") {
                                Grid(alignment: .leading, verticalSpacing: 6) {
                                    GridRow { Text("Spell / creature").foregroundStyle(Wow.muted); TextField("Crimson Stallion", text: $name).textFieldStyle(.roundedBorder).frame(width: 260) }
                                    GridRow { Text("Item").foregroundStyle(Wow.muted); TextField(kind == .pet ? "Crimson Kitten Carrier" : "Reins of the Crimson Stallion", text: $itemName).textFieldStyle(.roundedBorder).frame(width: 260) }
                                }
                            }
                            step("3", "Look") { lookSection(t) }
                            step("4", "Item") {
                                FlowLayout(spacing: 14, lineSpacing: 8) {
                                    if kind != .pet {
                                        Picker("Speed", selection: $speed) {
                                            ForEach(kind == .flying ? [150, 280, 310] : [60, 100], id: \.self) { Text("+\($0) %").tag($0) }
                                        }.fixedSize()
                                        Picker("Riding skill", selection: $riding) {
                                            ForEach([0, 75, 150, 225, 300], id: \.self) { Text($0 == 0 ? "None" : "\($0)").tag($0) }
                                        }.fixedSize()
                                    }
                                    Picker("Quality", selection: $quality) {
                                        ForEach(1...5, id: \.self) { q in Text(GameEnums.itemQuality.name(for: Int64(q)) ?? "\(q)").tag(q) }
                                    }.fixedSize()
                                    HStack(spacing: 4) { Text("Price"); TextField("", value: $gold, format: .number).textFieldStyle(.roundedBorder).frame(width: 70); Text("gold").foregroundStyle(Wow.muted) }
                                }
                            }
                            HStack {
                                Button { Task { await create(t) } } label: { Label("Create \(kind.title)", systemImage: "sparkles") }
                                    .buttonStyle(WowButtonStyle()).disabled(busy || name.isEmpty || app.client == nil)
                                if busy { ProgressView().controlSize(.small) }
                            }
                            Text("Makes a creature, a spell (server and client patch) and an item that teaches it. Rebuild the client patch afterwards and restart the server.")
                                .font(.caption).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if template != nil, baseDisplay > 0 {
                        VStack(spacing: 6) {
                            MountPreview(displayID: look?.displayID ?? baseDisplay, looks: look.map { [$0] } ?? [])
                            Text(look == nil ? "Display \(baseDisplay)" : "New look \(look!.displayID) (from \(baseDisplay))").font(.caption).foregroundStyle(Wow.muted)
                        }
                    }
                }
            }
            .padding(20)
        }
        .task { await loadTemplates() }
        .sheet(isPresented: $pickDisplay) {
            DisplayPicker(catalog: .creature, current: Int64(baseDisplay)) { d in baseDisplay = Int(d); look = nil; Task { await loadOriginals() } }
        }
        .sheet(item: Binding(get: { recoloring.map { Slot(field: $0) } }, set: { recoloring = $0?.field })) { s in
            RecolorSheet(original: originals[s.field]) { img in
                guard let file = app.clientPatch.store(img, name: "creature\(UUID().uuidString.prefix(8))_\(s.field)") else { return }
                var l = look ?? CreatureLook(displayID: nextDisplayID(), baseDisplayID: baseDisplay, label: name.isEmpty ? "New look" : name)
                l.textures[String(s.field)] = file
                look = l
            }
        }
    }

    private struct Slot: Identifiable { let field: Int; var id: Int { field } }

    private func step<C: View>(_ n: String, _ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(n).font(.caption.weight(.bold)).foregroundStyle(.black).frame(width: 20, height: 20).background(Circle().fill(Wow.goldSoft))
                Text(title.uppercased()).font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            }
            c().padding(.leading, 28)
        }
    }

    private var templatePicker: some View {
        let list = templates.filter { t in
            (kind == .pet ? t.pet : !t.pet && t.flying == (kind == .flying)) && (query.isEmpty || t.itemName.localizedCaseInsensitiveContains(query))
        }
        return VStack(alignment: .leading, spacing: 6) {
            TextField("Search \(kind == .pet ? "pets" : "mounts")", text: $query).textFieldStyle(.roundedBorder).frame(width: 300)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(list) { t in
                        Button { choose(t) } label: {
                            HStack(spacing: 8) {
                                ItemIconView(displayID: t.display, size: 24)
                                Text(t.itemName).foregroundStyle(template == t ? Wow.gold : Wow.cream).lineLimit(1)
                                Spacer()
                            }
                            .padding(3)
                            .background(RoundedRectangle(cornerRadius: 4).fill(template == t ? Wow.red.opacity(0.35) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(width: 360, height: 180)
            .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.25)))
        }
    }

    @ViewBuilder private func lookSection(_ t: Template) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Other Creature Look…") { pickDisplay = true }.buttonStyle(WowSecondaryButtonStyle()).disabled(app.models == nil)
                if look != nil { Button("Undo Recolor") { look = nil }.buttonStyle(WowSecondaryButtonStyle()) }
            }
            .controlSize(.small)
            let slots = originals.keys.sorted()
            if slots.isEmpty { Text("This look has no skins to recolor.").font(.caption).foregroundStyle(Wow.muted) }
            HStack(spacing: 10) {
                ForEach(slots, id: \.self) { f in
                    VStack(spacing: 4) {
                        let changed = look?.textures[String(f)].flatMap { app.clientPatch.image($0) }
                        Group {
                            if let changed { Image(nsImage: changed).resizable() }
                            else if let o = originals[f] { Image(decorative: o, scale: 1).resizable() }
                        }
                        .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 4))
                        Button("Recolor…") { recoloring = f }.buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                    }
                }
            }
        }
    }

    private func nextDisplayID() -> Int {
        guard let chain = app.client else { return 0 }
        return app.clientPatch.maxCreatureDisplayID(chain: chain) + 1
    }

    private func choose(_ t: Template) {
        template = t
        let base = t.itemName.replacingOccurrences(of: "Reins of the ", with: "").replacingOccurrences(of: "Reins of ", with: "")
        if name.isEmpty || templates.contains(where: { $0.itemName.contains(name) }) { name = "Custom " + base }
        itemName = kind == .pet ? name : "Reins of the \(name)"
        look = nil
        Task { await loadBaseDisplay(t); await loadOriginals() }
    }

    private func loadTemplates() async {
        guard let db = app.db else { return }
        await app.ensureSpellBook()
        let rows = (try? await db.query("""
            SELECT `entry`, `name`, `spellid_2`, `displayid` FROM `item_template` WHERE `class` = 15 AND `subclass` IN (2, 5) AND `spellid_1` = 55884 AND `spelltrigger_2` = 6 ORDER BY `name`
            """))?.rows ?? []
        let book = app.spellBook
        var seen = Set<String>()
        templates = rows.compactMap { r in
            guard seen.insert(r[1].string).inserted else { return nil }
            let spell = Int(r[2].int ?? 0)
            guard let s = book?.spell(spell) else { return nil }
            let pet = s.effects.contains { $0.type == 28 }
            let mount = s.effects.contains { $0.type == 6 && $0.aura == 78 }
            guard pet || mount else { return nil }
            return MountWizardTemplate(item: r[0].int ?? 0, itemName: r[1].string, spell: spell, display: r[3].int ?? 0,
                            flying: s.effects.contains { $0.aura == 207 }, pet: pet)
        }
    }

    /// The creature the template spell uses, and its display.
    private func loadBaseDisplay(_ t: Template) async {
        guard let db = app.db, let s = app.spellBook?.spell(t.spell), let creature = s.effects.first(where: { $0.aura == 78 || $0.type == 28 })?.misc else { return }
        let r = try? await db.query("SELECT `CreatureDisplayID` FROM `creature_template_model` WHERE `CreatureID` = \(creature) ORDER BY `Idx` LIMIT 1")
        baseDisplay = Int(r?.rows.first?[0].int ?? 0)
    }

    private func loadOriginals() async {
        guard let chain = app.client, let info = ClientPatch.creatureModelFolder(displayID: baseDisplay, chain: chain) else { originals = [:]; return }
        var o: [Int: CGImage] = [:]
        for (i, n) in info.textures.enumerated() where !n.isEmpty {
            if let d = chain.read(info.folder + n + ".blp"), let img = BLPImage.decode(d) { o[6 + i] = img }
        }
        originals = o
    }

    // MARK: Create

    private func create(_ t: Template) async {
        busy = true; defer { busy = false }
        do {
            let r = try await MountMaker.make(app: app, template: t, kind: kind, name: name, itemName: itemName, speed: speed, quality: quality,
                                              gold: gold, riding: riding, baseDisplay: baseDisplay, look: look)
            look = r.look
            app.show(.success, "Created \(name) — item \(r.mount.itemID). Rebuild the client patch and restart the server.")
            done(r.mount)
        } catch { app.show(.error, error.localizedDescription) }
    }
}

@MainActor
enum MountMaker {
    static func make(app: AppModel, template t: MountWizardTemplate, kind: CustomMount.Kind, name: String, itemName: String, speed: Int, quality: Int,
                     gold: Int, riding: Int, baseDisplay: Int, look: CreatureLook?) async throws -> (mount: CustomMount, look: CreatureLook?) {
        var look = look
        guard let db = app.db, let chain = app.client, let book = app.spellBook, let base = book.spell(t.spell),
              let creatureBase = base.effects.first(where: { $0.aura == 78 || $0.type == 28 })?.misc,
              let ct = try? await db.schema("creature_template"), let it = try? await db.schema("item_template"),
              let sd = try? await db.schema("spell_dbc") else { throw MPQArchive.Failure(message: "Needs the database, your client and the spell data") }
        let patch = app.clientPatch
        do {
            var sql: [String] = []
            // Creature
            let creatureID = try await db.nextFreeID(table: "creature_template", column: "entry", minimum: Prefs.customStart(.creature))
            guard var crow = try await db.fetchRows("creature_template", where: "`entry` = \(creatureBase)").first else { throw MPQArchive.Failure(message: "Creature \(creatureBase) not found") }
            crow[ct.resolve("entry") ?? "entry"] = .integer(creatureID)
            crow[ct.resolve("name") ?? "name"] = .text(name)
            sql.append(SQLBuilder.insert("creature_template", schema: ct, rows: [crow])!)
            // Look
            var display = baseDisplay
            if var l = look {
                l.label = name
                display = l.displayID
                if let built = patch.creatureDisplayTable(chain: chain, looks: [l]), let rec = built.table.record(id: UInt32(l.displayID)),
                   let cs = try? await db.schema("creaturedisplayinfo_dbc") {
                    sql.append("DELETE FROM `creaturedisplayinfo_dbc` WHERE `ID` = \(l.displayID);")
                    if let ins = SQLBuilder.insert("creaturedisplayinfo_dbc", schema: cs, rows: [built.table.serverRow(rec, schema: cs)]) { sql.append(ins) }
                }
                if let ms = try? await db.schema("creature_model_info"), var mrow = try await db.fetchRows("creature_model_info", where: "`DisplayID` = \(baseDisplay)").first {
                    mrow[ms.resolve("DisplayID") ?? "DisplayID"] = .integer(Int64(l.displayID))
                    mrow[ms.resolve("DisplayID_Other_Gender") ?? "DisplayID_Other_Gender"] = .integer(0)
                    sql.append("DELETE FROM `creature_model_info` WHERE `DisplayID` = \(l.displayID);")
                    sql.append(SQLBuilder.insert("creature_model_info", schema: ms, rows: [mrow])!)
                }
                look = l
            }
            if let ms = try? await db.schema("creature_template_model") {
                var m: [String: SQLValue] = [:]
                for (c, v) in [("CreatureID", SQLValue.integer(creatureID)), ("Idx", .integer(0)), ("CreatureDisplayID", .integer(Int64(display))), ("DisplayScale", .double(1)), ("Probability", .double(1))] {
                    if let k = ms.resolve(c) { m[k] = v }
                }
                sql.append(SQLBuilder.insert("creature_template_model", schema: ms, rows: [m])!)
            }
            // Spell
            let spellID = patch.maxSpellID(chain: chain) + 1
            var spell = CustomSpell(id: spellID, baseID: t.spell, name: name, rank: "", description: base.description, tooltip: base.tooltip)
            for (e, eff) in base.effects.enumerated() {
                if eff.aura == 78 || eff.type == 28 { spell.set(110 + e, Int32(creatureID)) }
                if kind == .ground, eff.aura == 32 { spell.set(80 + e, Int32(speed - 1)) }
                if kind == .flying, eff.aura == 207 { spell.set(80 + e, Int32(speed - 1)) }
            }
            spell.skillLine = kind.skillLine
            spell.skillAbilityID = patch.maxSkillAbilityID(chain: chain) + 1
            guard let tables = patch.spellTables(chain: chain, spells: [spell]), let srec = tables.spell.record(id: UInt32(spellID)) else { throw MPQArchive.Failure(message: "Couldn't build the spell") }
            sql.append("DELETE FROM `spell_dbc` WHERE `ID` = \(spellID);")
            sql.append(SQLBuilder.insert("spell_dbc", schema: sd, rows: [tables.spell.serverRow(srec, schema: sd)])!)
            if let ss = try? await db.schema("skilllineability_dbc") {
                var row: [String: SQLValue] = [:]
                for (i, c) in ss.columns.enumerated() { row[c.name] = .integer(0); if i == 0 { row[c.name] = .integer(Int64(spell.skillAbilityID!)) } }
                for (c, v) in [("SkillLine", kind.skillLine), ("Spell", spellID), ("MinSkillLineRank", 1)] { if let k = ss.resolve(c) { row[k] = .integer(Int64(v)) } }
                sql.append("DELETE FROM `skilllineability_dbc` WHERE `ID` = \(spell.skillAbilityID!);")
                if let ins = SQLBuilder.insert("skilllineability_dbc", schema: ss, rows: [row]) { sql.append(ins) }
            }
            // Item
            let itemID = try await db.nextFreeID(table: "item_template", column: "entry", minimum: Prefs.customStart(.item))
            guard var irow = try await db.fetchRows("item_template", where: "`entry` = \(t.item)").first else { throw MPQArchive.Failure(message: "Item \(t.item) not found") }
            func set(_ c: String, _ v: SQLValue) { if let k = it.resolve(c) { irow[k] = v } }
            set("entry", .integer(itemID)); set("name", .text(itemName.isEmpty ? name : itemName)); set("spellid_2", .integer(Int64(spellID)))
            set("Quality", .integer(Int64(quality))); set("BuyPrice", .integer(Int64(gold) * 10000)); set("SellPrice", .integer(Int64(gold) * 2500))
            if kind != .pet { set("RequiredSkill", .integer(riding > 0 ? 762 : 0)); set("RequiredSkillRank", .integer(Int64(riding))) }
            sql.append(SQLBuilder.insert("item_template", schema: it, rows: [irow])!)

            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "New \(kind.title.lowercased()) \(name)", sql: sql.joined(separator: "\n"), database: db.worldName))
            var spells = patch.project.spells ?? []; spells.append(spell); patch.project.spells = spells
            if let l = look { patch.project.creatureLooks = (patch.project.creatureLooks ?? []) + [l] }
            let m = CustomMount(kind: kind, name: name, spellID: spellID, creatureID: creatureID, itemID: itemID, displayID: display)
            patch.project.mounts = (patch.project.mounts ?? []) + [m]
            patch.save()
            return (m, look)
        }
    }
}
