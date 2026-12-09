import SwiftUI

struct ListRow: Identifiable, Hashable {
    let id: Int64
    let name: String
    let subtitle: String
    let extras: [String: SQLValue]
}

enum ListFilter: String, CaseIterable {
    case all = "All"
    case custom = "Custom"
    case stock = "Stock"
}

/// Header-click sorting: the table only reports which column and direction; the database sorts.
struct ColumnSort: SortComparator, Hashable {
    var column: String
    var order: SortOrder = .forward
    func compare(_ a: ListRow, _ b: ListRow) -> ComparisonResult { .orderedSame }
}

@MainActor
@Observable
final class EntityListModel {
    let def: EntityDefinition
    @ObservationIgnored let app: AppModel
    var query = ""
    var filter: ListFilter = .all
    var sort: [ColumnSort]
    var active: [String: ActiveFilter] = [:]
    let filterDefs: [ListFilterDef]
    /// QuestSortID zone → number of quests (for the quest zone filter)
    var questZones: [Int64: Int] = [:]
    var rows: [ListRow] = []
    var total: Int64 = 0
    var isLoading = false
    var canLoadMore = false
    var error: String?
    private let pageSize = 300
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(def: EntityDefinition, app: AppModel) {
        self.def = def
        self.app = app
        sort = [ColumnSort(column: def.primaryKey)]
        filterDefs = ListFilterDef.filters(for: def.kind)
    }

