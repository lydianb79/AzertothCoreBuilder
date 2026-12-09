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

@MainActor
@Observable
final class EntityListModel {
    let def: EntityDefinition
    @ObservationIgnored let app: AppModel
    var query = ""
    var filter: ListFilter = .all
    var sortDescending = false
    var rows: [ListRow] = []
    var total: Int64 = 0
    var isLoading = false
    var canLoadMore = false
    var error: String?
    private let pageSize = 300
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    init(def: EntityDefinition, app: AppModel) {
        self.def = def
        self.app = app
    }

    func scheduleReload() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    private var whereClause: String {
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
        return parts.isEmpty ? "1=1" : parts.joined(separator: " AND ")
    }

    func reload() async {
        rows = []
        await loadPage()
        if let db = app.db { total = (try? await db.count(def.table, where: whereClause)) ?? 0 }
    }

    func loadMore() async { await loadPage() }

    private func loadPage() async {
        guard let db = app.db, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        guard let schema = try? await db.schema(def.table) else { return }
        var cols = [def.primaryKey, def.nameColumn]
        if let s = def.subtitleColumn, schema.has(s) { cols.append(s) }
        cols += def.listColumns.map(\.column).filter { schema.has($0) }
        if def.kind == .item { cols.append("Quality"); cols.append("displayid") }
        let select = Array(NSOrderedSet(array: cols)).compactMap { $0 as? String }.map(SQL.ident).joined(separator: ", ")
        let sql = "SELECT \(select) FROM \(SQL.ident(def.table)) WHERE \(whereClause) ORDER BY \(SQL.ident(def.primaryKey)) \(sortDescending ? "DESC" : "ASC") LIMIT \(pageSize) OFFSET \(rows.count)"
        do {
            let r = try await db.query(sql)
            let dicts = r.dictionaries
            let page = dicts.map { d in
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
}

struct EntityWorkspace: View {
    @Environment(AppModel.self) private var app
    let kind: EntityKind

    @State private var list: EntityListModel?
    @State private var editor: RecordEditorModel?
    @State private var pendingSelection: Int64?
    @State private var showUnsavedAlert = false
    @AppStorage("layout.showList") private var showList = true

    var body: some View {
        HSplitView {
            if showList {
                Group {
                    if let list { EntityListView(list: list, selection: selectionBinding) }
                    else { Color.clear }
                }
                .frame(minWidth: 230, idealWidth: 280, maxWidth: 460)
            }

            Group {
                if let editor {
                    RecordEditorView(model: editor, onDuplicate: { copy in
                        Task { await copy.load(); openEditor(copy) }
                    }, onDeleted: {
                        self.editor = nil
                        app.selection[kind] = nil
                    })
                    .id(editor.id)
                } else {
                    EmptyStateView(symbol: kind.icon, title: "No \(kind.singular) Selected",
                                   message: "Pick one from the list, or press ⌘N to create a new \(kind.singular.lowercased()).")
                }
            }
            .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
        }
        .navigationTitle(kind.title)
        .navigationSubtitle(list.map { "\($0.total.formatted()) \($0.filter == .all ? "" : $0.filter.rawValue.lowercased() + " ")entries" } ?? "")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { withAnimation { showList.toggle() } } label: { Label("Toggle List", systemImage: "list.bullet.rectangle") }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                    .help("Show or hide the \(kind.title.lowercased()) list (⌥⌘L) — more room for the editor")
            }
            ToolbarItem(placement: .navigation) {
                Button { createNew() } label: { Label("New \(kind.singular)", systemImage: "plus") }
                    .keyboardShortcut("n", modifiers: .command)
                    .help("Create a new \(kind.singular.lowercased()) with the next free custom ID (⌘N)")
            }
        }
        .task(id: kind) {
            let l = EntityListModel(def: kind.definition, app: app)
            list = l
            await l.reload()
            if let id = app.selection[kind] { await select(id) }
        }
        .onChange(of: app.selection[kind]) { _, new in
            guard let new, new != editor?.recordID || editor?.isNew == true else { return }
            Task { await select(new) }
        }
        .onChange(of: app.listRevision) { Task { await list?.reload() } }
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
        Binding(get: { editor?.isNew == true ? nil : editor?.recordID }, set: { new in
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
        let m = RecordEditorModel(def: kind.definition, app: app, recordID: id)
        editor = m
        await m.load()
    }

    private func openEditor(_ m: RecordEditorModel) {
        editor = m
    }

    private func createNew() {
        Task {
            guard let db = app.db else { return }
            if let editor, editor.isDirty {
                app.show(.info, "Save or revert your current changes first")
                return
            }
            let start = Prefs.customStart(kind)
            let next = (try? await db.nextFreeID(table: kind.definition.table, column: kind.definition.primaryKey, minimum: start)) ?? start
            let m = RecordEditorModel(def: kind.definition, app: app, recordID: next, isNew: true)
            editor = m
            await m.load()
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
                .onChange(of: list.filter) { Task { await list.reload() } }
            }
            .padding(10)

            Divider()

            if let err = list.error {
                EmptyStateView(symbol: "exclamationmark.triangle", title: "Query failed", message: err)
            } else if list.rows.isEmpty && !list.isLoading {
                EmptyStateView(symbol: "magnifyingglass", title: "Nothing found",
                               message: list.filter == .custom ? "You have no custom \(list.def.kind.title.lowercased()) yet. Press ⌘N to create one." : "Try another search.")
            } else {
                table
            }
        }
    }

    private var table: some View {
        Table(list.rows, selection: $selection) {
            TableColumn("ID") { r in
                Text(String(r.id))
                    .monospacedDigit()
                    .foregroundStyle(Prefs.isCustom(list.def.kind, r.id) ? Wow.gold : .secondary)
            }
            .width(min: 50, ideal: 64, max: 90)

            TableColumn("Name") { r in
                HStack(spacing: 6) {
                if list.def.kind == .item && app.icons.isAvailable {
                    ItemIconView(displayID: r.extras["displayid"]?.int ?? 0, quality: r.extras["Quality"]?.int ?? 1, size: 20)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.name.isEmpty ? "—" : r.name)
                        .foregroundStyle(list.def.kind == .item ? Theme.qualityColor(r.extras["Quality"]?.int ?? 1) : .primary)
                        .lineLimit(1)
                    if !r.subtitle.isEmpty {
                        Text("<\(r.subtitle)>").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                }
            }
            .width(min: 140, ideal: 220)

            TableColumnForEach(list.def.listColumns) { col in
                TableColumn(col.label) { r in
                    cell(col, r.extras[col.column] ?? .null)
                }
                .width(min: 36, ideal: col.width ?? 70)
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.enabled)
        .scrollContentBackground(.hidden)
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

    @ViewBuilder
    private func cell(_ col: ListColumn, _ v: SQLValue) -> some View {
        switch col.kind {
        case .enumeration(let e):
            Text(e.name(for: v.int ?? 0) ?? v.string).foregroundStyle(.secondary).lineLimit(1)
        default:
            Text(v.string).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}
