import SwiftUI

/// Item sets: name, pieces and set bonuses. Saved to the server (itemset_dbc, item_template.itemset) and the
/// client patch (ItemSet.dbc, for the tooltips players see).
struct ItemSetsView: View {
    @Environment(AppModel.self) private var app
    @State private var sets: [CustomItemSet] = []
    @State private var query = ""
    @State private var selected: Int?
    @State private var maxID = 0

    private var patchIDs: Set<Int> { Set((app.clientPatch.project.itemSets ?? []).map(\.id)) }

    private var shown: [CustomItemSet] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return sets }
        return sets.filter { $0.name.lowercased().contains(q) || String($0.id) == q }
    }

    var body: some View {
        SplitPane(.leading, key: "itemsets.list", defaultWidth: 320, minWidth: 260, maxWidth: 480) {
            if let id = selected, let s = sets.first(where: { $0.id == id }) {
                ItemSetEditor(set: s, isNew: false) { saved in replace(saved) }.id(id)
            } else {
                ContentUnavailableView("Choose an item set", systemImage: "square.stack.3d.up.fill",
                                       description: Text("Sets give bonuses for wearing several pieces. Tooltips come from the client, so changes also go into your client patch."))
            }
        } side: {
            VStack(spacing: 8) {
                HStack {
                    Text("Item Sets").font(Wow.font(18)).foregroundStyle(Wow.gold)
                    Spacer()
                    Button { newSet() } label: { Label("New Set", systemImage: "plus") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small).disabled(app.client == nil)
                }
                TextField("Search sets", text: $query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(shown) { s in
                            Button { selected = s.id } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(s.name.isEmpty ? "Set \(s.id)" : s.name).foregroundStyle(selected == s.id ? Wow.gold : Wow.cream).lineLimit(1)
                                        Text("\(s.items.count) pieces · \(s.bonuses.count) bonuses · #\(s.id)").font(.caption).foregroundStyle(Wow.muted)
                                    }
                                    Spacer()
                                    if patchIDs.contains(s.id) { Image(systemName: "shippingbox.fill").foregroundStyle(.pink).font(.caption).help("In your client patch") }
                                }
                                .padding(.vertical, 3).padding(.horizontal, 6)
                                .background(RoundedRectangle(cornerRadius: 4).fill(selected == s.id ? Wow.red.opacity(0.35) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if app.client == nil { Text("Add your client in Settings → Client Data.").font(.caption).foregroundStyle(.orange) }
            }
            .padding(10)
        }
        .task { await load() }
    }

    private func load() async {
        guard let chain = app.client, let d = chain.read("DBFilesClient\\ItemSet.dbc", excluding: app.clientPatch.project.patchName),
              let f = try? DBCFile(data: d) else { return }
        var out: [Int: CustomItemSet] = [:]
        for r in 0..<f.recordCount {
            let id = Int(f.uint(r, 0))
            let items = (18..<35).map { Int(f.uint(r, $0)) }.filter { $0 > 0 }
            let bonuses = (0..<8).compactMap { i -> CustomItemSet.Bonus? in
                let s = Int(f.uint(r, 35 + i)); return s > 0 ? .init(spell: s, pieces: Int(f.uint(r, 43 + i))) : nil
            }
            out[id] = CustomItemSet(id: id, name: f.localized(r, 1), items: items, bonuses: bonuses,
                                    requiredSkill: Int(f.uint(r, 51)), requiredSkillRank: Int(f.uint(r, 52)))
            maxID = max(maxID, id)
        }
        for s in app.clientPatch.project.itemSets ?? [] { out[s.id] = s; maxID = max(maxID, s.id) }
        if let m = try? await app.db?.query("SELECT COALESCE(MAX(`ID`), 0) FROM `itemset_dbc`").rows.first?[0].int { maxID = max(maxID, Int(m)) }
        sets = out.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func newSet() {
        maxID += 1
        let s = CustomItemSet(id: maxID, name: "New Set", items: [], bonuses: [])
        sets.insert(s, at: 0)
        selected = s.id
    }

    private func replace(_ s: CustomItemSet) {
        if let i = sets.firstIndex(where: { $0.id == s.id }) { sets[i] = s } else { sets.append(s) }
    }
}

private struct ItemSetEditor: View {
    @Environment(AppModel.self) private var app
    @State var set: CustomItemSet
    let isNew: Bool
    let saved: (CustomItemSet) -> Void
    @State private var original: CustomItemSet?
    @State private var dbPieces: [Int64] = []
    @State private var pickItem = false
    @State private var saving = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    TextField("Set name", text: $set.name).font(Wow.font(22)).textFieldStyle(.plain).foregroundStyle(Wow.gold)
                    Spacer()
                    Text("Set \(String(set.id))").foregroundStyle(Wow.muted)
                    if set != original {
                        Button("Revert") { if let original { set = original } }.buttonStyle(WowSecondaryButtonStyle())
                        Button(saving ? "Saving…" : "Save Set") { Task { await save() } }.buttonStyle(WowButtonStyle()).disabled(saving)
                    }
                }
                pieces
                bonuses
                Text("Saved to the server (itemset_dbc and the pieces' Item Set field) and to your client patch, so players see the set in tooltips once they have the rebuilt patch. Takes effect after a server restart.")
                    .font(.caption).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
        }
        .task {
            original = set
            if let r = try? await app.db?.query("SELECT `entry` FROM `item_template` WHERE `itemset` = \(set.id) ORDER BY `entry`") {
                dbPieces = r.rows.compactMap { $0[0].int }
            }
        }
        .sheet(isPresented: $pickItem) {
            EntityPickerSheet(kind: .item) { id in if id > 0, set.items.count < 17, !set.items.contains(Int(id)) { set.items.append(Int(id)) } }
        }
    }

    private var pieces: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("PIECES (\(set.items.count) / 17)").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                Spacer()
                Button { pickItem = true } label: { Label("Add Piece…", systemImage: "plus") }
                    .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small).disabled(set.items.count >= 17)
            }
            ForEach(Array(set.items.enumerated()), id: \.offset) { i, item in
                HStack {
                    ItemLink(id: Int64(item), iconSize: 24)
                    Spacer()
                    Button(role: .destructive) { set.items.remove(at: i) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
                .padding(4).background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.2)))
            }
            let missing = dbPieces.filter { !set.items.contains(Int($0)) }
            if !missing.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("These items say they belong to this set but aren't listed — the server counts them, tooltips don't:", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                    FlowLayout(spacing: 10) {
                        ForEach(missing, id: \.self) { m in
                            HStack(spacing: 4) {
                                ItemLink(id: m, iconSize: 18)
                                Button("Add") { if set.items.count < 17 { set.items.append(Int(m)) } }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
        }
    }

    private var bonuses: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("SET BONUSES").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                Spacer()
                Button { set.bonuses.append(.init(spell: 0, pieces: 2)) } label: { Label("Add Bonus", systemImage: "plus") }
                    .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small).disabled(set.bonuses.count >= 8)
            }
            ForEach(Array(set.bonuses.enumerated()), id: \.offset) { i, b in
                HStack(spacing: 10) {
                    Stepper("(\(b.pieces)) Set:", value: Binding(get: { set.bonuses[i].pieces }, set: { set.bonuses[i].pieces = $0 }), in: 1...17)
                        .fixedSize()
                    SpellField(value: Binding(get: { .integer(Int64(set.bonuses[i].spell)) }, set: { set.bonuses[i].spell = Int($0.int ?? 0) }))
                    Button(role: .destructive) { set.bonuses.remove(at: i) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
                .padding(4).background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.2)))
            }
            if set.bonuses.isEmpty { Text("No bonuses yet. A bonus is a passive spell (aura) the player gets with enough pieces.").font(.callout).foregroundStyle(Wow.muted) }
        }
    }

    private func save() async {
        guard let db = app.db, let chain = app.client, let schema = try? await db.schema("itemset_dbc") else { return }
        saving = true; defer { saving = false }
        // Patch first (the client file), then the same record as a server row
        let before = app.clientPatch.project.itemSets
        var list = before ?? []
        list.removeAll { $0.id == set.id }
        list.append(set)
        app.clientPatch.project.itemSets = list
        guard let (w, _) = app.clientPatch.itemSetTable(chain: chain), let rec = w.record(id: UInt32(set.id)) else { app.clientPatch.project.itemSets = before; return }
        let row = w.serverRow(rec, schema: schema)
        var sql = ["DELETE FROM `itemset_dbc` WHERE `ID` = \(set.id);"]
        if let ins = SQLBuilder.insert("itemset_dbc", schema: schema, rows: [row]) { sql.append(ins) }
        let ids = set.items.map(String.init).joined(separator: ",")
        if !set.items.isEmpty { sql.append("UPDATE `item_template` SET `itemset` = \(set.id) WHERE `entry` IN (\(ids));") }
        sql.append("UPDATE `item_template` SET `itemset` = 0 WHERE `itemset` = \(set.id)\(set.items.isEmpty ? "" : " AND `entry` NOT IN (\(ids))");")
        do {
            try await db.transaction(sql)
            app.clientPatch.save()
            app.journal.add(ChangeEntry(title: "Item set \(set.name) (\(set.id))", sql: sql.joined(separator: "\n"), database: db.worldName))
            for i in set.items { app.names.invalidate(.item, Int64(i)) }
            original = set
            dbPieces = set.items.map(Int64.init)
            saved(set)
            app.show(.success, "Saved — restart the server, and rebuild the client patch for the tooltips")
        } catch {
            app.clientPatch.project.itemSets = before
            app.show(.error, error.localizedDescription)
        }
    }
}
