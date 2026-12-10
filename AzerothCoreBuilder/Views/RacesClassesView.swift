import SwiftUI
import Charts

/// Races & classes: which combinations exist (server and client), where they start, what they start with,
/// base stats and the XP table — and enabling new combinations.
struct RacesClassesView: View {
    @Environment(AppModel.self) private var app
    enum Mode: Hashable { case combo(RaceClass.Combo), classStats(Int), raceStats(Int), xp }
    @State private var mode: Mode = .combo(.init(race: 1, cls: 1))
    /// Where to start (tests / links)
    var initial: Mode? = nil
    @State private var server: Set<RaceClass.Combo> = []
    @State private var client: Set<RaceClass.Combo> = []
    @State private var loaded = false

    private var patched: Set<RaceClass.Combo> { Set(app.clientPatch.project.combos ?? []) }

    var body: some View {
        SplitPane(.leading, key: "races.matrix", defaultWidth: 560, minWidth: 480, maxWidth: 720) {
            detail
        } side: {
            ScrollView { matrix.padding(14) }
        }
        .task { if let initial { mode = initial }; await reload() }
    }

    func reload() async {
        guard let db = app.db else { return }
        let r = (try? await db.query("SELECT `race`, `class` FROM `playercreateinfo`"))?.rows ?? []
        server = Set(r.map { RaceClass.Combo(race: Int($0[0].int ?? 0), cls: Int($0[1].int ?? 0)) })
        if let chain = app.client { client = RaceClass.clientCombos(chain: chain, excluding: app.clientPatch.project.patchName) }
        loaded = true
    }

    // MARK: Matrix

    private var matrix: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Races & Classes").font(Wow.font(20)).foregroundStyle(Wow.gold)
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Text("")
                    ForEach(RaceClass.classes) { c in
                        Text(c.name.replacingOccurrences(of: "Death Knight", with: "DK")).font(.caption2).foregroundStyle(Wow.cream)
                            .lineLimit(1).fixedSize()
                            .rotationEffect(.degrees(-50), anchor: .bottomLeading)
                            .frame(width: 34, height: 52, alignment: .bottomLeading)
                    }
                }
                ForEach(RaceClass.races) { r in
                    GridRow {
                        Button { mode = .raceStats(r.id) } label: {
                            Text(r.name).font(.callout).foregroundStyle(r.alliance ? Color(red: 0.45, green: 0.65, blue: 1) : Color(red: 1, green: 0.4, blue: 0.35))
                                .frame(width: 80, alignment: .leading)
                        }
                        .buttonStyle(.plain).help("Base stats of \(r.name)")
                        ForEach(RaceClass.classes) { c in cell(.init(race: r.id, cls: c.id)) }
                    }
                }
                GridRow {
                    Text("Stats").font(.caption).foregroundStyle(Wow.muted)
                    ForEach(RaceClass.classes) { c in
                        Button { mode = .classStats(c.id) } label: { Image(systemName: "chart.xyaxis.line") }
                            .buttonStyle(.borderless).help("Base stats of \(c.name) per level").frame(width: 34)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                legend("checkmark.circle.fill", Wow.gold, "Playable (server and client)")
                legend("plus.circle", Wow.muted, "Allowed by your client, not set up on the server")
                legend("exclamationmark.triangle.fill", .orange, "Set up on the server, players' clients don't offer it")
                legend("shippingbox.fill", .pink, "In your client patch (rebuild and share it)")
            }
            .font(.caption)
            Button { mode = .xp } label: { Label("Experience per Level", systemImage: "chart.bar.fill") }
                .buttonStyle(WowSecondaryButtonStyle())
            if !loaded { ProgressView() }
        }
    }

    private func legend(_ s: String, _ c: Color, _ t: String) -> some View {
        HStack(spacing: 6) { Image(systemName: s).foregroundStyle(c).frame(width: 16); Text(t).foregroundStyle(Wow.muted) }
    }

    private func cell(_ c: RaceClass.Combo) -> some View {
        let s = server.contains(c), cl = client.contains(c), p = patched.contains(c)
        let selected = mode == .combo(c)
        let (symbol, color): (String, Color) = {
            if s && (cl || p) { return (p && !cl ? "shippingbox.fill" : "checkmark.circle.fill", p && !cl ? .pink : Wow.gold) }
            if s { return ("exclamationmark.triangle.fill", .orange) }
            if cl || p { return ("plus.circle", Wow.muted) }
            return ("circle.dotted", Color.white.opacity(0.15))
        }()
        return Button { mode = .combo(c) } label: {
            Image(systemName: symbol).foregroundStyle(color).font(.system(size: 15))
                .frame(width: 34, height: 26)
                .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Wow.red.opacity(0.45) : Color.white.opacity(0.03)))
        }
        .buttonStyle(.plain)
        .help("\(RaceClass.race(c.race)?.name ?? "") \(RaceClass.cls(c.cls)?.name ?? "")")
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        switch mode {
        case .combo(let c):
            if server.contains(c) {
                ComboDetail(combo: c, inClient: client.contains(c) || patched.contains(c)).id(c)
            } else {
                EnableCombo(combo: c, server: server, client: client, patched: patched) { await reload() }.id(c)
            }
        case .classStats(let id): StatsView(kind: .cls(id)).id(mode)
        case .raceStats(let id): StatsView(kind: .race(id)).id(mode)
        case .xp: StatsView(kind: .xp).id(mode)
        }
    }
}