    func scheduleReload(immediate: Bool = false) {
        searchTask?.cancel()
        searchTask = Task {
            if !immediate { try? await Task.sleep(for: .milliseconds(220)) }
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    /// Extra columns needed for the second line of each row.
    private var detailColumns: [String] {
        switch def.kind {
        case .creature: return ["rank", "maxlevel"]
        case .item: return ["Quality", "displayid", "class", "subclass", "InventoryType"]
        case .quest: return ["QuestSortID", "QuestInfoID"]
        case .gameObject: return ["type"]
        }
    }

    var whereClause: String {
        var parts: [String] = []
        let pk = SQL.ident(def.primaryKey), name = SQL.ident(def.nameColumn)
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            if let id = Int64(q) {
                parts.append("(\(pk) = \(id) OR \(name) LIKE \(SQL.quote("%\(q)%")))")
            } else {
                var cond = "\(name) LIKE \(SQL.quote("%\(SQL.likeEscape(q))%"))"
                if let sub = def.subtitleColumn { cond += " OR \(SQL.ident(sub)) LIKE \(SQL.quote("%\(SQL.likeEscape(q))%"))" }
                parts.append("(\(cond))")
            }
        }
        switch filter {
        case .all: break
        case .custom: parts.append(Prefs.customCondition(def.kind, column: pk))
        case .stock: parts.append("NOT (\(Prefs.customCondition(def.kind, column: pk)))")
        }
        for (_, f) in active.sorted(by: { $0.key < $1.key }) {
            if let zone = f.zone {
                let ids = app.spawnZones.entries(kind: def.kind, zone: zone)
                parts.append(ids.isEmpty ? "1=0" : "\(pk) IN (\(ids.sorted().map(String.init).joined(separator: ",")))")
            } else if !f.sql.isEmpty {
                parts.append("(\(f.sql))")
            }
        }
        return parts.isEmpty ? "1=1" : parts.joined(separator: " AND ")
    }

    private var orderClause: String {
        let s = sort.first ?? ColumnSort(column: def.primaryKey)
        let dir = s.order == .forward ? "ASC" : "DESC"
        let pk = SQL.ident(def.primaryKey)
        return s.column == def.primaryKey ? "\(pk) \(dir)" : "\(SQL.ident(s.column)) \(dir), \(pk) ASC"
    }

    func reload() async {
        generation += 1
        let gen = generation
        rows = []
        canLoadMore = false
        await loadPage(gen)
        if let db = app.db, gen == generation {
            let t = (try? await db.count(def.table, where: whereClause)) ?? 0
            if gen == generation { total = t }
        }
        if def.kind == .quest, questZones.isEmpty, let db = app.db,
           let r = try? await db.query("SELECT `QuestSortID`, COUNT(*) FROM `quest_template` WHERE `QuestSortID` > 0 GROUP BY 1") {
            questZones = Dictionary(r.rows.compactMap { row in row[0].int.map { ($0, Int(row[1].int ?? 0)) } }, uniquingKeysWith: +)
        }
    }

    func loadMore() async { await loadPage(generation) }

    private func loadPage(_ gen: Int) async {
        guard let db = app.db, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        guard let schema = try? await db.schema(def.table) else { return }
        var cols = [def.primaryKey, def.nameColumn]
        if let s = def.subtitleColumn, schema.has(s) { cols.append(s) }
        cols += def.listColumns.flatMap { [$0.column] + ($0.upper.map { [$0] } ?? []) }.filter { schema.has($0) }
        cols += detailColumns.filter { schema.has($0) }
        let select = Array(NSOrderedSet(array: cols)).compactMap { $0 as? String }.map(SQL.ident).joined(separator: ", ")
        let sql = "SELECT \(select) FROM \(SQL.ident(def.table)) WHERE \(whereClause) ORDER BY \(orderClause) LIMIT \(pageSize) OFFSET \(rows.count)"
        do {
            let r = try await db.query(sql)
            guard gen == generation else { return }   // a newer search/filter/sort replaced this one
            let page = r.dictionaries.map { d in
                ListRow(id: d[def.primaryKey]?.int ?? 0, name: d[def.nameColumn]?.string ?? "",
                        subtitle: def.subtitleColumn.flatMap { d[$0]?.string } ?? "", extras: d)
            }
            rows += page
            canLoadMore = page.count == pageSize
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Width the list needs so nothing is cut off: ID + name + the small columns.
    var preferredWidth: CGFloat {
        56 + (def.kind == .item ? 245 : 220) + def.listColumns.reduce(0) { $0 + ($1.width ?? 60) + 10 } + 26
    }
}

struct EntityWorkspace: View {
    @Environment(AppModel.self) private var app
    let kind: EntityKind

    @State private var list: EntityListModel?
    @State private var editor: RecordEditorModel?
    /// Record being loaded — the current editor stays on screen until it's ready (no flashing).
    @State private var loadingID: Int64?
    @State private var pendingSelection: Int64?
    @State private var showUnsavedAlert = false
    @AppStorage("layout.showList") private var showList = true
    @State private var showWizard = false

    var body: some View {
        HSplitView {
            if showList {
                Group {
                    if let list { EntityListView(list: list, selection: selectionBinding) }
                    else { Color.clear }
                }
                // Full height always — an empty list must not shrink the pane (and with it the whole window content)
                .frame(minWidth: list?.preferredWidth ?? 320, idealWidth: list?.preferredWidth ?? 320, maxWidth: 560, maxHeight: .infinity, alignment: .top)
            }

            Group {
                if let editor {
                    RecordEditorView(model: editor, onDuplicate: { copy in
                        Task { await copy.load(); openEditor(copy) }
                    }, onDeleted: {
                        self.editor = nil
                        app.selection[kind] = nil
                    })
                } else {
                    EmptyStateView(symbol: kind.icon, title: "No \(kind.singular) Selected",
                                   message: "Pick one from the list, or press ⌘N to create a new \(kind.singular.lowercased()).")
                }
            }
            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
        }
        .navigationTitle(kind.title)
        .navigationSubtitle(list.map { "\($0.total.formatted()) \($0.filter == .all && $0.active.isEmpty ? "" : "matching ")entries" } ?? "")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { withAnimation { showList.toggle() } } label: { Label("Toggle List", systemImage: "list.bullet.rectangle") }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                    .help("Show or hide the \(kind.title.lowercased()) list (⌥⌘L) — more room for the editor")
            }
            ToolbarItem(placement: .navigation) {
                Menu {
                    Button("Blank \(kind.singular)") { createNew() }
                        .keyboardShortcut("n", modifiers: .command)
                    if kind != .gameObject {
                        Button("Guided \(kind.singular)…") { showWizard = true }
                            .keyboardShortcut("n", modifiers: [.command, .shift])
                    }
                } label: { Label("New \(kind.singular)", systemImage: "plus") } primaryAction: {
                    if kind == .gameObject { createNew() } else { showWizard = true }
                }
                .help("New \(kind.singular.lowercased()): click for the guided wizard, or choose Blank (⌘N)")
            }
        }
        .task(id: kind) {
            let l = EntityListModel(def: kind.definition, app: app)
            list = l
            await l.reload()
            if let id = app.selection[kind] { await select(id) }
        }
        .onChange(of: app.selection[kind]) { _, new in
            guard let new, new != editor?.recordID || editor?.isNew == true, new != loadingID else { return }
            Task { await select(new) }
        }
        .onChange(of: app.listRevision) { Task { await list?.reload() } }
        .sheet(isPresented: $showWizard) {
            NewRecordWizard(kind: kind) { fill in createNew(fill: fill) }
        }
        .confirmationDialog("Save changes to \(editor?.displayName ?? "")?", isPresented: $showUnsavedAlert, titleVisibility: .visible) {
            Button("Save") {
                Task {
                    if await editor?.save() == true, let p = pendingSelection { await select(p, force: true) }
                }
            }
            Button("Discard Changes", role: .destructive) {
                if let p = pendingSelection { Task { await select(p, force: true) } }
            }
            Button("Cancel", role: .cancel) { pendingSelection = nil }
        } message: {
            Text("Your edits will be lost if you don't save them.")
        }
    }

    private var selectionBinding: Binding<Int64?> {
        Binding(get: { loadingID ?? (editor?.isNew == true ? nil : editor?.recordID) }, set: { new in
            guard let new else { return }
            Task { await select(new) }
        })
    }

    private func select(_ id: Int64, force: Bool = false) async {
        if !force, let editor, editor.isDirty, editor.recordID != id || editor.isNew {
            pendingSelection = id
            showUnsavedAlert = true
            return
        }
        pendingSelection = nil
        app.selection[kind] = id
        loadingID = id
        let m = RecordEditorModel(def: kind.definition, app: app, recordID: id)
        await m.load()
        // Arrowing quickly through the list: only the latest selection is shown
        guard loadingID == id else { return }
        editor = m
        loadingID = nil
    }

    private func openEditor(_ m: RecordEditorModel) {
        editor = m
    }

    private func createNew(fill: WizardFill? = nil) {
        Task {
            guard let db = app.db else { return }
            if let editor, editor.isDirty {
                app.show(.info, "Save or revert your current changes first")
                return
            }
            let start = Prefs.customStart(kind)
            let next = (try? await db.nextFreeID(table: kind.definition.table, column: kind.definition.primaryKey, minimum: start)) ?? start
            let m = RecordEditorModel(def: kind.definition, app: app, recordID: next, isNew: true)
            await m.load()
            fill?(m)
            editor = m
        }
    }
}

struct EntityListView: View {
    @Environment(AppModel.self) private var app
    @Bindable var list: EntityListModel
    @Binding var selection: Int64?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search \(list.def.kind.title.lowercased()) by name or ID", text: $list.query)
                        .textFieldStyle(.plain)
                        .onChange(of: list.query) { list.scheduleReload() }
                    if !list.query.isEmpty {
                        Button { list.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.45)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Wow.goldDark, lineWidth: 1))

