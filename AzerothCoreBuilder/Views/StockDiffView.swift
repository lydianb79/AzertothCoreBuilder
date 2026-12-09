import SwiftUI

/// A table compared against the stock reference.
struct StockDiffCategory: Identifiable, Hashable {
    let id: String
    let title: String
    let icon: String
    let tint: Color
    let table: String
    let key: String
    let kind: EntityKind?
    /// SQL expression for a display name, given the alias of the row ("a" world, "b" stock) and its schema.
    let name: @Sendable (_ alias: String, _ schema: String) -> String
    /// Rows below this key are considered stock range (for "added" detection).
    let customStart: () -> Int64
    /// Optional join that provides the name (alias `n`) — used for spawns.
    var join: @Sendable (_ alias: String, _ schema: String) -> String = { _, _ in "" }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    static let all: [StockDiffCategory] = [
        .init(id: "creature", title: "Creatures", icon: EntityKind.creature.icon, tint: .orange, table: "creature_template", key: "entry", kind: .creature,
              name: { a, _ in "\(a).`name`" }, customStart: { Prefs.customStart(.creature) }),
        .init(id: "item", title: "Items", icon: EntityKind.item.icon, tint: .purple, table: "item_template", key: "entry", kind: .item,
              name: { a, _ in "\(a).`name`" }, customStart: { Prefs.customStart(.item) }),
        .init(id: "quest", title: "Quests", icon: EntityKind.quest.icon, tint: .yellow, table: "quest_template", key: "ID", kind: .quest,
              name: { a, _ in "\(a).`LogTitle`" }, customStart: { Prefs.customStart(.quest) }),
        .init(id: "gameobject", title: "Game Objects", icon: EntityKind.gameObject.icon, tint: .teal, table: "gameobject_template", key: "entry", kind: .gameObject,
              name: { a, _ in "\(a).`name`" }, customStart: { Prefs.customStart(.gameObject) }),
        .init(id: "cspawn", title: "Creature Spawns", icon: "mappin.circle.fill", tint: .orange, table: "creature", key: "guid", kind: nil,
              name: { a, _ in "CONCAT(IFNULL(n.`name`, '?'), ' (', \(a).@ENTRY@, ')')" },
              customStart: { CustomRanges.spawnGUID },
              join: { a, s in "LEFT JOIN \(SQL.ident(s)).`creature_template` n ON n.`entry` = \(a).@ENTRY@" }),
        .init(id: "gspawn", title: "Object Spawns", icon: "mappin.circle", tint: .teal, table: "gameobject", key: "guid", kind: nil,
              name: { a, _ in "CONCAT(IFNULL(n.`name`, '?'), ' (', \(a).`id`, ')')" },
              customStart: { CustomRanges.spawnGUID },
              join: { a, s in "LEFT JOIN \(SQL.ident(s)).`gameobject_template` n ON n.`entry` = \(a).`id`" }),
    ]
}

struct StockDiffEntry: Identifiable, Hashable {
    enum Change: String, CaseIterable { case modified = "Changed", deleted = "Deleted", added = "Added" }
    let key: Int64
    let name: String
    let change: Change
    let fields: Int
    var id: String { "\(change.rawValue):\(key)" }
}

@MainActor
@Observable
final class StockDiffScanner {
    @ObservationIgnored let app: AppModel
    var results: [String: [StockDiffEntry]] = [:]
    /// Comparison errors per category — never silently shown as "no differences".
    var errors: [String: String] = [:]
    var scanning = false
    var limit = 2000

    init(app: AppModel) { self.app = app }

