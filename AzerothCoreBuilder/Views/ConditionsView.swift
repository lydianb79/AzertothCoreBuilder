import SwiftUI

/// The thing a set of conditions belongs to: the four key columns of `conditions`.
struct ConditionKey: Hashable, Sendable {
    var type: Int64, group: Int64, entry: Int64, sourceId: Int64

    var whereClause: String {
        "`SourceTypeOrReferenceId` = \(type) AND `SourceGroup` = \(group) AND `SourceEntry` = \(entry) AND `SourceId` = \(sourceId)"
    }
    var meta: ConditionMeta.SourceType? { ConditionMeta.source(type) }
}

/// All condition rows of one source: alternatives (ElseGroup) of conditions that must all be true.
@MainActor
@Observable
final class ConditionSetModel: Identifiable {
    let key: ConditionKey
    var schema: TableSchema?
    var rows: [RelatedRow] = []
    private(set) var original: [[String: SQLValue]] = []
    var saving = false
    nonisolated var id: ConditionKey { key }

    init(key: ConditionKey) { self.key = key }

    var isDirty: Bool { rows.map(\.values) != original }

    func load(_ db: WorldDatabase) async {
        schema = try? await db.schema("conditions")
        original = (try? await db.fetchRows("conditions", where: key.whereClause, orderBy: "`ElseGroup`, `ConditionTypeOrReference`")) ?? []
        rows = original.map { RelatedRow(values: $0) }
    }

    func col(_ name: String) -> String { schema?.resolve(name) ?? name }
    func int(_ row: RelatedRow, _ c: String) -> Int64 { row.values[col(c)]?.int ?? 0 }

    var groups: [Int64] { Array(Set(rows.map { int($0, "ElseGroup") })).sorted() }

    func add(group: Int64, type: Int64 = 9) {
        guard let schema else { return }
        var v = schema.blankRow
        v[col("SourceTypeOrReferenceId")] = .integer(key.type)
        v[col("SourceGroup")] = .integer(key.group)
        v[col("SourceEntry")] = .integer(key.entry)
        v[col("SourceId")] = .integer(key.sourceId)
        v[col("ElseGroup")] = .integer(group)
        v[col("ConditionTypeOrReference")] = .integer(type)
        rows.append(RelatedRow(values: v))
    }

    func remove(_ id: UUID) { rows.removeAll { $0.id == id } }

    func binding(_ row: UUID, _ column: String) -> Binding<SQLValue> {
        let c = col(column)
        return Binding(get: { [weak self] in self?.rows.first { $0.id == row }?.values[c] ?? .null },
                       set: { [weak self] v in
                           guard let self, let i = self.rows.firstIndex(where: { $0.id == row }) else { return }
                           self.rows[i].values[c] = v
                       })
    }

    func statements() -> [String] {
        guard let schema else { return [] }
        var out = ["DELETE FROM `conditions` WHERE \(key.whereClause);"]
        if let s = SQLBuilder.insert("conditions", schema: schema, rows: rows.map(\.values)) { out.append(s) }
        return out
    }

    func save(app: AppModel, label: String) async {
        guard let db = app.db, isDirty else { return }
        let sql = statements()
        saving = true
        defer { saving = false }
        do {
            try await db.transaction(sql)
            original = rows.map(\.values)
            app.journal.add(ChangeEntry(title: "Updated conditions: \(label)", sql: sql.joined(separator: "\n"), database: db.worldName))
            if app.soap != nil && Prefs.autoReload { await app.runReloads(["reload conditions"]) } else { app.show(.success, "Saved conditions") }
        } catch {
            app.show(.error, error.localizedDescription)
        }
    }

    func revert() { rows = original.map { RelatedRow(values: $0) } }
}

// MARK: - Describing a source

/// "Dialog option 2 of menu 4313" with links.
struct ConditionSourceTitle: View {
    @Environment(AppModel.self) private var app
    let key: ConditionKey

    var body: some View {
        HStack(spacing: 6) {
            Text(key.meta?.name ?? (key.type < 0 ? "Shared condition set \(-key.type)" : "Source type \(key.type)"))
                .font(Wow.font(15)).foregroundStyle(Wow.gold)
            if let m = key.meta {
                if let g = m.group { part(g, key.group) }
                if let e = m.entry { part(e, key.entry) }
                if let s = m.sourceId { part(s, key.sourceId) }
            } else {
                Text("group \(key.group) · entry \(key.entry) · id \(key.sourceId)").foregroundStyle(Wow.muted)
            }
        }
    }

