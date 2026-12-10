import SwiftUI
import AppKit

enum EditorTab: Hashable {
    case properties
    case script
    case gossip
    case trainer
    case stock
    case chain
    case sources
    case conditions
    case translations
    case questMap
    case abilities
    case related(String)
    case spawns
    case sql
}

struct RecordEditorView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    var onDuplicate: (RecordEditorModel) -> Void
    var onDeleted: () -> Void

    @State private var tab: EditorTab = .properties
    @AppStorage("layout.showPreview") private var showPreview = true
    @State private var showSQLPreview = false
    @State private var confirmDelete = false
    @State private var spawnCount: Int64 = 0
    @State private var editingID = false
    @State private var comparePick = false
    @State private var compareWith: Int64?

    var body: some View {
        Group {
            if let err = model.loadError {
                EmptyStateView(symbol: "exclamationmark.triangle", title: "Could not load", message: err)
            } else if model.schema == nil {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SplitPane(.trailing, key: "preview", defaultWidth: 300, minWidth: 270, maxWidth: 480, mainMinWidth: 460,
                          showSide: showPreview && previewFits) {
                VStack(spacing: 0) {
                    VStack(spacing: 0) {
                        header
                        tabBar
                    }
                    .background(LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.25)], startPoint: .top, endPoint: .bottom))
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [Wow.goldDark, Wow.goldSoft.opacity(0.7), Wow.goldDark], startPoint: .leading, endPoint: .trailing).frame(height: 1)
                    }
                    content
                }
                } side: {
                    PreviewPanel(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .background(.black.opacity(0.25))
                }
            }
        }
        .toolbar { toolbar }
        .sheet(isPresented: $comparePick) {
            EntityPickerSheet(kind: model.def.kind) { id in
                if id > 0 { DispatchQueue.main.async { compareWith = id } }
            }
        }
        .sheet(item: Binding(get: { compareWith.map(CompareTarget.init) }, set: { compareWith = $0?.id })) { t in
            CompareSheet(model: model, otherID: t.id)
        }
        .sheet(isPresented: $showSQLPreview) {
            SQLPreviewSheet(title: "Pending changes", sql: model.pendingStatements().joined(separator: "\n\n"),
                            applyTitle: "Save to Database") {
                Task { await model.save() }
            }
        }
        .confirmationDialog("Delete \(model.displayName)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(spawnCount > 0 ? "Delete with \(spawnCount) Spawn(s)" : "Delete", role: .destructive) {
                Task { if await model.delete(includeSpawns: true) { onDeleted() } }
            }
        } message: {
            Text("This removes the template\(model.def.extensions.isEmpty ? "" : ", its addon rows") and owned rows (models, vendor items, quest relations)\(spawnCount > 0 ? " and all \(spawnCount) world spawns" : ""). The SQL is recorded in the Change Log.")
        }
        .onChange(of: model.id) { if !isAvailable(tab) { tab = .properties }; app.activeEditor = model }
        .onAppear { app.activeEditor = model }
    }

    /// Tabs with their own side-by-side panes need the room — the preview only shows where it helps.
    private var previewFits: Bool {
        switch tab {
        case .properties, .stock, .related: return true
        default: return false
        }
    }

    /// Keep the open tab when browsing to another record, if that record has it too.
    private func isAvailable(_ t: EditorTab) -> Bool {
        switch t {
        case .properties, .sql: return true
        case .chain: return model.def.kind == .quest
        case .sources: return model.def.kind == .item && !model.isNew
        case .conditions: return !model.isNew
        case .translations: return !model.isNew
        case .questMap: return model.def.kind == .quest && !model.isNew
        case .abilities: return model.def.kind == .creature
        case .script: return model.smart != nil
        case .gossip: return model.gossip != nil
        case .trainer: return model.trainer != nil
        case .stock: return model.isStockRecord
        case .related(let id): return model.related[id] != nil
        case .spawns: return model.def.spawnTable != nil
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            if model.def.kind == .item {
                ItemIconView(displayID: model.value("displayid").int ?? 0, quality: model.value("Quality").int ?? 1, size: 46)
            } else {
                switch model.def.kind {
                case .gameObject:
                    ModelThumbnail(kind: .gameObject, kindKey: "g", displayID: model.value("displayId").int ?? 0, size: 46) {
                        GameObjectTypeIcon(type: model.value("type").int ?? -1, size: 46)
                    }
                case .creature:
                    ModelThumbnail(kind: .creature, kindKey: "c", displayID: model.firstCreatureDisplay, size: 46) {
                        IconTile(symbol: model.def.kind.icon, color: model.def.kind.tint, size: 46)
                    }
                default:
                    IconTile(symbol: model.def.kind.icon, color: model.def.kind.tint, size: 46)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(model.displayName)
                        .font(Wow.font(22))
                        .foregroundStyle(model.def.kind == .item ? Theme.tooltipQualityColor(model.value("Quality").int ?? 1) : Wow.gold)
                        .shadow(color: .black, radius: 1, y: 1)
                        .lineLimit(1)
                    if model.isNew { Badge(text: "NEW", color: .green) }
                    else if model.isDirty { Badge(text: "EDITED", color: .orange) }
                }
                HStack(spacing: 8) {
                    if model.isNew {
                        HStack(spacing: 4) {
                            Text("ID").foregroundStyle(.secondary)
                            IntegerField(value: Binding(get: { .integer(model.recordID) },
                                                        set: { model.setNewID($0.int ?? model.recordID) }), width: 100)
                        }
                    } else {
                        Text(verbatim: "#\(model.recordID)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    if let s = model.subtitle { Text("<\(s)>").font(Wow.font(13)).foregroundStyle(Wow.cream.opacity(0.8)) }
                    Badge(text: model.isCustom ? "Custom" : "Stock", color: model.isCustom ? .blue : .secondary)
                    if model.isStockRecord, model.stockDifferenceCount > 0 {
                        Button { tab = .stock } label: { Badge(text: "\(model.stockDifferenceCount) changed vs stock", color: .orange) }
                            .buttonStyle(.plain)
                            .help("Show what differs from the stock AzerothCore data")
                    }
                }
            }
            Spacer()
            if let hint = model.def.restartHint, model.isDirty {
                Image(systemName: "arrow.clockwise.circle")
                    .foregroundStyle(.orange)
                    .help(hint)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    /// Wraps onto a second line instead of hiding tabs off-screen.
    private var tabBar: some View {
        FlowLayout(spacing: 4, lineSpacing: 4) {
                tabButton(.properties, "Properties", "slider.horizontal.3", count: nil, dirty: !model.changedColumns.isEmpty)
                if model.def.kind == .creature {
                    tabButton(.abilities, "Abilities", "bolt.fill", count: nil, dirty: false)
                }
                if let smart = model.smart {
                    tabButton(.script, "SmartAI", "brain.head.profile", count: smart.rows.count, dirty: smart.isDirty)
                }
                if let g = model.gossip {
                    tabButton(.gossip, "Dialog", "bubble.left.and.bubble.right", count: g.options.values.reduce(0) { $0 + $1.count }, dirty: g.isDirty)
                }
                if model.def.kind == .quest {
                    tabButton(.chain, "Quest Chain", "point.3.connected.trianglepath.dotted", count: nil, dirty: false)
                    if !model.isNew { tabButton(.questMap, "Map", "map", count: nil, dirty: false) }
                }
                if model.def.kind == .item && !model.isNew {
                    tabButton(.sources, "Sources", "arrow.down.right.and.arrow.up.left", count: nil, dirty: false)
                }
                if let t = model.trainer {
                    tabButton(.trainer, "Trainer", "book.closed", count: t.trainerID > 0 ? t.spells.count : nil, dirty: t.isDirty)
                }
                ForEach(model.def.related) { spec in
                    if let r = model.related[spec.id] {
                        tabButton(.related(spec.id), spec.title, spec.icon, count: r.rows.count, dirty: model.isRelatedDirty(spec.id))
                    }
                }
                if model.def.spawnTable != nil {
                    tabButton(.spawns, "Spawns", "mappin.and.ellipse", count: nil, dirty: false)
                }
                if !model.isNew {
                    tabButton(.conditions, "Conditions", "checklist", count: nil, dirty: false)
                    tabButton(.translations, "Translations", "globe", count: nil, dirty: false)
                }
                if model.isStockRecord {
                    tabButton(.stock, "Stock Diff", "arrow.triangle.branch", count: model.stockDifferenceCount, dirty: false)
                }
                tabButton(.sql, "SQL", "chevron.left.forwardslash.chevron.right", count: nil, dirty: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private func tabButton(_ t: EditorTab, _ title: String, _ icon: String, count: Int?, dirty: Bool) -> some View {
        WowTab(title: title, icon: icon, count: count, dirty: dirty, selected: tab == t) {
            withAnimation(.easeOut(duration: 0.12)) { tab = t }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if tab == .properties {
            PropertiesView(model: model)
        } else {
            tabContent.id(model.id)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .properties:
            PropertiesView(model: model)
        case .script:
            if let smart = model.smart { SmartScriptView(model: model, smart: smart) }
        case .gossip:
            if let g = model.gossip { GossipView(model: model, gossip: g) }
        case .trainer:
            if let t = model.trainer { TrainerView(model: model, trainer: t) }
        case .stock:
            StockDiffTab(model: model)
        case .chain:
            QuestChainView(model: model)
        case .sources:
            ItemSourcesView(itemID: model.recordID)
        case .conditions:
            RecordConditionsView(model: model)
        case .translations:
            TranslationsView(model: model)
        case .questMap:
            QuestMapView(model: model)
        case .abilities:
            AbilitiesView(model: model)
        case .related(let id):
            if let spec = model.def.related.first(where: { $0.id == id }) {
                if spec.table == "npc_vendor" && model.def.kind == .creature {
                    VendorView(model: model, spec: spec)
                } else {
                    RelatedGridView(model: model, spec: spec)
                }
            }
        case .spawns:
            SpawnsView(def: model.def, entry: model.recordID, entryName: model.displayName, isSaved: !model.isNew)
                .id(model.recordID)
        case .sql:
            SQLTabView(model: model)
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward.circle") }
                .disabled(!model.canUndo)
                .help("Undo the last change (⌘Z)")
            Button { model.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward.circle") }
                .disabled(!model.canRedo)
                .help("Redo (⇧⌘Z)")
            Button {
                model.revert()
            } label: { Label("Revert", systemImage: "arrow.uturn.backward") }
            .disabled(!model.isDirty || model.isNew)
            .help("Discard unsaved changes")

            Button {
                if NSEvent.modifierFlags.contains(.option) { showSQLPreview = true }
                else { Task { await model.save() } }
            } label: {
                if model.isSaving { ProgressView().controlSize(.small) } else { Label("Save", systemImage: "square.and.arrow.down") }
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!model.isDirty || model.isSaving)
            .help("Save to database (⌘S). Option-click to preview SQL first.")

            TestInGameButton(model: model)

            Menu {
                Button("Preview SQL…") { showSQLPreview = true }.disabled(!model.isDirty)
                Divider()
                Button("Duplicate…") { duplicate() }.disabled(model.isNew)
                Button("Compare with…") { comparePick = true }
                Button("Copy Export SQL") { copy(model.exportStatements().joined(separator: "\n")) }
                Button("Copy GM Command: \(gmCommand)") { copy(gmCommand) }
                if !model.isNew {
                    Link("Open on Wowhead", destination: URL(string: "https://www.wowhead.com/wotlk/\(model.def.kind.wowheadPath)=\(model.recordID)")!)
                }
                Divider()
                Button("Delete…", role: .destructive) {
                    Task { await countSpawns(); confirmDelete = true }
                }.disabled(model.isNew)
            } label: { Label("More", systemImage: "ellipsis.circle") }

            Button {
                showPreview.toggle()
            } label: { Label("Preview", systemImage: "sidebar.trailing") }
            .help("Show or hide the preview (shown on the Properties, table and Stock Diff tabs)")
        }
    }

    private struct CompareTarget: Identifiable { let id: Int64 }

    private var gmCommand: String {
        switch model.def.kind {
        case .creature: return ".npc add \(model.recordID)"
        case .item: return ".additem \(model.recordID)"
        case .quest: return ".quest add \(model.recordID)"
        case .gameObject: return ".gobject add \(model.recordID)"
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        app.show(.info, "Copied to clipboard")
    }

    private func duplicate() {
        Task {
            guard let db = app.db else { return }
            let start = Prefs.customStart(model.def.kind)
            let next = (try? await db.nextFreeID(table: model.def.table, column: model.def.primaryKey, minimum: start)) ?? start
            onDuplicate(model.duplicate(as: next))
        }
    }

    private func countSpawns() async {
        guard let t = model.def.spawnTable, let db = app.db else { spawnCount = 0; return }
        let c = await db.spawnEntryColumn(t)
        spawnCount = (try? await db.count(t, where: "\(SQL.ident(c)) = \(model.recordID)")) ?? 0
    }
}

// MARK: - Properties

struct PropertiesView: View {
    @Bindable var model: RecordEditorModel
    @State private var collapsed: Set<String> = []
    @State private var initialized = false
    @State private var filter = ""
    /// Width available for the sections — decides 2 vs 1 field columns without laying out twice.
    @State private var width: CGFloat = 900

    var body: some View {
        ScrollView {
            // Lazy: sections below the fold are only built when scrolled to
            LazyVStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(.secondary)
                    TextField("Filter fields", text: $filter).textFieldStyle(.plain)
                    if !filter.isEmpty { Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.45)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Wow.goldDark, lineWidth: 1))

                ForEach(model.def.sections.map(adjusted)) { section in
                    if let schema = model.schema {
                        SectionCard(section: section, schema: schema, collapsed: $collapsed, filter: filter, singleColumn: width < 760,
                                    binding: { model.binding($0) }, sibling: { model.value($0) },
                                    stockValue: { model.stockValue($0) }, revertToStock: { model.revertToStock(column: $0) })
                    }
                }
                ForEach(model.def.extensions) { ext in
                    if let e = model.extensions[ext.table] {
                        ForEach(ext.sections) { section in
                            SectionCard(section: section, schema: e.schema, collapsed: $collapsed, filter: filter, singleColumn: width < 760,
                                        badge: e.existed ? nil : ext.table,
                                        binding: { model.extBinding(ext.table, $0) }, sibling: { model.value($0) },
                                        stockValue: { model.extensionStockValue(ext.table, $0) },
                                        revertToStock: { model.revertExtensionToStock(ext.table, column: $0) })
                        }
                    }
                }
                if let schema = model.schema {
                    let other = otherFields(schema)
                    if !other.isEmpty {
                        SectionCard(section: SectionSpec(title: "Other Columns", icon: "tablecells", fields: other, collapsedByDefault: true),
                                    schema: schema, collapsed: $collapsed, filter: filter, singleColumn: width < 760,
                                    binding: { model.binding($0) }, sibling: { model.value($0) })
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = min($0, 1100) }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            collapsed = Set(model.def.sections.filter(\.collapsedByDefault).map(\.title) +
                            model.def.extensions.flatMap(\.sections).filter(\.collapsedByDefault).map(\.title) + ["Other Columns"])
        }
    }

    /// Game object Data0…Data23 mean different things per type — label them accordingly.
    private func adjusted(_ section: SectionSpec) -> SectionSpec {
        guard model.def.kind == .gameObject, section.title == "Type Data" else { return section }
        let labels = GameEnums.gameObjectDataLabels[model.value("type").int ?? -1] ?? [:]
        let fields = (0...23).map { n -> FieldSpec in
            if let l = labels[n] { return FieldSpec("Data\(n)", l, n == 3 && model.value("type").int == 6 ? .dbc(.spell) : .integer, help: "Data\(n)") }
            return FieldSpec("Data\(n)", "Data \(n)", .integer)
        }
        let ordered = fields.filter { labels[Int($0.column.dropFirst(4)) ?? -1] != nil } + fields.filter { labels[Int($0.column.dropFirst(4)) ?? -1] == nil }
        return SectionSpec(title: section.title, icon: section.icon, fields: ordered, columns: 2)
    }

    /// Columns that exist in this database but are not described by the definition.
    /// This keeps the editor working with older or newer AzerothCore schemas.
    private func otherFields(_ schema: TableSchema) -> [FieldSpec] {
        let known = Set(model.def.sections.flatMap(\.fields).map { $0.column.lowercased() } + [model.def.primaryKey.lowercased()])
        return schema.columns.filter { !known.contains($0.name.lowercased()) }.map { FieldSpec($0.name, $0.name) }
    }
}

struct SectionCard: View {
    let section: SectionSpec
    let schema: TableSchema
    @Binding var collapsed: Set<String>
    var filter: String = ""
    var singleColumn = false
    var badge: String? = nil
    let binding: (String) -> Binding<SQLValue>
    let sibling: (String) -> SQLValue
    /// Stock value of a column when it differs from the current value (shows a marker + revert).
    var stockValue: ((String) -> SQLValue?)? = nil
    var revertToStock: ((String) -> Void)? = nil

    private var fields: [FieldSpec] {
        let present = section.fields.filter { schema.has($0.column) }
        guard !filter.isEmpty else { return present }
        return present.filter { $0.label.localizedCaseInsensitiveContains(filter) || $0.column.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        let f = fields
        if !f.isEmpty {
            let isCollapsed = collapsed.contains(section.title) && filter.isEmpty
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        if collapsed.contains(section.title) { collapsed.remove(section.title) } else { collapsed.insert(section.title) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: section.icon).foregroundStyle(Wow.goldSoft).frame(width: 18)
                        Text(section.title).wowHeadline()
                        if let badge { Badge(text: "no \(badge) row yet", color: .secondary) }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !isCollapsed {
                    // Two columns when there is room, one column on narrow windows
                    grid(f, columns: singleColumn ? 1 : section.columns)
                }
            }
            .card()
        }
    }

    private func grid(_ fields: [FieldSpec], columns: Int) -> some View {
        let cols = max(1, columns)
        let rows = stride(from: 0, to: fields.count, by: cols).map { Array(fields[$0..<min($0 + cols, fields.count)]) }
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            ForEach(rows.indices, id: \.self) { i in
                GridRow {
                    ForEach(rows[i]) { spec in
                        label(spec)
                        FieldControl(spec: spec, column: schema.column(spec.column), value: binding(spec.column), sibling: sibling)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if rows[i].count < cols {
                        ForEach(0..<(cols - rows[i].count) * 2, id: \.self) { _ in Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                    }
                }
            }
        }
    }

    private func label(_ spec: FieldSpec) -> some View {
        let stock = stockValue?(spec.column)
        return HStack(spacing: 3) {
            if let stock {
                Circle().fill(.orange).frame(width: 6, height: 6)
                    .help("Changed from stock. Stock value: \(stock.description)")
            }
            Text(spec.label)
            if spec.help != nil {
                Image(systemName: "info.circle").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(Wow.muted)
        .lineLimit(1)
        .frame(minWidth: 96, alignment: .trailing)
        .gridColumnAlignment(.trailing)
        .help((stock.map { "Stock value: \($0.description)\n\n" } ?? "") + (spec.help.map { $0 + "\n\n" } ?? "") + "Column: \(schema.resolve(spec.column) ?? spec.column)")
        .contextMenu {
            if let stock, let revertToStock {
                Button("Revert to Stock Value (\(stock.description))") { revertToStock(spec.column) }
            }
        }
    }
}

// MARK: - SQL tab & sheet

struct SQLTabView: View {
    @Environment(AppModel.self) private var app
    let model: RecordEditorModel
    @State private var mode = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $mode) {
                Text("Pending Changes").tag(0)
                Text("Full Export").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 300)
            let sql = mode == 0 ? model.pendingStatements().joined(separator: "\n\n") : model.exportStatements().joined(separator: "\n")
            SQLTextView(text: sql.isEmpty ? "-- No pending changes" : sql)
            HStack {
                Text(mode == 0 ? "These statements run in one transaction when you save." :
                        "Idempotent DELETE + INSERT script — ideal for a module's data/sql/db-world folder.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(sql, forType: .string)
                    app.show(.info, "SQL copied")
                }
                Button("Save As…") { saveFile(sql) }
            }
        }
        .padding(20)
    }

    private func saveFile(_ sql: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "sql")!]
        panel.nameFieldStringValue = "\(model.def.table)_\(model.recordID).sql"
        if panel.runModal() == .OK, let url = panel.url {
            try? sql.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

struct SQLTextView: View {
    let text: String
    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            Text(highlighted)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(12)
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private var highlighted: AttributedString {
        var a = AttributedString(text)
        let keywords = ["INSERT INTO", "DELETE FROM", "UPDATE", "SET", "WHERE", "VALUES", "AND", "NULL", "START TRANSACTION", "COMMIT"]
        for k in keywords {
            var range = a.startIndex..<a.endIndex
            while let r = a[range].range(of: k) {
                a[r].foregroundColor = .pink
                a[r].font = .system(.callout, design: .monospaced).bold()
                range = r.upperBound..<a.endIndex
            }
        }
        var range = a.startIndex..<a.endIndex
        while let r = a[range].range(of: "--") {
            let lineEnd = a[r.lowerBound...].characters.firstIndex(of: "\n") ?? a.endIndex
            a[r.lowerBound..<lineEnd].foregroundColor = .secondary
            range = lineEnd..<a.endIndex
            if lineEnd == a.endIndex { break }
        }
        return a
    }
}

struct SQLPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let sql: String
    let applyTitle: String
    let onApply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold))
            SQLTextView(text: sql.isEmpty ? "-- Nothing to do" : sql)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(applyTitle) { onApply(); dismiss() }.keyboardShortcut(.defaultAction).disabled(sql.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 720, height: 480)
    }
}
