import SwiftUI

/// A spell ID field: icon and name with the spell tooltip, and a visual picker.
struct SpellField: View {
    @Environment(AppModel.self) private var app
    @Binding var value: SQLValue
    var compact = false
    @State private var picking = false

    var body: some View {
        let raw = value.int ?? 0, id = Int(abs(raw))
        HStack(spacing: 6) {
            IntegerField(value: $value, width: compact ? 72 : 90)
            if id != 0 {
                if let book = app.spellBook, book.spell(id) != nil {
                    if raw < 0 { Text("remove").font(.caption).foregroundStyle(.orange).help("Negative: removes this aura") }
                    SpellLink(book: book, id: id, iconSize: compact ? 18 : 20)
                } else {
                    SpellIconView(spellID: Int64(id))
                    Text(app.dbcName(.spell, Int64(id)) ?? (app.dbc.isEmpty ? "Add client data for names" : "Unknown spell"))
                        .lineLimit(1).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button { picking = true } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless)
                .help("Choose a spell")
                .disabled(app.models == nil && app.spellBook == nil)
        }
        .task { await app.ensureSpellBook() }
        .sheet(isPresented: $picking) {
            SpellPickerSheet(current: id) { picked in value = .integer(Int64(picked)) }
        }
    }
}

/// Searchable spell list with icons and tooltips.
struct SpellPickerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let current: Int
    let pick: (Int) -> Void
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", classSpells = "Class", talents = "Talents", recipes = "Recipes", creature = "Creature"
        var id: String { rawValue }
    }
    @State private var query = ""
    @State private var filter: Filter = .all
    @State private var selected: Int?
    @State private var results: [Int] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Choose a Spell").font(Wow.font(20)).foregroundStyle(Wow.gold)
                Spacer()
                TextField("Search by name or ID", text: $query)
                    .textFieldStyle(.roundedBorder).frame(width: 320)
                    .onSubmit { choose() }
            }
            .padding(16)
            Picker("", selection: $filter) { ForEach(Filter.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 16)
                .help("Creature: spells no player can learn (abilities of NPCs and bosses)")
            Divider().padding(.top, 10)
            if let book = app.spellBook {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(results, id: \.self) { id in row(book, id).id(id) }
                        }
                        .padding(8)
                    }
                    .onAppear { if current > 0 { proxy.scrollTo(current, anchor: .center) } }
                }
            } else {
                ProgressView("Reading spells from the client…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text(results.count >= 500 ? "Showing the first 500 — search to narrow down" : "\(results.count) spells")
                    .font(.caption).foregroundStyle(Wow.muted)
                Spacer()
                Button("Clear (0)") { pick(0); dismiss() }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(selected.map { "Use Spell \($0)" } ?? "Use Spell") { choose() }
                    .buttonStyle(WowButtonStyle()).keyboardShortcut(.defaultAction).disabled(selected == nil)
            }
            .buttonStyle(WowSecondaryButtonStyle())
            .padding(12)
        }
        .frame(width: 760, height: 620)
        .background(WowBackground())
        .task {
            await app.ensureSpellBook()
            if current > 0 { selected = current; if query.isEmpty { query = String(current) } }
            refresh()
        }
        .onChange(of: query) { refresh() }
        .onChange(of: filter) { refresh() }
        .onChange(of: app.spellBook != nil) { refresh() }
    }

    private func row(_ book: SpellBook, _ id: Int) -> some View {
        let s = book.spell(id)!
        return HStack(spacing: 10) {
            SpellBookIcon(path: book.iconPath(icon: s.iconID), size: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(s.name).foregroundStyle(selected == id ? Wow.gold : Wow.cream)
                    if !s.rank.isEmpty { Text(s.rank).font(.caption).foregroundStyle(Wow.muted) }
                }
                Text(book.describe(s)).font(.caption).foregroundStyle(Wow.muted).lineLimit(1)
            }
            Spacer()
            Text(SpellBook.schoolText(s.schoolMask)).font(.caption).foregroundStyle(Wow.muted)
            Text(String(id)).font(.caption.monospacedDigit()).foregroundStyle(Wow.muted).frame(width: 60, alignment: .trailing)
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 4).fill(selected == id ? Wow.red.opacity(0.35) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { selected = id }
        .onTapGesture(count: 2) { selected = id; choose() }
        .spellTooltip(book, id)
    }

    private func choose() {
        guard let s = selected else { return }
        pick(s); dismiss()
    }

    private func refresh() {
        guard let book = app.spellBook else { return }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var ids: [Int]
        if let n = Int(q) {
            ids = book.sortedIDs.filter { String($0).hasPrefix(q) }
            ids.sort { ($0 == n ? 0 : 1, $0) < ($1 == n ? 0 : 1, $1) }
        } else if q.isEmpty {
            ids = book.sortedIDs
        } else {
            let words = q.split(separator: " ")
            ids = book.sortedIDs.filter { id in let n = book.spell(id)!.name.lowercased(); return words.allSatisfy { n.contains($0) } }
        }
        switch filter {
        case .all: break
        case .classSpells: ids = ids.filter { book.skillsBySpell[$0]?.contains { book.skills[$0]?.category == 7 } ?? false }
        case .talents: ids = ids.filter { book.talentBySpell[$0] != nil }
        case .recipes: ids = ids.filter { !(book.spell($0)?.createdItems.isEmpty ?? true) && book.skillsBySpell[$0] != nil }
        case .creature: ids = ids.filter { book.skillsBySpell[$0] == nil && book.talentBySpell[$0] == nil }
        }
        results = Array(ids.prefix(500))
    }
}