    @ViewBuilder
    private func part(_ p: ConditionMeta.Param, _ v: Int64) -> some View {
        Text("·").foregroundStyle(Wow.muted)
        switch p.kind {
        case .reference(let k): EntityLink(kind: k, id: abs(v))
        case .dbc(.spell):
            if let book = app.spellBook, book.spell(Int(v)) != nil { SpellLink(book: book, id: Int(v)) } else { Text("Spell \(v)") }
        case .enumeration(let e): Text(e.name(for: v) ?? "\(v)").foregroundStyle(Wow.cream)
        default: Text("\(p.label) \(v)").foregroundStyle(Wow.cream)
        }
    }
}

// MARK: - Editor

struct ConditionSetEditor: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: ConditionSetModel
    var showTitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showTitle {
                HStack {
                    ConditionSourceTitle(key: model.key)
                    Spacer()
                    saveBar
                }
                if let s = model.key.meta?.summary { Text(s + ".").font(.caption).foregroundStyle(Wow.muted) }
            } else {
                HStack { Spacer(); saveBar }
            }
            if model.rows.isEmpty {
                Text("No conditions — this always applies.").foregroundStyle(Wow.muted)
            }
            ForEach(Array(model.groups.enumerated()), id: \.element) { i, g in
                if i > 0 {
                    HStack {
                        Rectangle().fill(Wow.goldDark).frame(height: 1)
                        Text("OR").font(Wow.font(12)).foregroundStyle(Wow.gold)
                        Rectangle().fill(Wow.goldDark).frame(height: 1)
                    }
                }
                group(g)
            }
            HStack(spacing: 8) {
                Button { model.add(group: (model.groups.last ?? -1) + 1) } label: {
                    Label(model.rows.isEmpty ? "Add Condition" : "Add OR Alternative", systemImage: "plus")
                }
                .help("Another set of conditions; it's enough when all conditions of any one set are true")
            }
            .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.25)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(model.isDirty ? Color.orange.opacity(0.7) : Wow.goldDark.opacity(0.6)))
        .task { if model.schema == nil, let db = app.db { await model.load(db) } }
    }

    @ViewBuilder
    private var saveBar: some View {
        if model.isDirty {
            HStack(spacing: 8) {
                Badge(text: "UNSAVED", color: .orange)
                Button("Revert") { model.revert() }.buttonStyle(WowSecondaryButtonStyle())
                Button("Save") { Task { await model.save(app: app, label: sourceLabel) } }
                    .buttonStyle(WowButtonStyle()).disabled(model.saving)
            }
            .controlSize(.small)
        }
    }

    private var sourceLabel: String {
        "\(model.key.meta?.name ?? "type \(model.key.type)") \(model.key.group)/\(model.key.entry)/\(model.key.sourceId)"
    }

    private func group(_ g: Int64) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.groups.count > 1 ? "When all of these are true:" : "Only when all of these are true:")
                .font(.caption).foregroundStyle(Wow.muted)
            ForEach(model.rows.filter { model.int($0, "ElseGroup") == g }) { row in conditionRow(row) }
            Button { model.add(group: g) } label: { Label("And…", systemImage: "plus") }
                .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
        }
        .padding(.leading, 4)
    }

    private func conditionRow(_ row: RelatedRow) -> some View {
        let typeID = model.int(row, "ConditionTypeOrReference")
        let t = ConditionMeta.type(typeID)
        let negative = model.int(row, "NegativeCondition") != 0
        let targets = model.key.meta?.targets ?? ["the player", "the object"]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("NOT", isOn: Binding(get: { negative }, set: { model.binding(row.id, "NegativeCondition").wrappedValue = .integer($0 ? 1 : 0) }))
                    .toggleStyle(.button).controlSize(.small)
                    .tint(.red)
                    .help("Turn the condition around: true when it is NOT met")
                if targets.count > 1 {
                    Picker("", selection: Binding(get: { model.int(row, "ConditionTarget") },
                                                  set: { model.binding(row.id, "ConditionTarget").wrappedValue = .integer($0) })) {
                        ForEach(Array(targets.enumerated()), id: \.offset) { i, n in Text(n.capitalizedFirst).tag(Int64(i)) }
                    }
                    .labelsHidden().fixedSize()
                } else {
                    Text(targets[0].capitalizedFirst).foregroundStyle(Wow.cream)
                }
                Menu {
                    ForEach(["Player", "Quest", "Place", "Unit", "World"], id: \.self) { cat in
                        Section(cat) {
                            ForEach(ConditionMeta.types.filter { $0.category == cat }, id: \.id) { ct in
                                Button(ct.name) { model.binding(row.id, "ConditionTypeOrReference").wrappedValue = .integer(ct.id) }
                            }
                        }
                    }
                } label: {
                    Text(t?.name ?? (typeID < 0 ? "Shared set \(-typeID)" : "Condition \(typeID)"))
                }
                .fixedSize()
                Spacer()
                Button(role: .destructive) { model.remove(row.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Remove this condition")
            }
            HStack(alignment: .top, spacing: 12) {
                ForEach(0..<3, id: \.self) { i in
                    let param: ConditionMeta.Param? = t.map { $0.values[i] } ?? (typeID == 0 ? nil : ConditionMeta.Param("Value \(i + 1)"))
                    if let param {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(param.label).font(.caption).foregroundStyle(Wow.muted)
                            FieldControl(spec: FieldSpec("ConditionValue\(i + 1)", param.label, param.kind),
                                         column: model.schema?.column("ConditionValue\(i + 1)"),
                                         value: model.binding(row.id, "ConditionValue\(i + 1)"), compact: true)
                                .frame(minWidth: minWidth(param.kind), alignment: .leading)
                        }
                    }
                }
            }
            Text(sentence(row, t, negative: negative, target: targets[min(targets.count - 1, Int(model.int(row, "ConditionTarget")))]))
                .font(.callout.italic()).foregroundStyle(Wow.goldSoft)
            if model.key.type == 17 {
                HStack(spacing: 12) {
                    labeled("Error type", "ErrorType", row)
                    labeled("Error text ID", "ErrorTextId", row)
                }
            }
            HStack {
                Text("Comment").font(.caption).foregroundStyle(Wow.muted)
                TextField("", text: Binding(get: { model.rows.first { $0.id == row.id }?.values[model.col("Comment")]?.string ?? "" },
                                            set: { model.binding(row.id, "Comment").wrappedValue = .text($0) }))
                    .textFieldStyle(.roundedBorder).controlSize(.small)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.25)))
    }

    private func labeled(_ label: String, _ c: String, _ row: RelatedRow) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(Wow.muted)
            IntegerField(value: model.binding(row.id, c), width: 70)
        }
    }

    private func minWidth(_ k: FieldKind) -> CGFloat {
        switch k {
        case .reference, .dbc: return 260
        case .flags: return 200
        case .enumeration: return 160
        default: return 90
        }
    }

    /// "The player has NOT turned in Quest X"
    private func sentence(_ row: RelatedRow, _ t: ConditionMeta.ConditionType?, negative: Bool, target: String) -> String {
        guard let t else { return "" }
        var s = t.sentence
        for i in 0..<3 {
            let v = model.int(row, "ConditionValue\(i + 1)")
            let text: String
            switch t.values[i]?.kind {
            case .reference(let k)?: text = app.names.name(k, abs(v)).map { $0.isEmpty ? "#\(v)" : "“\($0)”" } ?? "#\(v)"
            case .dbc(let l)?: text = app.dbcName(l, v).map { "“\($0)”" } ?? "#\(v)"
            case .enumeration(let e)?: text = e.name(for: v) ?? "\(v)"
            case .flags(let f)?: text = f.bits.filter { UInt64(truncatingIfNeeded: v) & $0.0 != 0 }.map(\.1).joined(separator: " or ").nilIfEmpty ?? "none"
            case .bool?: text = v != 0 ? "yes" : "no"
            default: text = "\(v)"
            }
            s = s.replacingOccurrences(of: "{\(i + 1)}", with: text)
        }
        let verb = negative ? s.negated : s
        return "\(target.capitalizedFirst) \(verb)."
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    var nilIfEmpty: String? { isEmpty ? nil : self }
    /// "has the aura X" → "does NOT have the aura X"; "is in …" → "is NOT in …"
    var negated: String {
        for (a, b) in [("has ", "does NOT have "), ("is ", "is NOT "), ("carries ", "does NOT carry "), ("knows ", "does NOT know "),
                       ("world state ", "NOT: world state "), ("game event ", "NOT: game event "), ("instance data ", "NOT: instance data "),
                       ("realm first ", "NOT: realm first ")] where hasPrefix(a) {
            return b + dropFirst(a.count)
        }
        return "NOT " + self
    }
}