    func scan() async {
        guard let db = app.db, app.stock.isReady else { return }
        scanning = true
        errors = [:]
        defer { scanning = false }
        let world = db.worldName, stock = app.stock.schema
        for cat in StockDiffCategory.all {
            guard let ws = try? await db.schema(cat.table), let ss = try? await db.schema(cat.table, database: stock) else { continue }
            let common = ws.columns.map(\.name).filter { ss.has($0) && $0.lowercased() != "verifiedbuild" }
            let k = SQL.ident(cat.key)
            let w = "\(SQL.ident(world)).\(SQL.ident(cat.table))", s = "\(SQL.ident(stock)).\(SQL.ident(cat.table))"
            // Spawn entry column (current `id`, legacy schemas differ) — may differ between live DB and reference
            let we = SQL.ident(await db.spawnEntryColumn(cat.table)), se = SQL.ident(await db.spawnEntryColumn(cat.table, database: stock))
            func nm(_ alias: String, _ schema: String) -> String { cat.name(alias, schema).replacingOccurrences(of: "@ENTRY@", with: alias == "a" ? we : se) }
            func jn(_ alias: String, _ schema: String) -> String { cat.join(alias, schema).replacingOccurrences(of: "@ENTRY@", with: alias == "a" ? we : se) }
            let same = common.map { "a.\(SQL.ident($0)) <=> b.\(SQL.ident($0))" }.joined(separator: " AND ")
            let count = common.map { "(NOT (a.\(SQL.ident($0)) <=> b.\(SQL.ident($0))))" }.joined(separator: " + ")
            var entries: [StockDiffEntry] = []
            do {
                let r = try await db.query("SELECT a.\(k), \(nm("a", world)), \(count) FROM \(w) a JOIN \(s) b ON a.\(k) = b.\(k) \(jn("a", world)) WHERE NOT (\(same)) ORDER BY a.\(k) LIMIT \(limit)")
                entries += r.rows.map { StockDiffEntry(key: $0[0].int ?? 0, name: $0[1].string, change: .modified, fields: Int($0[2].int ?? 0)) }
                let d = try await db.query("SELECT b.\(k), \(nm("b", stock)) FROM \(s) b LEFT JOIN \(w) a ON a.\(k) = b.\(k) \(jn("b", stock)) WHERE a.\(k) IS NULL ORDER BY b.\(k) LIMIT \(limit)")
                entries += d.rows.map { StockDiffEntry(key: $0[0].int ?? 0, name: $0[1].string, change: .deleted, fields: 0) }
            } catch {
                errors[cat.id] = error.localizedDescription
            }
            var addedSQL = "SELECT a.\(k), \(nm("a", world)) FROM \(w) a LEFT JOIN \(s) b ON a.\(k) = b.\(k) \(jn("a", world)) WHERE b.\(k) IS NULL AND a.\(k) < \(cat.customStart())"
            if let kind = cat.kind, let out = Prefs.stockOutliers[kind], !out.isEmpty { addedSQL += " AND a.\(k) NOT IN (\(out.map(String.init).joined(separator: ",")))" }
            do {
                let r = try await db.query(addedSQL + " ORDER BY a.\(k) LIMIT \(limit)")
                entries += r.rows.map { StockDiffEntry(key: $0[0].int ?? 0, name: $0[1].string, change: .added, fields: 0) }
            } catch {
                errors[cat.id] = error.localizedDescription
            }
            results[cat.id] = entries
        }
    }

    /// Restores the stock rows (or removes rows that aren't stock). Literal SQL so the change log stays portable.
    func revert(_ cat: StockDiffCategory, _ entries: [StockDiffEntry]) async -> Bool {
        guard let db = app.db, let ws = try? await db.schema(cat.table), !entries.isEmpty else { return false }
        let restore = entries.filter { $0.change != .added }.map(\.key)
        let remove = entries.filter { $0.change == .added }.map(\.key)
        var statements: [String] = []
        let k = SQL.ident(cat.key)
        for chunk in stride(from: 0, to: restore.count, by: 500).map({ Array(restore[$0..<min($0 + 500, restore.count)]) }) {
            let list = chunk.map(String.init).joined(separator: ",")
            guard let rows = await app.stock.rows(cat.table, where: "\(k) IN (\(list))") else { return false }
            statements.append("DELETE FROM \(SQL.ident(cat.table)) WHERE \(k) IN (\(list));")
            if let ins = SQLBuilder.insert(cat.table, schema: ws, rows: rows) { statements.append(ins) }
        }
        if !remove.isEmpty {
            statements.append("DELETE FROM \(SQL.ident(cat.table)) WHERE \(k) IN (\(remove.map(String.init).joined(separator: ",")));")
        }
        do {
            try await db.transaction(statements)
            app.journal.add(ChangeEntry(title: "Reverted \(entries.count) \(cat.title.lowercased()) to stock", sql: statements.joined(separator: "\n"), database: db.worldName))
            if let kind = cat.kind { for e in entries { app.names.invalidate(kind, e.key) } }
            app.listRevision += 1
            app.show(.success, "Reverted \(entries.count) \(cat.title.lowercased()) to stock")
            return true
        } catch {
            app.show(.error, error.localizedDescription)
            return false
        }
    }
}

