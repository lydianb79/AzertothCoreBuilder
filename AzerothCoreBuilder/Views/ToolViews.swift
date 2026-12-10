import SwiftUI
import AppKit

// MARK: - SQL Console

struct SQLConsoleView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("console.sql") private var sql = "SELECT entry, name, subname, minlevel, maxlevel\nFROM creature_template\nWHERE name LIKE '%Hogger%';"
    @State private var result: SQLResult?
    @State private var message: String?
    @State private var isError = false
    @State private var running = false
    @State private var elapsed: Double = 0

    var body: some View {
        VSplitView {
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $sql)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor))
                HStack {
                    Text("Write statements are executed directly — they are also recorded in the Change Log.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if running { ProgressView().controlSize(.small) }
                    Button { Task { await run() } } label: { Label("Run", systemImage: "play.fill") }
                        .buttonStyle(WowButtonStyle())
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(running)
                }
                .padding(.horizontal, 12).padding(.bottom, 10)
            }
            .frame(minHeight: 150, idealHeight: 220)

            VStack(spacing: 0) {
                if let message {
                    HStack {
                        Image(systemName: isError ? "xmark.octagon.fill" : "checkmark.circle.fill").foregroundStyle(isError ? .red : .green)
                        Text(message).textSelection(.enabled)
                        Spacer()
                        Text(String(format: "%.0f ms", elapsed * 1000)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.callout)
                    .padding(10)
                    Divider()
                }
                if let result, result.isResultSet {
                    ResultGrid(result: result)
                } else {
                    EmptyStateView(symbol: "tablecells", title: "No results", message: "Run a query with ⌘↩")
                }
            }
            .frame(minHeight: 200)
        }
        .navigationTitle("SQL Console")
    }

    private func run() async {
        guard let db = app.db else { return }
        running = true
        defer { running = false }
        let start = Date()
        do {
            let results = try await db.execute(sql)
            elapsed = Date().timeIntervalSince(start)
            result = results.last { $0.isResultSet } ?? results.last
            isError = false
            if let r = result, r.isResultSet {
                message = "\(r.rows.count) row(s)"
            } else {
                let affected = results.reduce(UInt64(0)) { $0 + $1.affectedRows }
                message = "\(results.count) statement(s) OK · \(affected) row(s) affected"
                let upper = sql.uppercased()
                if ["INSERT", "UPDATE", "DELETE", "REPLACE", "ALTER", "CREATE", "DROP"].contains(where: upper.contains) {
                    app.journal.add(ChangeEntry(title: "SQL Console", sql: sql, database: db.worldName))
                }
            }
        } catch {
            elapsed = Date().timeIntervalSince(start)
            isError = true
            message = error.localizedDescription
        }
    }
}

struct ResultGrid: View {
    let result: SQLResult

    struct Row: Identifiable { let id: Int; let values: [SQLValue] }

    var body: some View {
        let rows = result.rows.prefix(5000).enumerated().map { Row(id: $0.offset, values: $0.element) }
        Table(rows) {
            TableColumnForEach(Array(result.columns.enumerated()), id: \.offset) { i, col in
                TableColumn(col.name) { (r: Row) in
                    let v = i < r.values.count ? r.values[i] : .null
                    Text(v.isNull ? "NULL" : v.string)
                        .foregroundStyle(v.isNull ? .tertiary : .primary)
                        .font(.system(.callout, design: .monospaced))
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
                .width(min: 50, ideal: 120)
            }
        }
        .alternatingRowBackgrounds(.enabled)
    }
}

// MARK: - Server console (SOAP)

struct ServerConsoleView: View {
    @Environment(AppModel.self) private var app
    @State private var command = ""
    @State private var log: [(String, String, Bool)] = []
    @State private var running = false

    private let quick = ["server info", "reload creature_template", "reload all quest", "reload all loot", "reload npc_vendor", "saveall", "account onlinelist"]