private func comboTitle(_ c: RaceClass.Combo) -> String { "\(RaceClass.race(c.race)?.name ?? "Race \(c.race)") \(RaceClass.cls(c.cls)?.name ?? "Class \(c.cls)")" }

// MARK: - A playable combination

private struct ComboDetail: View {
    @Environment(AppModel.self) private var app
    let combo: RaceClass.Combo
    let inClient: Bool
    @State private var start: (map: Int64, zone: Int64, x: Double, y: Double, z: Double, o: Double)?
    @State private var originalStart: (x: Double, y: Double, z: Double)?
    @State private var tables: KeyedTablesModel?
    @State private var outfit: [Int: [Int64]] = [:]   // gender → items
    @State private var editing = false
    @State private var draft: [Int64] = []
    @State private var draftGenders = 2                  // 0 male, 1 female, 2 both
    @State private var pickItem = false
    private static let markerID = UUID()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(comboTitle(combo)).font(Wow.font(24)).foregroundStyle(Wow.gold)
                    Spacer()
                    if !inClient {
                        Label("Players' clients don't offer this — add it on the left to the client patch", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
                startSection
                outfitSection
                if let tables { KeyedTablesEditor(model: tables) }
                Text("Changes here apply to new characters after a server restart.").font(.caption).foregroundStyle(Wow.muted)
            }
            .padding(18)
        }
        .task { await load() }
    }

    private var startSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("START LOCATION").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            if let s = start {
                HStack(spacing: 10) {
                    Text("\(app.dbcName(.area, s.zone) ?? "Zone \(s.zone)") · \(app.dbcName(.map, s.map) ?? "Map \(s.map)")").foregroundStyle(Wow.cream)
                    Text(String(format: "%.1f, %.1f, %.1f", s.x, s.y, s.z)).font(.caption.monospaced()).foregroundStyle(Wow.muted)
                    Spacer()
                    TeleportButton(map: s.map, x: s.x, y: s.y, z: s.z, o: s.o)
                    if let o = originalStart, o.x != s.x || o.y != s.y || o.z != s.z {
                        Button("Save for \(comboTitle(combo))") { Task { await saveStart(allClasses: false) } }.buttonStyle(WowButtonStyle())
                        Button("Save for All \(RaceClass.race(combo.race)?.name ?? "") Classes") { Task { await saveStart(allClasses: true) } }
                            .buttonStyle(WowSecondaryButtonStyle())
                            .help("Death knights keep their own start")
                    }
                }
                .controlSize(.small)
                SpawnMapView(map: s.map, markers: [.init(id: Self.markerID, x: s.x, y: s.y, label: "Start")],
                             selection: .constant(Self.markerID),
                             onMove: { _, x, y in move(x, y) }, onEmptyClick: { x, y in move(x, y) }, home: (s.x, s.y), span: 300)
                    .frame(height: 300)
                Text("Drag the marker or click the map to move the start; height follows the terrain.").font(.caption).foregroundStyle(Wow.muted)
            }
        }
    }

    private func move(_ x: Double, _ y: Double) {
        guard var s = start else { return }
        s.x = (x * 100).rounded() / 100; s.y = (y * 100).rounded() / 100
        s.z = PathCanvas.snappedZ(app: app, map: s.map, x: s.x, y: s.y, near: s.z)
        start = s
    }

    private var outfitSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("START OUTFIT").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                Spacer()
                if !editing {
                    Button("Edit") { draft = outfit[0] ?? outfit[1] ?? []; draftGenders = outfit[0] == outfit[1] ? 2 : 0; editing = true }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                        .disabled(app.client == nil)
                }
            }
            if editing {
                editor
            } else {
                if outfit.isEmpty {
                    Text("No start outfit in the client data for this combination.").font(.callout).foregroundStyle(Wow.muted)
                }
                ForEach(outfit.keys.sorted(), id: \.self) { g in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(g == 0 ? "Male" : "Female").font(.caption).foregroundStyle(Wow.muted)
                        FlowLayout(spacing: 10) { ForEach(outfit[g] ?? [], id: \.self) { ItemLink(id: $0, iconSize: 22) } }
                    }
                }
                Text("From CharStartOutfit — the server gives these items, the client shows them on the character screen.").font(.caption).foregroundStyle(Wow.muted)
            }
        }
        .sheet(isPresented: $pickItem) {
            EntityPickerSheet(kind: .item) { id in if id > 0 && draft.count < 24 && !draft.contains(id) { draft.append(id) } }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("For", selection: $draftGenders) { Text("Male and female").tag(2); Text("Male").tag(0); Text("Female").tag(1) }
                .pickerStyle(.segmented).fixedSize()
            ForEach(Array(draft.enumerated()), id: \.offset) { i, item in
                HStack {
                    ItemLink(id: item, iconSize: 22)
                    Spacer()
                    Button(role: .destructive) { draft.remove(at: i) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
                .padding(4).background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.2)))
            }
            HStack {
                Button { pickItem = true } label: { Label("Add Item…", systemImage: "plus") }.disabled(draft.count >= 24)
                Spacer()
                Button("Cancel") { editing = false }
                Button("Save Outfit") { Task { await saveOutfit() } }.buttonStyle(WowButtonStyle())
            }
            .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
            Text("Saved to the server (charstartoutfit_dbc) and to your client patch — players see the new outfit on the character screen once they have the rebuilt patch.")
                .font(.caption).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func saveOutfit() async {
        guard let db = app.db, let chain = app.client, let schema = try? await db.schema("charstartoutfit_dbc") else { return }
        // Display and slot of each item (what the character screen needs)
        var info: [Int64: (Int64, Int64)] = [:]
        if !draft.isEmpty, let r = try? await db.query("SELECT `entry`, `displayid`, `InventoryType` FROM `item_template` WHERE `entry` IN (\(draft.map(String.init).joined(separator: ",")))") {
            for row in r.rows { info[row[0].int ?? 0] = (row[1].int ?? 0, row[2].int ?? 0) }
        }
        let items = draft.map { OutfitItem(item: $0, display: info[$0]?.0 ?? 0, invType: info[$0]?.1 ?? 0) }
        let genders = draftGenders == 2 ? [0, 1] : [draftGenders]
        // Same record IDs as the client's, so the server copy replaces the client's entry
        let patchName = app.clientPatch.project.patchName
        var clientIDs: [Int: UInt32] = [:], maxID: UInt32 = 0
        if let d = chain.read("DBFilesClient\\CharStartOutfit.dbc", excluding: patchName), let f = try? DBCFile(data: d) {
            for r in 0..<f.recordCount {
                maxID = max(maxID, f.uint(r, 0))
                let p = f.uint(r, 1)
                if Int(p & 0xFF) == combo.race, Int((p >> 8) & 0xFF) == combo.cls { clientIDs[Int((p >> 16) & 0xFF)] = f.uint(r, 0) }
            }
        }
        let dbMax = UInt32((try? await db.query("SELECT COALESCE(MAX(`ID`), 0) FROM `charstartoutfit_dbc`"))?.rows.first?[0].int ?? 0)
        var next = max(maxID, dbMax)
        var sql: [String] = []
        for g in genders {
            let id: UInt32 = clientIDs[g] ?? { next += 1; return next }()
            var row: [String: SQLValue] = ["ID": .integer(Int64(id)), "RaceID": .integer(Int64(combo.race)), "ClassID": .integer(Int64(combo.cls)),
                                           "SexID": .integer(Int64(g)), "OutfitID": .integer(0)]
            for i in 0..<24 {
                let it = i < items.count ? items[i] : nil
                row["ItemID_\(i + 1)"] = .integer(it?.item ?? -1)
                row["DisplayItemID_\(i + 1)"] = .integer(it?.display ?? -1)
                row["InventoryType_\(i + 1)"] = .integer(it?.invType ?? -1)
            }
            sql.append("DELETE FROM `charstartoutfit_dbc` WHERE `RaceID` = \(combo.race) AND `ClassID` = \(combo.cls) AND `SexID` = \(g);")
            if let ins = SQLBuilder.insert("charstartoutfit_dbc", schema: schema, rows: [row]) { sql.append(ins) }
        }
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Start outfit of \(comboTitle(combo))", sql: sql.joined(separator: "\n"), database: db.worldName))
            var list = app.clientPatch.project.outfits ?? []
            list.removeAll { $0.race == combo.race && $0.cls == combo.cls && genders.contains($0.gender) }
            for g in genders { list.append(OutfitOverride(race: combo.race, cls: combo.cls, gender: g, items: items)) }
            app.clientPatch.project.outfits = list
            app.clientPatch.save()
            for g in genders { outfit[g] = draft }
            editing = false
            app.show(.success, "Outfit saved — restart the server, and rebuild the client patch for the character screen")
        } catch { app.show(.error, error.localizedDescription) }
    }

    private func load() async {
        guard let db = app.db else { return }
        if let r = try? await db.query("SELECT `map`, `zone`, `position_x`, `position_y`, `position_z`, `orientation` FROM `playercreateinfo` WHERE `race` = \(combo.race) AND `class` = \(combo.cls)").rows.first {
            start = (r[0].int ?? 0, r[1].int ?? 0, r[2].double ?? 0, r[3].double ?? 0, r[4].double ?? 0, r[5].double ?? 0)
            originalStart = (start!.x, start!.y, start!.z)
        }
        if let chain = app.client, let d = chain.read("DBFilesClient\\CharStartOutfit.dbc"), let f = try? DBCFile(data: d) {
            var o: [Int: [Int64]] = [:]
            for r in 0..<f.recordCount {
                let p = f.uint(r, 1)
                guard Int(p & 0xFF) == combo.race, Int((p >> 8) & 0xFF) == combo.cls else { continue }
                o[Int((p >> 16) & 0xFF)] = (2..<26).map { Int64(Int32(bitPattern: f.uint(r, $0))) }.filter { $0 > 0 }
            }
            outfit = o
        }
        let rb = RaceClass.race(combo.race)!.mask, cb = RaceClass.cls(combo.cls)!.mask
        let both = "`race` = \(combo.race) AND `class` = \(combo.cls)"
        func masks(_ r: String, _ c: String) -> String { "(`\(r)` = 0 OR `\(r)` & \(rb) <> 0) AND (`\(c)` = 0 OR `\(c)` & \(cb) <> 0)" }
        let specs = [
            KeyedTableSpec(table: "playercreateinfo_item", key: "race", title: "Extra Starting Items",
                           help: "Given on top of the start outfit.", kinds: ["itemid": .reference(.item)],
                           filter: both, prefill: ["race": Int64(combo.race), "class": Int64(combo.cls)]),
            KeyedTableSpec(table: "playercreateinfo_action", key: "race", title: "Action Bar",
                           help: "Buttons 0–11 are the main bar (72+ stance / form bars). Type 0 = spell, 128 = item, 64 = macro.",
                           kinds: ["action": .dbc(.spell)], filter: both, prefill: ["race": Int64(combo.race), "class": Int64(combo.cls)]),
            KeyedTableSpec(table: "playercreateinfo_skills", key: "raceMask", title: "Starting Skills",
                           help: "Rows apply to every race / class in their masks (0 = all) — editing one changes it for all of them.",
                           kinds: ["racemask": .flags(GameEnums.races), "classmask": .flags(GameEnums.classes)],
                           filter: masks("raceMask", "classMask"), prefill: ["raceMask": rb, "classMask": cb]),
            KeyedTableSpec(table: "playercreateinfo_spell_custom", key: "racemask", title: "Extra Starting Spells",
                           help: "Spells learned at creation, besides the class's defaults. Shared by masks like skills.",
                           kinds: ["racemask": .flags(GameEnums.races), "classmask": .flags(GameEnums.classes), "spell": .dbc(.spell)],
                           filter: masks("racemask", "classmask"), prefill: ["racemask": rb, "classmask": cb]),
            KeyedTableSpec(table: "playercreateinfo_cast_spell", key: "raceMask", title: "Spells Cast at Creation",
                           help: "Cast on the new character once (e.g. auras). Shared by masks.",
                           kinds: ["racemask": .flags(GameEnums.races), "classmask": .flags(GameEnums.classes), "spell": .dbc(.spell)],
                           filter: masks("raceMask", "classMask"), prefill: ["raceMask": rb, "classMask": cb]),
        ]
        let m = KeyedTablesModel(specs: specs, key: 0, label: comboTitle(combo))
        await m.load(db)
        tables = m
    }

    private func saveStart(allClasses: Bool) async {
        guard let db = app.db, let s = start else { return }
        let scope = allClasses ? "`race` = \(combo.race) AND `class` <> 6" : "`race` = \(combo.race) AND `class` = \(combo.cls)"
        let sql = "UPDATE `playercreateinfo` SET `map` = \(s.map), `position_x` = \(s.x), `position_y` = \(s.y), `position_z` = \(s.z), `orientation` = \(s.o) WHERE \(scope);"
        do {
            try await db.transaction([sql])
            originalStart = (s.x, s.y, s.z)
            app.journal.add(ChangeEntry(title: "Start location of \(allClasses ? (RaceClass.race(combo.race)?.name ?? "") : comboTitle(combo))", sql: sql, database: db.worldName))
            app.show(.success, "Saved — new characters start there after a server restart")
        } catch { app.show(.error, error.localizedDescription) }
    }
}