                Picker("", selection: $list.filter) {
                    ForEach(ListFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .onChange(of: list.filter) { list.scheduleReload(immediate: true) }

                FilterBar(list: list)
            }
            .padding(10)

            Divider()

            if let err = list.error {
                EmptyStateView(symbol: "exclamationmark.triangle", title: "Query failed", message: err)
            } else if list.rows.isEmpty && !list.isLoading {
                VStack(spacing: 12) {
                    EmptyStateView(symbol: "magnifyingglass", title: "Nothing found",
                                   message: list.filter == .custom && list.active.isEmpty && list.query.isEmpty
                                       ? "You have no custom \(list.def.kind.title.lowercased()) yet. Press ⌘N to create one."
                                       : "Nothing matches the search and filters.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if !list.active.isEmpty || !list.query.isEmpty {
                            Button("Clear Filters") { list.active = [:]; list.query = ""; list.scheduleReload(immediate: true) }
                        }
                        if list.filter != .all {
                            Button("Show All") { list.filter = .all }
                        }
                    }
                }
                .padding(.top, 30)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                table
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task { if list.def.kind == .creature || list.def.kind == .gameObject { await app.spawnZones.build(app) } }
        .onChange(of: app.spawnZones.state) { if list.active.values.contains(where: { $0.zone != nil }) { list.scheduleReload(immediate: true) } }
    }