    var body: some View {
        VStack(spacing: 0) {
            if app.soap == nil {
                VStack(spacing: 16) {
                    EmptyStateView(symbol: "server.rack", title: "SOAP is not configured",
                                   message: "Run GM commands on your worldserver and reload templates live without restarting.")
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. In **worldserver.conf** set:").font(.callout)
                        Text("SOAP.Enabled = 1\nSOAP.IP = \"0.0.0.0\"   # 0.0.0.0 when running in Docker\nSOAP.Port = 7878")
                            .font(.system(.callout, design: .monospaced))
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary))
                        Text("2. Restart the worldserver.").font(.callout)
                        Text("3. Create or use a GM account (level 3) and enter it in Settings → Server.").font(.callout)
                    }
                    .frame(maxWidth: 460)
                    SettingsLink { Text("Open Settings…") }.controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(log.enumerated()), id: \.offset) { i, entry in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("› " + entry.0).font(.system(.callout, design: .monospaced).weight(.semibold)).foregroundStyle(Color.accentColor)
                                    Text(entry.1).font(.system(.callout, design: .monospaced))
                                        .foregroundStyle(entry.2 ? .red : .primary)
                                        .textSelection(.enabled)
                                }
                                .id(i)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: log.count) { proxy.scrollTo(log.count - 1, anchor: .bottom) }
                }
                Divider()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(quick, id: \.self) { q in
                            Button(q) { Task { await run(q) } }.controlSize(.small)
                        }
                    }.padding(.horizontal, 12).padding(.top, 8)
                }
                HStack {
                    Text(".").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                    TextField("GM command (e.g. reload creature_template 100001)", text: $command)
                        .textFieldStyle(.plain)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit { Task { await run(command) } }
                    if running { ProgressView().controlSize(.small) }
                }
                .padding(12)
            }
        }
        .navigationTitle("Server Console")
    }

    private func run(_ cmd: String) async {
        let c = cmd.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty, let soap = app.soap else { return }
        running = true
        defer { running = false }
        command = ""
        do {
            let r = try await soap.execute(c)
            log.append((c, r.isEmpty ? "OK" : r, false))
        } catch {
            log.append((c, error.localizedDescription, true))
        }
    }
}

// MARK: - Change log

struct ChangeLogView: View {
    @Environment(AppModel.self) private var app
    @State private var selection = Set<UUID>()
    @State private var confirmClear = false
    @State private var undoing: ChangeEntry?
    @State private var busy = false

