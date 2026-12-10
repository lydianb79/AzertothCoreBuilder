import SwiftUI

/// Finds text across every text table (names, quest texts, dialogs, creature texts, broadcasts, books …),
/// opens what it belongs to, and can replace it.
struct TextSearchView: View {
    @Environment(AppModel.self) private var app

    struct Source: Identifiable {
        let table: String, key: [String], columns: [String], title: String
        /// What a hit belongs to: (kind, key column) — nil = only shown
        var owner: (EntityKind, String)? = nil
        var id: String { table }
    }
    struct Hit: Identifiable {
        let id = UUID()
        let source: Source
        let column: String
        let key: [(String, SQLValue)]
        let text: String
        var ownerID: Int64?
    }

    static let sources: [Source] = [
        Source(table: "creature_template", key: ["entry"], columns: ["name", "subname"], title: "Creature names", owner: (.creature, "entry")),
        Source(table: "creature_text", key: ["CreatureID", "GroupID", "ID"], columns: ["Text"], title: "Creature texts (say / yell)", owner: (.creature, "CreatureID")),
        Source(table: "quest_template", key: ["ID"], columns: ["LogTitle", "LogDescription", "QuestDescription", "AreaDescription", "QuestCompletionLog", "ObjectiveText1", "ObjectiveText2", "ObjectiveText3", "ObjectiveText4"], title: "Quests", owner: (.quest, "ID")),
        Source(table: "quest_offer_reward", key: ["ID"], columns: ["RewardText"], title: "Quest turn-in texts", owner: (.quest, "ID")),
        Source(table: "quest_request_items", key: ["ID"], columns: ["CompletionText"], title: "Quest in-progress texts", owner: (.quest, "ID")),
        Source(table: "item_template", key: ["entry"], columns: ["name", "description"], title: "Items", owner: (.item, "entry")),
        Source(table: "gameobject_template", key: ["entry"], columns: ["name"], title: "Game objects", owner: (.gameObject, "entry")),
        Source(table: "npc_text", key: ["ID"], columns: (0..<8).flatMap { ["text\($0)_0", "text\($0)_1"] }, title: "Dialog texts (npc_text)"),
        Source(table: "gossip_menu_option", key: ["MenuID", "OptionID"], columns: ["OptionText", "BoxText"], title: "Dialog options"),
        Source(table: "broadcast_text", key: ["ID"], columns: ["MaleText", "FemaleText"], title: "Broadcast texts"),
        Source(table: "page_text", key: ["ID"], columns: ["Text"], title: "Books and letters (page_text)"),
        Source(table: "game_tele", key: ["id"], columns: ["name"], title: "Teleport locations"),
    ]

