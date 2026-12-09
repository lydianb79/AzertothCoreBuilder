import SwiftUI

struct SmartScriptView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    @Bindable var smart: SmartScriptModel

    @State private var current: ScriptKey?
    @State private var selection: UUID?

    private var isCreature: Bool { model.def.kind == .creature }
    private var aiName: String { model.value("AIName").string }
    private var texts: [Int64: [String]]? { model.textGroups }

    var body: some View {
        SplitPane(.trailing, key: "smart.inspector", defaultWidth: 380, minWidth: 320, maxWidth: 560, mainMinWidth: 380) {
            VStack(spacing: 0) {
                toolbar
                Divider()
                let issues = smart.issues(aiName: aiName, texts: texts, isCreature: isCreature)
                if !issues.isEmpty { issueBanner(issues) }
                rules
            }
            .frame(maxHeight: .infinity, alignment: .top)
        } side: {
            Group {
                if let id = selection, smart.rows.contains(where: { $0.id == id }) {
                    SmartRuleInspector(model: model, smart: smart, rowID: id, isActionList: key.isActionList)
                        .id(id)
                } else {
                    EmptyStateView(symbol: "cursorarrow.click.2", title: "Select a rule",
                                   message: "Each rule is: WHEN something happens → DO an action → ON a target.")
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var key: ScriptKey { current ?? smart.mainKey }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            Picker("", selection: Binding(get: { key }, set: { current = $0; selection = nil })) {
                ForEach(smart.scripts, id: \.self) { k in
                    Text(k.isActionList ? "Action List \(String(k.entry))" : "Main Script").tag(k)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Timed action lists (source_type 9) are run by the \"Run Timed Action List\" action")

            if key.isActionList {
                Button(role: .destructive) {
                    smart.removeScript(key); current = nil; selection = nil
                } label: { Image(systemName: "trash") }
                .help("Delete this action list")
            }
            Spacer()
            Menu {
                Button { addBlank() } label: { Label("Blank Rule", systemImage: "plus") }
                if !key.isActionList {
                    Divider()
                    Section("Templates") {
                        ForEach(SmartMeta.templates) { t in
                            Button { add(t.values) } label: { Label(t.title, systemImage: t.icon) }
                        }
                    }
                }
            } label: { Label("Add Rule", systemImage: "plus") }
            .fixedSize()

            Menu {
                Button("New Timed Action List") {
                    let k = smart.addActionList(); current = k
                    selection = smart.rows(for: k).first?.id
                }
                Button("Renumber IDs") { smart.renumber(key) }
                Button("Clear Comments (regenerate on save)") {
                    for r in smart.rows(for: key) { smart.binding(r.id, "comment").wrappedValue = .text("") }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(10)
    }

    private func addBlank() {
        if smart.rows(for: smart.mainKey).isEmpty { enableAIIfEmpty() }
        selection = smart.addRow(to: key, values: key.isActionList ? ["event_type": .integer(0)] : ["event_type": .integer(4), "action_type": .integer(11), "target_type": .integer(2)])
    }

    private func add(_ values: [String: SQLValue]) {
        enableAIIfEmpty()
        selection = smart.addRow(to: key, values: values)
    }

    private func enableAIIfEmpty() {
        if aiName.isEmpty { model.binding("AIName").wrappedValue = .text(isCreature ? "SmartAI" : "SmartGameObjectAI") }
    }

    // MARK: Issues

    private func issueBanner(_ issues: [SmartIssue]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(issues.prefix(5)) { issue in
                HStack(spacing: 8) {
                    Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(issue.severity == .error ? .red : .orange)
                    Text(issue.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if let fix = issue.fix { fixButton(fix) }
                    if let r = issue.row { Button("Show") { selectRow(r) }.controlSize(.small) }
                }
            }
            if issues.count > 5 { Text("+ \(issues.count - 5) more").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(10)
        .background(Color.orange.opacity(0.08))
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private func fixButton(_ fix: SmartIssue.Fix) -> some View {
        switch fix {
        case .enableAI:
            Button("Set AIName") { model.binding("AIName").wrappedValue = .text(isCreature ? "SmartAI" : "SmartGameObjectAI") }
                .controlSize(.small).buttonStyle(WowButtonStyle())
        case .createText(let g):
            if let spec = model.def.related.first(where: { $0.id == "texts" }) {
                Button("Add Text") {
                    model.addRelatedRow(spec, prefill: ["GroupID": .integer(g), "Text": .text("…")])
                    app.show(.info, "Added a line to group \(g) — edit it in the Texts tab")
                }.controlSize(.small)
            }
        case .linkToEvent61(let id):
            Button("Make Linked") { smart.setType(id, .event, 61) }.controlSize(.small)
        }
    }

    private func selectRow(_ id: UUID) {
        if let r = smart.rows.first(where: { $0.id == id }) { current = smart.key(r) }
        selection = id
    }

    // MARK: Rules list

    /// Display order: top-level rules by id, each followed by its link chain.
    private func ordered(_ rows: [RelatedRow]) -> [(RelatedRow, Int)] {
        let byID = Dictionary(rows.map { (smart.int($0, "id"), $0) }, uniquingKeysWith: { a, _ in a })
        let linkedIDs = Set(rows.map { smart.int($0, "link") }.filter { $0 != 0 })
        var out: [(RelatedRow, Int)] = []
        var placed = Set<UUID>()
        for r in rows where !(linkedIDs.contains(smart.int(r, "id")) && smart.int(r, "event_type") == 61) || key.isActionList {
            guard !placed.contains(r.id) else { continue }
            out.append((r, 0)); placed.insert(r.id)
            var next = smart.int(r, "link"), depth = 1
            while next != 0, let child = byID[next], !placed.contains(child.id), depth < 20 {
                out.append((child, depth)); placed.insert(child.id)
                next = smart.int(child, "link"); depth += 1
            }
        }
        for r in rows where !placed.contains(r.id) { out.append((r, 0)) }
        return out
    }

    private var rules: some View {
        let rows = smart.rows(for: key)
        return Group {
            if rows.isEmpty {
                VStack(spacing: 14) {
                    EmptyStateView(symbol: "brain.head.profile", title: "No SmartAI rules yet",
                                   message: "Give this \(model.def.kind.singular.lowercased()) behaviour: cast spells, talk, summon helpers, react to quests — no C++ needed.")
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(SmartMeta.templates.prefix(5)) { t in
                            Button { add(t.values) } label: { Label(t.title, systemImage: t.icon).frame(maxWidth: .infinity, alignment: .leading) }
                                .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: 380)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(ordered(rows), id: \.0.id) { row, depth in
                            SmartRuleCard(smart: smart, row: row, depth: depth, texts: texts, isActionList: key.isActionList,
                                          isSelected: selection == row.id)
                                .onTapGesture { selection = row.id }
                                .contextMenu {
                                    if !key.isActionList {
                                        Button("Add Linked Action") { selection = smart.addLinked(to: row.id) }
                                    }
                                    Button("Duplicate") { selection = smart.duplicate(row.id) }
                                    Divider()
                                    Button("Delete", role: .destructive) {
                                        smart.remove(row.id)
                                        if selection == row.id { selection = nil }
                                    }
                                }
                        }
                    }
                    .padding(12)
                }
            }
        }
    }
}

// MARK: - Card

struct SmartRuleCard: View {
    @Environment(AppModel.self) private var app
    let smart: SmartScriptModel
    let row: RelatedRow
    let depth: Int
    let texts: [Int64: [String]]?
    let isActionList: Bool
    let isSelected: Bool

    var body: some View {
        let isLinked = smart.int(row, "event_type") == 61 && !isActionList
        HStack(alignment: .top, spacing: 0) {
            if depth > 0 {
                Image(systemName: "arrow.turn.down.right")
                    .foregroundStyle(.tertiary)
                    .frame(width: CGFloat(18 * depth), alignment: .trailing)
                    .padding(.top, 12).padding(.trailing, 6)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(verbatim: "#\(smart.int(row, "id"))").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(.secondary)
                    meta
                    Spacer()
                    if smart.int(row, "link") != 0 {
                        Label("→ #\(String(smart.int(row, "link")))", systemImage: "link").font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                    }
                }
                if !isLinked {
                    line("bolt.fill", .orange, isActionList ? "AFTER" : "WHEN", SmartDescribe.event(smart, row, app: app))
                }
                line("play.fill", .blue, isLinked ? "THEN" : "DO", SmartDescribe.action(smart, row, texts: texts, app: app))
                line("scope", .green, "ON", SmartDescribe.target(smart, row, app: app))
                let c = row.values["comment"]?.string ?? ""
                if !c.isEmpty {
                    Text(c).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isSelected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder private var meta: some View {
        let phase = smart.int(row, "event_phase_mask"), chance = smart.int(row, "event_chance"), flags = smart.int(row, "event_flags")
        if phase != 0 {
            Badge(text: SmartMeta.phaseMask.summary(for: phase).replacingOccurrences(of: "Phase ", with: "P"), color: .purple)
        }
        if chance != 100 { Badge(text: "\(chance)%", color: chance == 0 ? .red : .orange) }
        if flags & 1 != 0 { Badge(text: "once", color: .blue) }
        if flags & 0x1E != 0 { Badge(text: "difficulty", color: .teal) }
    }

    private func line(_ icon: String, _ color: Color, _ label: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(label, systemImage: icon)
                .labelStyle(.titleAndIcon)
                .font(.caption2.weight(.heavy))
                .foregroundStyle(color)
                .frame(width: 64, alignment: .leading)
            Text(text).font(.callout).lineLimit(2)
        }
    }
}

// MARK: - Inspector

struct SmartRuleInspector: View {
    @Environment(AppModel.self) private var app
    let model: RecordEditorModel
    let smart: SmartScriptModel
    let rowID: UUID
    let isActionList: Bool
    @State private var collapsed: Set<String> = []

    private func b(_ c: String) -> Binding<SQLValue> { smart.binding(rowID, c) }
    private var row: RelatedRow? { smart.rows.first { $0.id == rowID } }

    var body: some View {
        if let row, let schema = smart.schema {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    eventCard(row, schema)
                    part(.action, row, schema)
                    part(.target, row, schema)
                    advanced(row, schema)
                }
                .padding(14)
            }
        }
    }

    private func typeValue(_ c: SmartDef.Category, _ row: RelatedRow) -> Int64 {
        switch c {
        case .event: return smart.int(row, "event_type")
        case .action: return smart.int(row, "action_type")
        case .target: return smart.int(row, "target_type")
        }
    }

    @ViewBuilder
    private func eventCard(_ row: RelatedRow, _ schema: TableSchema) -> some View {
        if isActionList {
            VStack(alignment: .leading, spacing: 10) {
                header("AFTER", "timer", .orange)
                Text("Delay before this step, counted from the previous one.").font(.caption).foregroundStyle(.secondary)
                paramGrid([FieldSpec("event_param1", "Delay Min", .milliseconds), FieldSpec("event_param2", "Delay Max", .milliseconds)], schema)
            }
            .card(padding: 12)
        } else {
            part(.event, row, schema)
        }
    }

    private func part(_ c: SmartDef.Category, _ row: RelatedRow, _ schema: TableSchema) -> some View {
        let t = typeValue(c, row)
        let def = SmartMeta.def(c, t)
        let (title, icon, color): (String, String, Color) = {
            switch c {
            case .event: return ("WHEN", "bolt.fill", .orange)
            case .action: return ("DO", "play.fill", .blue)
            case .target: return ("ON", "scope", .green)
            }
        }()
        return VStack(alignment: .leading, spacing: 10) {
            header(title, icon, color)
            SmartTypePicker(category: c, value: t) { smart.setType(rowID, c, $0) }
            if let def {
                if !def.doc.isEmpty {
                    Text(def.fullConstant + " — " + def.doc)
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let specs = def.params.compactMap { $0 }
                if !specs.isEmpty { paramGrid(specs, schema) }
                if c == .action && [1, 84].contains(t), let texts = model.textGroups?[smart.int(row, "action_param1")] {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(texts.indices, id: \.self) { i in
                            Text("“\(texts[i])”").font(.callout).italic().foregroundStyle(.secondary)
                        }
                    }
                }
                if c == .action && (t == 53 || t == 232) {
                    SmartPathButton(model: model, smart: smart, rowID: rowID, action: t)
                }
                if c == .target && (t == 8 || [69, 97].contains(smart.int(row, "action_type"))) {
                    paramGrid(["target_x", "target_y", "target_z", "target_o"].map { FieldSpec($0, $0.replacingOccurrences(of: "target_", with: "").uppercased(), .decimal) }, schema)
                }
            }
        }
        .card(padding: 12)
    }

    private func advanced(_ row: RelatedRow, _ schema: TableSchema) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header("OPTIONS", "slider.horizontal.3", .secondary)
            if !isActionList {
                HStack {
                    Text("Chance").foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                    Slider(value: Binding(get: { Double(smart.int(row, "event_chance")) }, set: { b("event_chance").wrappedValue = .integer(Int64($0)) }), in: 0...100, step: 1)
                    Text("\(smart.int(row, "event_chance"))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                paramGrid([
                    FieldSpec("event_phase_mask", "Phases", .flags(SmartMeta.phaseMask), help: "Only runs in these event phases (none = always)"),
                    FieldSpec("event_flags", "Flags", .flags(SmartMeta.eventFlags)),
                    FieldSpec("link", "Link to #", .integer, help: "Runs the rule with this id immediately after this one (its event must be \"Linked\")"),
                ], schema)
            }
            paramGrid([FieldSpec("comment", "Comment", .text, help: "Leave empty to generate \"Name - Event - Action\" on save")], schema)
            HStack {
                Button { if let id = smart.duplicate(rowID) { _ = id } } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                if !isActionList {
                    Button { _ = smart.addLinked(to: rowID) } label: { Label("Add Linked", systemImage: "link.badge.plus") }
                }
                Spacer()
                Button(role: .destructive) { smart.remove(rowID) } label: { Label("Delete", systemImage: "trash") }
            }
            .controlSize(.small)
        }
        .card(padding: 12)
    }

    private func header(_ t: String, _ icon: String, _ color: Color) -> some View {
        Label(t, systemImage: icon).font(.caption.weight(.heavy)).foregroundStyle(color)
    }

    private func paramGrid(_ specs: [FieldSpec], _ schema: TableSchema) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            ForEach(specs) { s in
                GridRow {
                    Text(s.label)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(minWidth: 90, alignment: .trailing)
                        .gridColumnAlignment(.trailing)
                        .help((s.help.map { $0 + "\n" } ?? "") + "Column: \(s.column)")
                    FieldControl(spec: s, column: schema.column(s.column), value: b(s.column))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

// MARK: - Type picker

struct SmartTypePicker: View {
    let category: SmartDef.Category
    let value: Int64
    let onPick: (Int64) -> Void
    @State private var show = false
    @State private var query = ""

    var body: some View {
        let def = SmartMeta.def(category, value)
        Button { show = true } label: {
            HStack {
                Text(def?.name ?? "Unknown (\(value))").fontWeight(.semibold)
                Text(verbatim: "\(value)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $show, arrowEdge: .leading) { list }
    }

    private var filtered: [SmartDef] {
        let all = SmartMeta.defs(category)
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all.filter { !$0.deprecated } }
        return all.filter { $0.name.lowercased().contains(q) || $0.constant.lowercased().contains(q) || String($0.id) == q || $0.doc.lowercased().contains(q) }
    }

    private var list: some View {
        VStack(spacing: 0) {
            TextField("Search \(category.rawValue)s", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(10)
            let groups = Dictionary(grouping: filtered, by: \.group)
            List {
                ForEach(groups.keys.sorted(), id: \.self) { g in
                    Section(g) {
                        ForEach(groups[g]!.sorted { $0.name < $1.name }) { d in
                            Button {
                                onPick(d.id); show = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(d.name).foregroundStyle(d.deprecated ? .secondary : .primary)
                                        if !d.doc.isEmpty {
                                            Text(d.doc).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Text(verbatim: "\(d.id)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                                    if d.id == value { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
        .frame(width: 440, height: 480)
    }
}


// MARK: - Path button (actions 53 / 232)

struct SmartPathButton: View {
    @Environment(AppModel.self) private var app
    let model: RecordEditorModel
    let smart: SmartScriptModel
    let rowID: UUID
    let action: Int64
    @State private var request: Request?

    struct Request: Identifiable { let id = UUID(); let table: PathTable; let pathID: Int64; let context: PathContext }

    /// Which param holds the path id, and which table it lives in.
    private var target: (column: String, table: PathTable) {
        guard let r = smart.rows.first(where: { $0.id == rowID }) else { return ("action_param2", .smart) }
        if action == 53 { return ("action_param2", .smart) }
        return ("action_param1", smart.int(r, "action_param3") == 1 ? .smart : .waypointData)
    }

    var body: some View {
        let pathID = smart.binding(rowID, target.column).wrappedValue.int ?? 0
        HStack {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(.green)
            Text(pathID == 0 ? "No path set" : "\(target.table.table) \(String(pathID))").font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button(pathID == 0 ? "Create Path…" : "Edit Path…") { Task { await open(pathID) } }.controlSize(.small)
        }
        .sheet(item: $request) { req in
            WaypointEditorSheet(table: req.table, initialID: req.pathID, context: req.context) { saved in
                smart.binding(rowID, target.column).wrappedValue = .integer(saved)
            }
        }
    }

    private func open(_ existing: Int64) async {
        guard let db = app.db else { return }
        let t = target.table
        var id = existing
        if id == 0 {
            // Escort paths conventionally use the creature entry; otherwise use the custom ranges.
            id = t == .smart
                ? await CustomRanges.preferred(model.recordID, table: t.table, column: t.idColumn, fallback: CustomRanges.escortPath, db: db)
                : await CustomRanges.preferred(0, table: t.table, column: t.idColumn, fallback: CustomRanges.movementPath, db: db)
        }
        var ctx = PathContext(title: "\(model.displayName) — \(t.title)")
        let ce = SQL.ident(await db.spawnEntryColumn("creature"))
        if model.def.kind == .creature,
           let r = try? await db.query("SELECT `guid`, `map`, `position_x`, `position_y` FROM `creature` WHERE \(ce) = \(model.recordID) LIMIT 40") {
            ctx.map = r.rows.first?[1].int ?? 0
            for (i, row) in r.rows.enumerated() where row[1].int == ctx.map {
                ctx.markers.append(.init(x: row[2].double ?? 0, y: row[3].double ?? 0, label: "Spawn \(row[0].string)", isPrimary: i == 0))
            }
        }
        request = Request(table: t, pathID: id, context: ctx)
    }
}