// MARK: - Enabling a combination

private struct EnableCombo: View {
    @Environment(AppModel.self) private var app
    let combo: RaceClass.Combo
    let server: Set<RaceClass.Combo>
    let client: Set<RaceClass.Combo>
    let patched: Set<RaceClass.Combo>
    let done: () async -> Void
    @State private var busy = false

    var body: some View {
        let template = RaceClass.template(for: combo, existing: server)
        let inClient = client.contains(combo) || patched.contains(combo)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(comboTitle(combo)).font(Wow.font(24)).foregroundStyle(Wow.gold)
                Text("This combination isn't playable yet.").foregroundStyle(Wow.cream)
                if let t = template {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("SERVER — written to the database").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                        bullet("Start location: where \(RaceClass.race(combo.race)?.name ?? "")s start\(combo.cls == 6 ? " (death knights: Acherus)" : "")")
                        bullet("Action bars and start outfit copied from \(comboTitle(t))")
                        bullet("Skill rules (weapons, armor, class skills) copied from \(comboTitle(t))")
                        if combo.cls == 11 { bullet("Druid form models for the race") }
                        if combo.cls == 7 { bullet("Shaman totem models for the race") }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("CLIENT").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                        if inClient {
                            bullet(client.contains(combo) ? "Your client already offers it on the character screen (a custom patch you have) — players need that patch too."
                                                          : "Already in your client patch.")
                        } else {
                            bullet("Added to your client patch (character screen, skills, start outfit). Rebuild and share the patch on the Client Patch page.")
                        }
                    }
                    Text("Takes effect after a server restart. Class quests, trainers and some racial abilities are made for the usual races; test the new combination in game.")
                        .font(.callout).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
                    Button { Task { await enable(from: t, inClient: inClient) } } label: {
                        Label(busy ? "Enabling…" : "Enable \(comboTitle(combo))", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(WowButtonStyle()).disabled(busy || app.client == nil)
                    if app.client == nil { Text("Add your client in Settings → Client Data first (the setup is copied from it).").font(.caption).foregroundStyle(.orange) }
                } else {
                    Text("No other race plays \(RaceClass.cls(combo.cls)?.name ?? "this class") on this server, so there's nothing to copy from.").foregroundStyle(.orange)
                }
            }
            .padding(18)
            .frame(maxWidth: 720, alignment: .leading)
        }
    }

    private func bullet(_ t: String) -> some View {
        HStack(alignment: .top, spacing: 6) { Text("•").foregroundStyle(Wow.goldSoft); Text(t).foregroundStyle(Wow.cream).fixedSize(horizontal: false, vertical: true) }
    }

    private func enable(from t: RaceClass.Combo, inClient: Bool) async {
        guard let db = app.db, let chain = app.client else { return }
        busy = true; defer { busy = false }
        do {
            // IDs above both the client data and what the server tables already hold
            var outfitIDs = UInt32((try? await db.query("SELECT COALESCE(MAX(`ID`), 0) FROM `charstartoutfit_dbc`"))?.rows.first?[0].int ?? 0)
            var skillIDs = UInt32((try? await db.query("SELECT COALESCE(MAX(`ID`), 0) FROM `skillraceclassinfo_dbc`"))?.rows.first?[0].int ?? 0)
            let sql = try await RaceClass.serverStatements(for: combo, from: t, db: db, chain: chain, patchName: app.clientPatch.project.patchName,
                                                           outfitIDs: &outfitIDs, skillIDs: &skillIDs)
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Enabled \(comboTitle(combo)) (copied from \(comboTitle(t)))", sql: sql.joined(separator: "\n"), database: db.worldName))
            if !inClient {
                var list = app.clientPatch.project.combos ?? []
                if !list.contains(combo) { list.append(combo) }
                app.clientPatch.project.combos = list
                app.clientPatch.save()
            }
            app.show(.success, inClient ? "\(comboTitle(combo)) is set up — restart the server" : "\(comboTitle(combo)) is set up — restart the server and rebuild the client patch")
            await done()
        } catch {
            app.show(.error, error.localizedDescription)
        }
    }
}