    private var table: some View {
        Table(list.rows, selection: $selection, sortOrder: $list.sort) {
            TableColumn("ID", sortUsing: ColumnSort(column: list.def.primaryKey)) { r in
                Text(String(r.id))
                    .monospacedDigit()
                    .foregroundStyle(Prefs.isCustom(list.def.kind, r.id) ? Wow.gold : .secondary)
            }
            .width(56)

            TableColumn("Name", sortUsing: ColumnSort(column: list.def.nameColumn)) { r in
                nameCell(r)
            }
            .width(min: 150, ideal: list.def.kind == .item ? 245 : 220)

            TableColumnForEach(list.def.listColumns) { col in
                TableColumn(col.label, sortUsing: ColumnSort(column: col.column)) { r in
                    cell(col, r)
                }
                .width(col.width ?? 60)
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.enabled)
        .scrollContentBackground(.hidden)
        .onChange(of: list.sort) { list.scheduleReload(immediate: true) }
        .contextMenu(forSelectionType: Int64.self) { ids in
            if let id = ids.first {
                Button("Copy ID") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(id), forType: .string)
                }
                Link("Open on Wowhead", destination: URL(string: "https://www.wowhead.com/wotlk/\(list.def.kind.wowheadPath)=\(id)")!)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if list.canLoadMore || list.isLoading {
                HStack {
                    if list.isLoading { ProgressView().controlSize(.small) }
                    Spacer()
                    Text("Showing \(list.rows.count) of \(list.total.formatted())").font(.caption).foregroundStyle(.secondary)
                    Button("Load More") { Task { await list.loadMore() } }.controlSize(.small).disabled(list.isLoading)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.bar)
            }
        }
    }

    private func nameCell(_ r: ListRow) -> some View {
        let kind = list.def.kind
        let quality = r.extras["Quality"]?.int ?? 1
        let detail = detailLine(r)
        return HStack(spacing: 6) {
            if kind == .item && app.icons.isAvailable {
                ItemIconView(displayID: r.extras["displayid"]?.int ?? 0, quality: quality, size: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(r.name.isEmpty ? "—" : r.name)
                        .foregroundStyle(kind == .item ? Theme.tooltipQualityColor(quality) : .primary)
                        .lineLimit(1)
                    if kind == .creature, let rank = r.extras["rank"]?.int, rank > 0 {
                        Image(systemName: rank == 3 ? "crown.fill" : (rank == 4 ? "diamond.fill" : "star.fill"))
                            .font(.system(size: 8)).foregroundStyle(rank == 4 || rank == 2 ? Color(white: 0.8) : Wow.gold)
                            .help(GameEnums.creatureRank.name(for: rank) ?? "")
                    }
                }
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .help(r.name)
    }

    /// Second line: sub-name, slot · subclass, quest zone, object type.
    private func detailLine(_ r: ListRow) -> String {
        let e = r.extras
        switch list.def.kind {
        case .creature:
            return r.subtitle.isEmpty ? "" : "<\(r.subtitle)>"
        case .item:
            let cls = e["class"]?.int ?? 0, sub = e["subclass"]?.int ?? 0, slot = e["InventoryType"]?.int ?? 0
            let subName = GameEnums.itemSubclasses[cls]?.first { $0.0 == sub }?.1 ?? GameEnums.itemClass.name(for: cls) ?? ""
            let slotName = slot == 0 ? "" : (GameEnums.inventoryType.name(for: slot) ?? "")
            return [slotName, subName].filter { !$0.isEmpty }.joined(separator: " · ")
        case .quest:
            let sort = e["QuestSortID"]?.int ?? 0, info = e["QuestInfoID"]?.int ?? 0
            let zone = sort > 0 ? (app.dbc.areas[sort] ?? "") : ""
            let type = info == 0 ? "" : (GameEnums.questInfo.name(for: info) ?? "")
            return [zone, type].filter { !$0.isEmpty }.joined(separator: " · ")
        case .gameObject:
            return GameEnums.gameObjectType.name(for: e["type"]?.int ?? -1) ?? ""
        }
    }

    @ViewBuilder
    private func cell(_ col: ListColumn, _ r: ListRow) -> some View {
        let v = r.extras[col.column] ?? .null
        switch col.kind {
        case .enumeration(let e):
            Text(e.name(for: v.int ?? 0) ?? v.string).foregroundStyle(.secondary).lineLimit(1)
        default:
            if let upper = col.upper, let hi = r.extras[upper]?.int, let lo = v.int, hi != lo {
                Text(verbatim: "\(lo)–\(hi)").monospacedDigit().foregroundStyle(.secondary)
            } else {
                Text(v.string).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}