// MARK: - New source

/// Pick what the new conditions belong to.
struct NewConditionSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var key: ConditionKey
    var lockedType = false
    let create: (ConditionKey) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Conditions").font(Wow.font(20)).foregroundStyle(Wow.gold)
            Picker("Applies to", selection: $key.type) {
                ForEach(ConditionMeta.sources, id: \.id) { Text($0.name).tag($0.id) }
            }
            .disabled(lockedType)
            if let m = key.meta {
                Text(m.summary + ".").font(.callout).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
                if let g = m.group { field(g, \.group) }
                if let e = m.entry { field(e, \.entry) }
                if let s = m.sourceId { field(s, \.sourceId) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(WowSecondaryButtonStyle())
                Button("Create") { create(key); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(WowButtonStyle())
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(WowBackground())
    }

    private func field(_ p: ConditionMeta.Param, _ kp: WritableKeyPath<ConditionKey, Int64>) -> some View {
        HStack {
            Text(p.label).frame(width: 140, alignment: .leading).foregroundStyle(Wow.cream)
            FieldControl(spec: FieldSpec("v", p.label, p.kind), column: nil,
                         value: Binding(get: { .integer(key[keyPath: kp]) }, set: { key[keyPath: kp] = $0.int ?? 0 }))
        }
    }
}

// MARK: - Conditions page

struct ConditionsView: View {
    @Environment(AppModel.self) private var app
    @State private var typeFilter: Int64 = -1
    @State private var query = ""
    @State private var sources: [(key: ConditionKey, count: Int64, comment: String)] = []
    @State private var selected: ConditionKey?
    @State private var models: [ConditionKey: ConditionSetModel] = [:]
    @State private var creating = false

    var body: some View {
        SplitPane(.leading, key: "conditions.list", defaultWidth: 380, minWidth: 300, maxWidth: 560) {
            ScrollView {
                if let k = selected {
                    ConditionSetEditor(model: model(k)).padding(18).id(k)
                } else {
                    ContentUnavailableView("Choose conditions", systemImage: "checklist",
                                           description: Text("Conditions decide when loot drops, dialog options show, quests are offered, vendors sell an item, spells hit a target and SmartAI events run."))
                        .padding(.top, 80)
                }
            }
        } side: {
            VStack(spacing: 8) {
                HStack {
                    Text("Conditions").font(Wow.font(18)).foregroundStyle(Wow.gold)
                    Spacer()
                    Button { creating = true } label: { Label("New…", systemImage: "plus") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                }
                Picker("Applies to", selection: $typeFilter) {
                    Text("Everything").tag(Int64(-1))
                    ForEach(ConditionMeta.sources, id: \.id) { Text($0.name).tag($0.id) }
                }
                TextField("Entry, group or comment", text: $query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(sources, id: \.key) { s in
                            Button { selected = s.key } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(s.key.meta?.name ?? "Type \(s.key.type)") · \(s.key.group) / \(s.key.entry)\(s.key.sourceId != 0 ? " / \(s.key.sourceId)" : "")")
                                        .foregroundStyle(selected == s.key ? Wow.gold : Wow.cream).lineLimit(1)
                                    Text("\(s.count) condition\(s.count == 1 ? "" : "s")\(s.comment.isEmpty ? "" : " · \(s.comment)")")
                                        .font(.caption).foregroundStyle(Wow.muted).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 3).padding(.horizontal, 6)
                                .background(RoundedRectangle(cornerRadius: 4).fill(selected == s.key ? Wow.red.opacity(0.35) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Text(sources.count >= 500 ? "First 500 — filter to narrow down" : "\(sources.count) sets").font(.caption).foregroundStyle(Wow.muted)
            }
            .padding(10)
        }
        .task(id: "\(typeFilter)|\(query)") { await search() }
        .sheet(isPresented: $creating) {
            NewConditionSourceSheet(key: ConditionKey(type: typeFilter >= 0 ? typeFilter : 15, group: 0, entry: 0, sourceId: 0)) { k in
                let m = model(k)
                Task {
                    if let db = app.db { await m.load(db) }
                    if m.rows.isEmpty { m.add(group: 0) }
                    selected = k
                }
            }
        }
    }

    private func model(_ k: ConditionKey) -> ConditionSetModel {
        if let m = models[k] { return m }
        let m = ConditionSetModel(key: k)
        models[k] = m
        return m
    }

    private func search() async {
        try? await Task.sleep(for: .milliseconds(200))
        guard let db = app.db, !Task.isCancelled else { return }
        var w: [String] = []
        if typeFilter >= 0 { w.append("`SourceTypeOrReferenceId` = \(typeFilter)") }
        let q = query.trimmingCharacters(in: .whitespaces)
        if let n = Int64(q) { w.append("(`SourceGroup` = \(n) OR `SourceEntry` = \(n) OR `ConditionValue1` = \(n))") }
        else if !q.isEmpty { w.append("`Comment` LIKE \(SQLValue.text("%\(q)%").sqlLiteral)") }
        let sql = """
            SELECT `SourceTypeOrReferenceId`, `SourceGroup`, `SourceEntry`, `SourceId`, COUNT(*), MAX(`Comment`) FROM `conditions`
            \(w.isEmpty ? "" : "WHERE " + w.joined(separator: " AND "))
            GROUP BY 1, 2, 3, 4 ORDER BY 1, 2, 3, 4 LIMIT 500
            """
        let r = (try? await db.query(sql).rows) ?? []
        sources = r.map { (ConditionKey(type: $0[0].int ?? 0, group: $0[1].int ?? 0, entry: $0[2].int ?? 0, sourceId: $0[3].int ?? 0), $0[4].int ?? 0, $0[5].string) }
    }
}

// MARK: - Record tab

/// The conditions that belong to a creature, item, quest or game object, with shortcuts to add new ones.
struct RecordConditionsView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    @State private var sets: [ConditionSetModel] = []
    @State private var loaded = false
    @State private var newKey: ConditionKey?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Conditions decide when this \(model.def.kind.singular.lowercased()) applies: drops, dialog, vendor items, quest offers, SmartAI events.")
                        .font(.callout).foregroundStyle(Wow.muted)
                    Spacer()
                    Menu { addMenu } label: { Label("Add…", systemImage: "plus") }.fixedSize()
                }
                if !loaded { ProgressView() }
                else if sets.isEmpty { Text("No conditions yet.").foregroundStyle(Wow.muted) }
                ForEach(sets) { s in ConditionSetEditor(model: s) }
            }
            .padding(18)
        }
        .task(id: model.saveCount) { await load() }
        .sheet(item: Binding(get: { newKey.map(IdentifiedKey.init) }, set: { newKey = $0?.key })) { k in
            NewConditionSourceSheet(key: k.key, lockedType: true) { key in
                Task {
                    let m = ConditionSetModel(key: key)
                    if let db = app.db { await m.load(db) }
                    if m.rows.isEmpty { m.add(group: 0) }
                    if !sets.contains(where: { $0.key == key }) { sets.insert(m, at: 0) }
                }
            }
        }
    }

    private struct IdentifiedKey: Identifiable { let key: ConditionKey; var id: ConditionKey { key } }

    private var E: Int64 { model.recordID }

    @ViewBuilder
    private var addMenu: some View {
        switch model.def.kind {
        case .creature:
            let loot = model.value("lootid").int ?? 0, menu = model.value("gossip_menu_id").int ?? 0
            Button("A loot item drops only if…") { newKey = ConditionKey(type: 1, group: loot > 0 ? loot : E, entry: 0, sourceId: 0) }
            Button("A dialog option shows only if…") { newKey = ConditionKey(type: 15, group: menu, entry: 0, sourceId: 0) }
            Button("A dialog text shows only if…") { newKey = ConditionKey(type: 14, group: menu, entry: 0, sourceId: 0) }
            Button("A vendor item is sold only if…") { newKey = ConditionKey(type: 23, group: E, entry: 0, sourceId: 0) }
            Button("A SmartAI event runs only if…") { newKey = ConditionKey(type: 22, group: 1, entry: E, sourceId: 0) }
            Button("Can be ridden (vehicle) only if…") { newKey = ConditionKey(type: 16, group: 0, entry: E, sourceId: 0) }
        case .item:
            Button("Drops from a creature only if…") { newKey = ConditionKey(type: 1, group: 0, entry: E, sourceId: 0) }
            Button("Is sold by a vendor only if…") { newKey = ConditionKey(type: 23, group: 0, entry: E, sourceId: 0) }
            Button("Something inside it drops only if…") { newKey = ConditionKey(type: 5, group: E, entry: 0, sourceId: 0) }
        case .quest:
            Button("Is offered only if…") { newKey = ConditionKey(type: 19, group: 0, entry: E, sourceId: 0) }
        case .gameObject:
            Button("A loot item drops only if…") { newKey = ConditionKey(type: 4, group: model.value("Data1").int ?? 0, entry: 0, sourceId: 0) }
            Button("A SmartAI event runs only if…") { newKey = ConditionKey(type: 22, group: 1, entry: E, sourceId: 1) }
        }
    }

    private func load() async {
        guard let db = app.db else { return }
        var w: [String] = []
        switch model.def.kind {
        case .creature:
            let loot = model.value("lootid").int ?? 0, menu = model.value("gossip_menu_id").int ?? 0
            if loot > 0 { w.append("(`SourceTypeOrReferenceId` = 1 AND `SourceGroup` = \(loot))") }
            if menu > 0 { w.append("(`SourceTypeOrReferenceId` IN (14, 15) AND `SourceGroup` = \(menu))") }
            w.append("(`SourceTypeOrReferenceId` IN (18, 21, 23) AND `SourceGroup` = \(E))")
            w.append("(`SourceTypeOrReferenceId` = 16 AND `SourceEntry` = \(E))")
            w.append("(`SourceTypeOrReferenceId` = 22 AND `SourceId` = 0 AND `SourceEntry` = \(E))")
            if let sk = model.value("skinloot").int, sk > 0 { w.append("(`SourceTypeOrReferenceId` = 11 AND `SourceGroup` = \(sk))") }
        case .item:
            w.append("(`SourceTypeOrReferenceId` IN (1,2,3,4,5,6,7,8,9,10,11,12,23,28) AND `SourceEntry` = \(E))")
            w.append("(`SourceTypeOrReferenceId` = 5 AND `SourceGroup` = \(E))")
        case .quest:
            w.append("(`SourceTypeOrReferenceId` = 19 AND `SourceEntry` = \(E))")
            w.append("(`ConditionTypeOrReference` IN (8, 9, 14, 28, 43, 47, 48) AND `ConditionValue1` = \(E))")
        case .gameObject:
            if let d = model.value("Data1").int, d > 0, [3, 25].contains(model.value("type").int ?? -1) {
                w.append("(`SourceTypeOrReferenceId` = 4 AND `SourceGroup` = \(d))")
            }
            w.append("(`SourceTypeOrReferenceId` = 22 AND `SourceId` = 1 AND `SourceEntry` = \(E))")
        }
        let sql = "SELECT DISTINCT `SourceTypeOrReferenceId`, `SourceGroup`, `SourceEntry`, `SourceId` FROM `conditions` WHERE \(w.joined(separator: " OR ")) ORDER BY 1, 2, 3, 4 LIMIT 80"
        let keys = ((try? await db.query(sql).rows) ?? []).map { ConditionKey(type: $0[0].int ?? 0, group: $0[1].int ?? 0, entry: $0[2].int ?? 0, sourceId: $0[3].int ?? 0) }
        var out: [ConditionSetModel] = []
        for k in keys {
            let m = sets.first { $0.key == k } ?? ConditionSetModel(key: k)
            if m.schema == nil { await m.load(db) }
            out.append(m)
        }
        sets = out
        loaded = true
    }
}
