import SwiftUI

/// ⌘K: jump to any creature, item, quest, game object or page by typing.
struct QuickSearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    struct Hit: Identifiable, Hashable {
        enum Target: Hashable { case record(EntityKind, Int64), page(SidebarItem) }
        let target: Target
        let title: String
        let subtitle: String
        var id: String { "\(target)" }
    }

    @State private var query: String

    init(initialQuery: String = "") { _query = State(initialValue: initialQuery) }
    @State private var hits: [Hit] = []
    @State private var selected: Hit.ID?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(Wow.goldSoft)
                TextField("Search creatures, items, quests, objects or pages — name or ID", text: $query)
                    .textFieldStyle(.plain).font(.title3)
                    .focused($focused)
                    .onSubmit { open(hits.first { $0.id == selected } ?? hits.first) }
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
            }
            .padding(14)
            Divider()
            if hits.isEmpty {
                Text(query.isEmpty ? "Type a name or an ID. ↑↓ to choose, ↩ to open." : "Nothing found")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $selected) {
                        ForEach(hits) { h in row(h).tag(h.id).id(h.id) }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onChange(of: selected) { if let s = selected { proxy.scrollTo(s) } }
                    .contextMenu(forSelectionType: Hit.ID.self) { _ in } primaryAction: { ids in
                        open(hits.first { ids.contains($0.id) })
                    }
                }
                .frame(minHeight: 200, maxHeight: 420)
            }
        }
        .frame(width: 640)
        .background(WowBackground())
        .onAppear { focused = true }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            await search()
        }
        .onExitCommand { dismiss() }
    }

    private func row(_ h: Hit) -> some View {
        HStack(spacing: 10) {
            switch h.target {
            case .record(let k, _): IconTile(symbol: k.icon, color: k.tint, size: 24)
            case .page(let p): IconTile(symbol: p.icon, color: p.tint, size: 24)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(h.title).lineLimit(1)
                Text(h.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func move(_ d: Int) {
        guard !hits.isEmpty else { return }
        let i = hits.firstIndex { $0.id == selected } ?? -1
        selected = hits[max(0, min(hits.count - 1, i + d))].id
    }

    private func open(_ h: Hit?) {
        guard let h else { return }
        switch h.target {
        case .record(let k, let id): app.open(k, id: id)
        case .page(let p): app.section = p
        }
        dismiss()
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let db = app.db else { hits = []; selected = nil; return }
        var out: [Hit] = []
        // Pages
        let pages: [SidebarItem] = [.overview, .teleports, .paths, .console, .server, .changes, .stockDiff, .worldCheck, .backups, .module] + EntityKind.allCases.map { .entity($0) }
        out += pages.filter { $0.title.localizedCaseInsensitiveContains(q) }.map { Hit(target: .page($0), title: $0.title, subtitle: "Go to page") }
        // Records
        for kind in EntityKind.allCases {
            let def = kind.definition
            let pk = SQL.ident(def.primaryKey), name = SQL.ident(def.nameColumn)
            let cond = Int64(q).map { "\(pk) = \($0) OR \(name) LIKE \(SQL.quote("%\(q)%"))" } ?? "\(name) LIKE \(SQL.quote("%\(SQL.likeEscape(q))%"))"
            // exact and prefix matches first
            let order = "CASE WHEN \(name) = \(SQL.quote(q)) THEN 0 WHEN \(name) LIKE \(SQL.quote("\(SQL.likeEscape(q))%")) THEN 1 ELSE 2 END, CHAR_LENGTH(\(name))"
            if let r = try? await db.query("SELECT \(pk), \(name) FROM \(SQL.ident(def.table)) WHERE \(cond) ORDER BY \(order) LIMIT 6") {
                out += r.rows.map { Hit(target: .record(kind, $0[0].int ?? 0), title: $0[1].string.isEmpty ? "—" : $0[1].string, subtitle: "\(kind.singular) #\($0[0].string)") }
            }
        }
        guard q == query.trimmingCharacters(in: .whitespaces) else { return }
        hits = out
        selected = out.first?.id
    }
}