// MARK: - Stats

private struct StatsView: View {
    @Environment(AppModel.self) private var app
    enum Kind: Hashable { case cls(Int), race(Int), xp }
    let kind: Kind
    @State private var tables: KeyedTablesModel?

    private var title: String {
        switch kind {
        case .cls(let c): return "\(RaceClass.cls(c)?.name ?? "") — base stats per level"
        case .race(let r): return "\(RaceClass.race(r)?.name ?? "") — racial stat bonuses"
        case .xp: return "Experience needed per level"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(Wow.font(22)).foregroundStyle(Wow.gold)
                if let t = tables { chart(t); KeyedTablesEditor(model: t) } else { ProgressView() }
                Text("Applies after a server restart.").font(.caption).foregroundStyle(Wow.muted)
            }
            .padding(18)
        }
        .task {
            guard let db = app.db else { return }
            let spec: KeyedTableSpec
            switch kind {
            case .cls(let c):
                spec = KeyedTableSpec(table: "player_class_stats", key: "Class", title: "Per level",
                                      help: "Health, mana and the five stats of the class at each level (before race and gear).",
                                      filter: "`Class` = \(c)", prefill: ["Class": Int64(c)])
            case .race(let r):
                spec = KeyedTableSpec(table: "player_race_stats", key: "Race", title: "Bonuses",
                                      help: "Added to the class's stats at every level.", filter: "`Race` = \(r)", prefill: ["Race": Int64(r)])
            case .xp:
                spec = KeyedTableSpec(table: "player_xp_for_level", key: "Level", title: "Per level",
                                      help: "Experience needed to go from this level to the next.", filter: "1=1")
            }
            let m = KeyedTablesModel(specs: [spec], key: 0, label: title)
            await m.load(db)
            tables = m
        }
    }

    private func v(_ r: [String: SQLValue], _ c: String) -> Double { r.first { $0.key.caseInsensitiveCompare(c) == .orderedSame }?.value.double ?? 0 }

    @ViewBuilder
    private func chart(_ t: KeyedTablesModel) -> some View {
        if let state = t.tables.values.first {
            let rows = state.rows.map(\.values)
            switch kind {
            case .cls:
                Chart {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        LineMark(x: .value("Level", v(r, "Level")), y: .value("Value", v(r, "BaseHP")), series: .value("Stat", "Health"))
                            .foregroundStyle(.green)
                        LineMark(x: .value("Level", v(r, "Level")), y: .value("Value", v(r, "BaseMana")), series: .value("Stat", "Mana"))
                            .foregroundStyle(.blue)
                    }
                }
                .chartForegroundStyleScale(["Health": Color.green, "Mana": Color.blue])
                .frame(height: 200)
            case .xp:
                Chart {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        BarMark(x: .value("Level", v(r, "Level")), y: .value("XP", v(r, "Experience"))).foregroundStyle(Wow.goldSoft)
                    }
                }
                .frame(height: 200)
            case .race:
                EmptyView()
            }
        }
    }
}
