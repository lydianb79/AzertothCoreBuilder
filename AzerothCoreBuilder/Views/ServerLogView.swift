import SwiftUI

/// The worldserver log's complaints about your data, grouped and linked to the records.
struct ServerLogView: View {
    @Environment(AppModel.self) private var app
    @State private var file: URL?
    @State private var groups: [ServerLog.Group] = []
    @State private var lastStartOnly = true
    @State private var expanded: Set<String> = []
    @State private var loadedAt: Date?
    @State private var pasted: String?
    @State private var pasteSheet = false
    @State private var pasteText = ""
    var initialText: String? = nil
    static let bookmarkKey = "serverLog.bookmark"
    let timer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if file == nil && pasted == nil {
                    ContentUnavailableView {
                        Label("Choose the server's log", systemImage: "doc.text.magnifyingglass")
                    } description: {
                        Text("When the worldserver starts it complains about broken data — a spawn of a creature that doesn't exist, a quest that can't be done, a spell that's unknown. Pick its Server.log (in the server's env/dist/logs folder, or wherever your LogsDir points) and the app lists those problems with links to the records.")
                    } actions: {
                        Button("Choose Log File…") { choose() }.buttonStyle(WowButtonStyle())
                        Button("Paste Log Text…") { pasteSheet = true }.buttonStyle(WowSecondaryButtonStyle())
                    }
                } else if groups.isEmpty {
                    Label("No problems in \(lastStartOnly ? "the last server start" : "the log"). Nice.", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                } else {
                    Text("\(groups.reduce(0) { $0 + $1.problems.count }) problems in \(groups.count) kinds").foregroundStyle(Wow.muted)
                    ForEach(groups) { g in groupView(g) }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { if let initialText { pasted = initialText } else { restore() }; reload() }
        .onReceive(timer) { _ in if pasted == nil { reload() } }
        .sheet(isPresented: $pasteSheet) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Paste Log Text").font(Wow.font(20)).foregroundStyle(Wow.gold)
                Text("For example from docker logs ac-worldserver.").font(.caption).foregroundStyle(Wow.muted)
                TextEditor(text: $pasteText).font(.caption.monospaced()).frame(height: 300)
                HStack {
                    Spacer()
                    Button("Cancel") { pasteSheet = false }.keyboardShortcut(.cancelAction)
                    Button("Read") { pasted = pasteText; pasteSheet = false; reload() }.buttonStyle(WowButtonStyle()).keyboardShortcut(.defaultAction)
                }
            }
            .padding(20).frame(width: 640).background(WowBackground())
        }
    }

    private var header: some View {
        HStack {
            Text("Server Log").font(Wow.font(24)).foregroundStyle(Wow.gold)
            if let file { Text(file.lastPathComponent).foregroundStyle(Wow.muted) } else if pasted != nil { Text("pasted text").foregroundStyle(Wow.muted) }
            Spacer()
            Toggle("Last server start only", isOn: $lastStartOnly).onChange(of: lastStartOnly) { reload() }
            if file != nil || pasted != nil {
                Button { reload() } label: { Label("Reload", systemImage: "arrow.clockwise") }.buttonStyle(WowSecondaryButtonStyle())
                Menu {
                    Button("Choose Log File…") { choose() }
                    Button("Paste Log Text…") { pasteSheet = true }
                } label: { Image(systemName: "ellipsis.circle") }.fixedSize()
            }
        }
        .controlSize(.small)
    }

    private func groupView(_ g: ServerLog.Group) -> some View {
        let open = expanded.contains(g.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button { if open { expanded.remove(g.id) } else { expanded.insert(g.id) } } label: {
                HStack(alignment: .top) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(Wow.muted).frame(width: 12).padding(.top, 3)
                    Text("\(g.problems.count)×").font(.callout.monospacedDigit().bold()).foregroundStyle(.orange).frame(width: 46, alignment: .trailing)
                    Text(g.problems[0].text).foregroundStyle(Wow.cream).lineLimit(open ? nil : 2).multilineTextAlignment(.leading)
                    Spacer()
                    if let t = g.table { Text(t).font(.caption.monospaced()).foregroundStyle(Wow.muted) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                let orphans = g.orphanSpawns
                if !orphans.isEmpty {
                    Button { Task { await deleteSpawns(orphans) } } label: { Label("Delete These \(orphans.count) Spawns…", systemImage: "trash") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small).padding(.leading, 64)
                        .help("They spawn a creature or object that doesn't exist, so the server skips them anyway")
                }
                ForEach(g.problems.prefix(200)) { p in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("line \(p.id)").font(.caption2.monospaced()).foregroundStyle(Wow.muted).frame(width: 64, alignment: .trailing)
                        ForEach(p.refs, id: \.self) { r in refView(r) }
                        if p.refs.filter({ if case .table = $0 { false } else { true } }).isEmpty {
                            Text(p.text).font(.caption).foregroundStyle(Wow.cream.opacity(0.8)).lineLimit(2)
                        }
                    }
                }
                if g.problems.count > 200 { Text("… and \(g.problems.count - 200) more").font(.caption).foregroundStyle(Wow.muted).padding(.leading, 64) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.25)))
    }

    @ViewBuilder private func refView(_ r: ServerLog.Ref) -> some View {
        switch r {
        case .entity(let k, let id): EntityLink(kind: k, id: id)
        case .spawn(let k, let guid): SpawnRef(kind: k, guid: guid)
        case .spell(let id):
            Button("Spell \(id)") { app.spellFocus = id; app.section = .spells }.buttonStyle(.borderless).font(.callout)
        case .table: EmptyView()
        }
    }

    // MARK: Loading

    private func restore() {
        guard file == nil, let d = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: d, options: .withSecurityScope, bookmarkDataIsStale: &stale) {
            _ = url.startAccessingSecurityScopedResource(); file = url
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .log, .data]
        panel.message = "Choose the worldserver's log (Server.log, or DBErrors.log if you have one)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let d = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(d, forKey: Self.bookmarkKey)
        }
        _ = url.startAccessingSecurityScopedResource()
        file = url; pasted = nil
        reload()
    }

    func reload() {
        let text: String
        if let pasted { text = pasted } else if let file, let d = try? Data(contentsOf: file) { text = String(decoding: d, as: UTF8.self) } else { return }
        groups = ServerLog.parse(text, lastStartOnly: lastStartOnly)
        loadedAt = Date()
    }

    private func deleteSpawns(_ list: [(EntityKind, Int64)]) async {
        guard let db = app.db else { return }
        var sql: [String] = []
        let creatures = list.filter { $0.0 == .creature }.map { String($0.1) }, objects = list.filter { $0.0 == .gameObject }.map { String($0.1) }
        if !creatures.isEmpty {
            let ids = creatures.joined(separator: ", ")
            sql += ["DELETE FROM `creature_addon` WHERE `guid` IN (\(ids));", "DELETE FROM `creature` WHERE `guid` IN (\(ids));"]
        }
        if !objects.isEmpty {
            let ids = objects.joined(separator: ", ")
            sql += ["DELETE FROM `gameobject_addon` WHERE `guid` IN (\(ids));", "DELETE FROM `gameobject` WHERE `guid` IN (\(ids));"]
        }
        let alert = NSAlert()
        alert.messageText = "Delete \(list.count) broken spawns?"
        alert.informativeText = sql.joined(separator: "\n")
        alert.addButton(withTitle: "Delete"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Deleted \(list.count) spawns the server log reported as broken", sql: sql.joined(separator: "\n"), database: db.worldName))
            app.show(.success, "Deleted — they'll be gone from the log after the next server start")
        } catch { app.show(.error, error.localizedDescription) }
    }
}

/// A spawn by GUID: shows what it spawns (if it exists) and where.
private struct SpawnRef: View {
    @Environment(AppModel.self) private var app
    let kind: EntityKind
    let guid: Int64
    @State private var entry: Int64?
    @State private var missing = false
    var body: some View {
        HStack(spacing: 4) {
            Text("\(kind == .creature ? "Creature" : "Object") spawn \(guid)").font(.callout).foregroundStyle(Wow.muted)
            if let entry { Text("of").font(.caption).foregroundStyle(Wow.muted); EntityLink(kind: kind, id: entry) }
            if missing { Text("(already gone)").font(.caption).foregroundStyle(.green) }
        }
        .task {
            guard let db = app.db else { return }
            let t = kind == .creature ? "creature" : "gameobject"
            let col = SQL.ident(await db.spawnEntryColumn(t))
            if let r = try? await db.query("SELECT \(col) FROM `\(t)` WHERE `guid` = \(guid)") {
                if let e = r.rows.first?[0].int { entry = e } else { missing = true }
            }
        }
    }
}