struct StockDiffView: View {
    @Environment(AppModel.self) private var app
    @State private var scanner: StockDiffScanner?
    @State private var category = StockDiffCategory.all[0]
    @State private var filter: StockDiffEntry.Change? = nil
    @State private var selection = Set<String>()
    @State private var confirm = false
    @State private var showLog = false

    var body: some View {
        let stock = app.stock
        VStack(spacing: 0) {
            referenceBar(stock)
            Divider()
            if stock.isReady, let scanner {
                SplitPane(.leading, key: "stockdiff.categories", defaultWidth: 250, minWidth: 220, maxWidth: 340, mainMinWidth: 480) {
                    entries(scanner).frame(maxHeight: .infinity, alignment: .top)
                } side: {
                    categories(scanner).frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                intro(stock).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Stock Diff")
        .navigationSubtitle("What you changed compared to stock AzerothCore")
        .task {
            if scanner == nil { scanner = StockDiffScanner(app: app) }
            await stock.refresh()
            if stock.isReady, scanner?.results.isEmpty == true { await scanner?.scan() }
        }
        .onChange(of: category) { selection = [] }
        .sheet(isPresented: $showLog) {
            VStack(alignment: .leading) {
                Text("Reference build log").wowHeadline()
                ScrollView { Text(stock.log.joined(separator: "\n")).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                HStack { Spacer(); Button("Close") { showLog = false }.keyboardShortcut(.defaultAction) }
            }
            .padding(20).frame(width: 640, height: 420)
        }
    }

    // MARK: Reference bar

    private func referenceBar(_ stock: StockReference) -> some View {
        HStack(spacing: 10) {
            IconTile(symbol: "arrow.triangle.branch", color: .orange, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                switch stock.status {
                case .ready(let d): Text("Stock reference ready").wowHeadline(); Text(d).font(.caption).foregroundStyle(.secondary)
                case .building: Text("Building stock reference…").wowHeadline(); Text(stock.progressText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                case .failed(let e): Text("Reference build failed").wowHeadline(); Text(e).font(.caption).foregroundStyle(.red).lineLimit(2)
                default: Text("No stock reference yet").wowHeadline(); Text("Schema \(stock.schema)").font(.caption).foregroundStyle(.secondary)
                }
            }
            if stock.status == .building { ProgressView(value: stock.progress).frame(width: 180) }
            Spacer()
            if !stock.log.isEmpty { Button("Log") { showLog = true } }
            if stock.isReady {
                Button { Task { await scanner?.scan() } } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                    .disabled(scanner?.scanning ?? true)
            }
            Button(stock.isReady ? "Rebuild Reference…" : "Build Reference…") {
                Task { await stock.build(); await scanner?.scan() }
            }
            .disabled(stock.status == .building)
        }
        .padding(12)
    }

    private func intro(_ stock: StockReference) -> some View {
        VStack(spacing: 14) {
            EmptyStateView(symbol: "arrow.triangle.branch", title: "Compare with stock AzerothCore",
                           message: "The app builds a pristine copy of the world database from your azerothcore-wotlk source folder (base SQL + updates, exactly like the core's updater) into a separate schema. It never touches your real databases.")
            VStack(alignment: .leading, spacing: 6) {
                Label("Uses the same source your server was built from, so stock means your version", systemImage: "checkmark.circle")
                Label("Takes about a minute; translations (locale tables) are skipped", systemImage: "clock")
                Label("Stored as schema “\(stock.schema)” on the same MySQL server", systemImage: "cylinder")
            }
            .font(.callout).foregroundStyle(.secondary)
            Button { Task { await stock.build(); await scanner?.scan() } } label: { Label("Choose Source & Build…", systemImage: "hammer") }
                .buttonStyle(WowButtonStyle()).controlSize(.large)
                .disabled(stock.status == .building)
            if stock.status == .building {
                ProgressView(value: stock.progress).frame(width: 320)
                Text(stock.progressText).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(30)
    }

    // MARK: Lists

    private func categories(_ scanner: StockDiffScanner) -> some View {
        List(StockDiffCategory.all, selection: Binding(get: { category.id }, set: { id in if let c = StockDiffCategory.all.first(where: { $0.id == id }) { category = c } })) { c in
            let e = scanner.results[c.id] ?? []
            HStack {
                Label { Text(c.title) } icon: { IconTile(symbol: c.icon, color: c.tint, size: 20) }
                Spacer()
                if scanner.errors[c.id] != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help(scanner.errors[c.id]!) }
                else if scanner.scanning && scanner.results[c.id] == nil { ProgressView().controlSize(.small) }
                else if !e.isEmpty { Text("\(e.count)").monospacedDigit().foregroundStyle(.secondary) }
                else { Image(systemName: "checkmark").foregroundStyle(.green).font(.caption) }
            }
            .tag(c.id)
        }
        .listStyle(.sidebar)
    }

    private func entries(_ scanner: StockDiffScanner) -> some View {
        let all = scanner.results[category.id] ?? []
        let shown = all.filter { filter == nil || $0.change == filter }
        let selected = all.filter { selection.contains($0.id) }
        return VStack(spacing: 0) {
            HStack {
                Picker("", selection: $filter) {
                    Text("All (\(all.count))").tag(StockDiffEntry.Change?.none)
                    ForEach(StockDiffEntry.Change.allCases, id: \.self) { c in
                        Text("\(c.rawValue) (\(all.filter { $0.change == c }.count))").tag(Optional(c))
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if let kind = category.kind, selected.count == 1, selected[0].change != .deleted {
                    Button("Open") { app.open(kind, id: selected[0].key) }
                }
                Button("Revert Selected…") { confirm = true }.disabled(selected.isEmpty)
            }
            .padding(10)
            if let err = scanner.errors[category.id] {
                Label("Comparison failed: \(err)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout).padding(.horizontal, 10)
            }
            if all.count >= scanner.limit {
                Text("Showing the first \(scanner.limit) per change type.").font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
            }
            if shown.isEmpty && !scanner.scanning {
                EmptyStateView(symbol: "checkmark.seal", title: "Matches stock", message: "No \(filter?.rawValue.lowercased() ?? "") differences in \(category.table).")
            } else {
                Table(shown, selection: $selection) {
                    TableColumn("Change") { (e: StockDiffEntry) in
                        Badge(text: e.change.rawValue, color: e.change == .modified ? .orange : (e.change == .deleted ? .red : .blue))
                    }.width(80)
                    TableColumn(category.key) { (e: StockDiffEntry) in Text(verbatim: "\(e.key)").monospacedDigit() }.width(min: 60, ideal: 80)
                    TableColumn("Name") { (e: StockDiffEntry) in Text(e.name).lineLimit(1) }
                    TableColumn("Fields") { (e: StockDiffEntry) in Text(e.change == .modified ? "\(e.fields)" : "—").monospacedDigit().foregroundStyle(.secondary) }.width(50)
                }
                .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
                    if let kind = category.kind, let e = all.first(where: { ids.contains($0.id) }), e.change != .deleted { app.open(kind, id: e.key) }
                }
            }
        }
        .confirmationDialog("Revert \(selected.count) \(category.title.lowercased()) to stock?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Revert", role: .destructive) {
                Task {
                    if await scanner.revert(category, selected) { selection = []; await scanner.scan() }
                }
            }
        } message: {
            Text("Changed and deleted rows get their stock version back; added rows are removed. This affects \(category.table) only — open a record to also revert its loot, scripts and other tables. The SQL is recorded in the Change Log.")
        }
    }
}