    @State private var query = ""
    @State private var matchCase = false
    @State private var wholeWord = false
    @State private var hits: [Hit] = []
    @State private var searching = false
    @State private var replacement = ""
    @State private var confirmReplace = false
    @State private var selected: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Text Search").font(Wow.font(22)).foregroundStyle(Wow.gold)
                HStack {
                    TextField("Find text in names, quests, dialogs, creature texts, books …", text: $query)
                        .textFieldStyle(.roundedBorder).onSubmit { Task { await search() } }
                    Toggle("Match case", isOn: $matchCase).toggleStyle(.checkbox)
                    Toggle("Whole word", isOn: $wholeWord).toggleStyle(.checkbox)
                    Button { Task { await search() } } label: { Label("Search", systemImage: "magnifyingglass") }
                        .buttonStyle(WowButtonStyle()).disabled(query.count < 2 || searching)
                }
                if !hits.isEmpty {
                    HStack {
                        Text("\(hits.count) match\(hits.count == 1 ? "" : "es")\(hits.count >= 1200 ? " (first ones)" : "")").foregroundStyle(Wow.muted)
                        Spacer()
                        TextField("Replace with", text: $replacement).textFieldStyle(.roundedBorder).frame(width: 220)
                        Button("Replace in \(selected.isEmpty ? "All" : "\(selected.count) Selected")…") { confirmReplace = true }
                            .buttonStyle(WowSecondaryButtonStyle())
                    }
                }
            }
            .padding(16)
            Divider()
            if searching {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hits.isEmpty {
                ContentUnavailableView(query.isEmpty ? "Search all texts" : "No matches", systemImage: "text.magnifyingglass",
                                       description: Text("Finds a word or name everywhere it's used — e.g. a misspelled NPC name in quests, dialogs and creature texts."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10, pinnedViews: [.sectionHeaders]) {
                        ForEach(Self.sources) { src in
                            let list = hits.filter { $0.source.table == src.table }
                            if !list.isEmpty {
                                Section {
                                    ForEach(list) { h in row(h) }
                                } header: {
                                    HStack {
                                        Text("\(src.title.uppercased()) (\(list.count))").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                                        Text(src.table).font(.caption.monospaced()).foregroundStyle(Wow.muted)
                                        Spacer()
                                    }
                                    .padding(.vertical, 4).background(Color.black.opacity(0.85))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 16)
                }
            }
        }
        .confirmationDialog("Replace “\(query)” with “\(replacement)”?", isPresented: $confirmReplace) {
            Button("Replace in \(targets.count) Text\(targets.count == 1 ? "" : "s")", role: .destructive) { Task { await replace() } }
        } message: {
            Text("Changes the database right away (one transaction, logged in the Change Log and undoable there). Texts the server caches need a reload or restart.")
        }
    }

    private var targets: [Hit] { selected.isEmpty ? hits : hits.filter { selected.contains($0.id) } }

    private func row(_ h: Hit) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { selected.contains(h.id) }, set: { if $0 { selected.insert(h.id) } else { selected.remove(h.id) } }))
                .toggleStyle(.checkbox).labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let (kind, _) = h.source.owner, let id = h.ownerID { EntityLink(kind: kind, id: id) }
                    else { Text(h.key.map { "\($0.0) \($0.1.string)" }.joined(separator: " · ")).font(.callout).foregroundStyle(Wow.cream) }
                    Text(h.column).font(.caption.monospaced()).foregroundStyle(Wow.muted)
                }
                highlighted(h.text).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.22)))
    }

    /// The text around the match, with the match in gold.
    private func highlighted(_ text: String) -> Text {
        let opts: String.CompareOptions = matchCase ? [] : [.caseInsensitive]
        guard let r = text.range(of: query, options: opts) else { return Text(text.prefix(240)).foregroundColor(Wow.muted) }
        let before = text[..<r.lowerBound].suffix(110), after = text[r.upperBound...].prefix(160)
        return Text((before.count == 110 ? "…" : "") + before).foregroundColor(Wow.muted)
            + Text(text[r]).foregroundColor(Wow.gold).bold()
            + Text(after + (after.count == 160 ? "…" : "")).foregroundColor(Wow.muted)
    }

    private func likePattern() -> String {
        let esc = query.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        return "%\(esc)%"
    }

    private func search() async {
        guard let db = app.db, query.count >= 2 else { return }
        searching = true; defer { searching = false }
        selected = []
        var out: [Hit] = []
        let pattern = SQLValue.text(likePattern()).sqlLiteral
        for src in Self.sources {
            guard let schema = try? await db.schema(src.table) else { continue }
            let cols = src.columns.compactMap { schema.resolve($0) }
            let keys = src.key.compactMap { schema.resolve($0) }
            guard !cols.isEmpty, keys.count == src.key.count else { continue }
            let cmp = matchCase ? "LIKE BINARY" : "LIKE"
            let whereSQL = cols.map { "\(SQL.ident($0)) \(cmp) \(pattern)" }.joined(separator: " OR ")
            let sql = "SELECT \((keys + cols).map(SQL.ident).joined(separator: ", ")) FROM \(SQL.ident(src.table)) WHERE \(whereSQL) LIMIT 200"
            guard let r = try? await db.query(sql) else { continue }
            for row in r.rows {
                let key = Array(zip(keys, row.prefix(keys.count)))
                for (i, c) in cols.enumerated() {
                    let text = row[keys.count + i].string
                    guard matches(text) else { continue }
                    let ownerID = src.owner.flatMap { o in key.first { $0.0.caseInsensitiveCompare(o.1) == .orderedSame }?.1.int }
                    out.append(Hit(source: src, column: c, key: key, text: text, ownerID: ownerID))
                }
            }
        }
        hits = out
    }

    private func matches(_ text: String) -> Bool {
        let opts: String.CompareOptions = matchCase ? [] : [.caseInsensitive]
        guard let r = text.range(of: query, options: opts) else { return false }
        guard wholeWord else { return true }
        func isWord(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber } ?? false }
        let before = r.lowerBound == text.startIndex ? nil : text[text.index(before: r.lowerBound)]
        let after = r.upperBound == text.endIndex ? nil : text[r.upperBound]
        return !isWord(before) && !isWord(after)
    }

    private func replace() async {
        guard let db = app.db else { return }
        let opts: String.CompareOptions = matchCase ? [] : [.caseInsensitive]
        let sql = targets.map { h -> String in
            let new = h.text.replacingOccurrences(of: query, with: replacement, options: opts)
            let w = h.key.map { "\(SQL.ident($0.0)) = \($0.1.sqlLiteral)" }.joined(separator: " AND ")
            return "UPDATE \(SQL.ident(h.source.table)) SET \(SQL.ident(h.column)) = \(SQLValue.text(new).sqlLiteral) WHERE \(w);"
        }
        guard !sql.isEmpty else { return }
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "Replaced “\(query)” with “\(replacement)” in \(sql.count) texts", sql: sql.joined(separator: "\n"), database: db.worldName))
            app.names.clear()
            app.show(.success, "Replaced in \(sql.count) texts")
            await search()
        } catch { app.show(.error, error.localizedDescription) }
    }
}