    var body: some View {
        let entries = app.journal.entries
        HSplitView {
            Group {
                if entries.isEmpty {
                    EmptyStateView(symbol: "clock.arrow.circlepath", title: "No changes yet",
                                   message: "Every save is recorded here as SQL, so you can export your custom content as a migration script.")
                } else {
                    List(entries, selection: $selection) { e in
                        HStack(spacing: 10) {
                            IconTile(symbol: e.kind?.icon ?? "terminal.fill", color: e.kind?.tint ?? .gray, size: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.title).lineLimit(1).strikethrough(e.undone == true)
                                HStack(spacing: 6) {
                                    Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                                    if e.undone == true { Badge(text: "UNDONE", color: .gray) }
                                    else if e.undo == nil { Text("· can't be undone").font(.caption).foregroundStyle(.tertiary) }
                                }
                            }
                            Spacer()
                            if e.undo != nil && e.undone != true {
                                Button { undoing = e } label: { Image(systemName: "arrow.uturn.backward.circle") }
                                    .buttonStyle(.borderless).help("Undo this change in the database")
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(e.id)
                        .contextMenu {
                            if let k = e.kind, let id = e.entityID { Button("Open \(k.singular)") { app.open(k, id: id) } }
                            if e.undo != nil && e.undone != true { Button("Undo This Change…") { undoing = e } }
                        }
                    }
                }
            }
            .frame(minWidth: 320, idealWidth: 380)

            VStack(alignment: .leading, spacing: 10) {
                let picked = entries.filter { selection.contains($0.id) }
                SQLTextView(text: picked.isEmpty ? "-- Select one or more changes" : app.journal.exportScript(picked))
            }
            .padding(16)
            .frame(minWidth: 420)
        }
        .navigationTitle("Change Log")
        .toolbar {
            ToolbarItemGroup {
                Button { selection = Set(entries.map(\.id)) } label: { Label("Select All", systemImage: "checklist") }
                Button { export(entries.filter { selection.contains($0.id) }) } label: { Label("Export SQL…", systemImage: "square.and.arrow.up") }
                    .disabled(selection.isEmpty)
                Button(role: .destructive) { confirmClear = true } label: { Label("Clear", systemImage: "trash") }
                    .disabled(entries.isEmpty)
            }
        }
        .confirmationDialog("Undo “\(undoing?.title ?? "")”?", isPresented: Binding(get: { undoing != nil }, set: { if !$0 { undoing = nil } }),
                            presenting: undoing) { e in
            Button("Undo Change", role: .destructive) { Task { await undo(e) } }
            Button("Cancel", role: .cancel) {}
        } message: { e in
            let later = entries.prefix { $0.id != e.id }.filter { $0.undone != true }.count
            Text("Puts the records back exactly as they were before this change (\(e.undo?.count ?? 0) statement\(e.undo?.count == 1 ? "" : "s")).\(later > 0 ? " \(later) later change\(later == 1 ? " was" : "s were") saved after it — if they touched the same records, those edits are reverted too." : "") The undo itself is logged and can be undone again.")
        }
        .confirmationDialog("Clear the change log?", isPresented: $confirmClear) {
            Button("Remove Selected", role: .destructive) { app.journal.remove(selection); selection = [] }.disabled(selection.isEmpty)
            Button("Clear Everything", role: .destructive) { app.journal.clear(); selection = [] }
        } message: {
            Text("This only removes the history in this app — the database is not changed.")
        }
    }

    private func undo(_ e: ChangeEntry) async {
        guard let db = app.db, let undo = e.undo else { return }
        guard e.database == db.worldName else {
            app.show(.error, "This change was made in \(e.database); you're connected to \(db.worldName).")
            return
        }
        busy = true; defer { busy = false }
        do {
            try await db.transaction(undo)
            app.journal.markUndone(e.id)
            app.journal.add(ChangeEntry(title: "Undid: \(e.title)", kind: e.kind, entityID: e.entityID, sql: undo.joined(separator: "\n"), database: db.worldName))
            app.names.clear()
            app.listRevision += 1
            app.show(.success, "Undone — reopen the record to see it (and reload on the server if needed)")
        } catch {
            app.show(.error, error.localizedDescription)
        }
    }

    private func export(_ entries: [ChangeEntry]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "sql")!]
        let df = DateFormatter(); df.dateFormat = "yyyy_MM_dd_HHmm"
        panel.nameFieldStringValue = "\(df.string(from: Date()))_custom_content.sql"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try app.journal.exportScript(entries).write(to: url, atomically: true, encoding: .utf8)
                app.show(.success, "Exported \(entries.count) change(s) to \(url.lastPathComponent)")
            } catch { app.show(.error, error.localizedDescription) }
        }
    }
}

// MARK: - Locations (game_tele)

struct LocationsView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var rows: [ResultGrid.Row] = []
    @State private var columns: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search teleport locations", text: $query).textFieldStyle(.plain)
                    .onChange(of: query) { Task { await load() } }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.7)))
            .padding(12)
            Table(rows) {
                TableColumn("Name") { r in Text(r.values[1].string).fontWeight(.medium) }
                TableColumn("Map") { r in Text(app.dbcName(.map, r.values[2].int ?? 0) ?? r.values[2].string) }
                TableColumn("Position") { r in
                    Text(String(format: "%.1f, %.1f, %.1f", r.values[3].double ?? 0, r.values[4].double ?? 0, r.values[5].double ?? 0))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .contextMenu(forSelectionType: Int.self) { _ in }
        }
        .navigationTitle("Locations")
        .navigationSubtitle("game_tele — use with .tele <name> in game")
        .task { await load() }
    }

    private func load() async {
        guard let db = app.db else { return }
        var sql = "SELECT id, name, map, position_x, position_y, position_z FROM game_tele"
        if !query.isEmpty { sql += " WHERE name LIKE \(SQL.quote("%\(SQL.likeEscape(query))%"))" }
        sql += " ORDER BY name LIMIT 500"
        if let r = try? await db.query(sql) {
            rows = r.rows.enumerated().map { ResultGrid.Row(id: $0.offset, values: $0.element) }
        }
    }
}
