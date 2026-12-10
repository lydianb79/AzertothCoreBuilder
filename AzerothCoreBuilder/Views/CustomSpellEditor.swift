import SwiftUI

/// Edits a custom spell (a changed copy of an existing one), with a live tooltip.
struct CustomSpellEditor: View {
    @Environment(AppModel.self) private var app
    let book: SpellBook
    @State var spell: CustomSpell
    @State private var base: Data?
    @State private var saved: CustomSpell?
    @State private var saving = false
    @State private var pickIcon = false
    @State private var confirmDelete = false

    private var preview: SpellBook.Spell? {
        guard let base else { return nil }
        let s = spell
        return SpellBook.makeSpell(int: { Int(s.value($0, base: base)) },
                                   float: { Float(bitPattern: UInt32(bitPattern: s.value($0, base: base))) },
                                   string: { f in f == 136 ? s.name : f == 153 ? s.rank : f == 170 ? s.description : f == 187 ? s.tooltip : "" })
    }

    var body: some View {
        ScrollView {
            if let base, let p = preview {
                VStack(alignment: .leading, spacing: 16) {
                    header(p)
                    HStack(alignment: .top, spacing: 18) {
                        VStack(alignment: .leading, spacing: 16) {
                            texts
                            basics(base)
                            ForEach(0..<3, id: \.self) { e in effect(e, base) }
                            extras(base)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("TOOLTIP").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                            SpellTooltipCard(book: book, spell: p)
                            Text("In game: `.learn \(String(spell.id))` teaches it to your target (after a server restart and with the client patch).")
                                .font(.caption).foregroundStyle(Wow.muted).frame(width: 320, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(18)
            } else {
                ProgressView("Reading the base spell…").padding(40)
            }
        }
        .task {
            saved = spell
            guard let chain = app.client else { return }
            let patchName = app.clientPatch.project.patchName, baseID = UInt32(spell.baseID)
            base = await Task.detached {
                guard let d = chain.read("DBFilesClient\\Spell.dbc", excluding: patchName), let f = try? DBCFile(data: d), let r = f.row(id: baseID) else { return nil }
                let raw = f.recordData
                return raw.subdata(in: (raw.startIndex + r * f.recordSize)..<(raw.startIndex + (r + 1) * f.recordSize))
            }.value
        }
        .sheet(isPresented: $pickIcon) {
            SpellIconPicker(book: book) { id, custom in
                if let custom { spell.customIcon = custom } else { spell.customIcon = ""; spell.set(133, Int32(id)) }
            }
        }
        .confirmationDialog("Delete \(spell.name)?", isPresented: $confirmDelete) {
            Button("Delete Custom Spell", role: .destructive) { Task { await delete() } }
        } message: { Text("Removes it from the server (spell_dbc) and from your client patch.") }
    }

    private func header(_ p: SpellBook.Spell) -> some View {
        HStack(spacing: 12) {
            Button { pickIcon = true } label: {
                WowIconSlot(image: spell.customIcon.isEmpty ? app.icons.icon(book.iconPath(icon: p.iconID)) : app.icons.icon(spell.customIcon),
                            symbol: "sparkles", tint: .purple, size: 52)
            }
            .buttonStyle(.plain).help("Choose the icon")
            VStack(alignment: .leading, spacing: 3) {
                Text(spell.name.isEmpty ? "Unnamed spell" : spell.name).font(Wow.font(22)).foregroundStyle(Wow.gold)
                HStack(spacing: 8) {
                    Text("Custom spell \(String(spell.id))")
                    Text("· copied from")
                    SpellLink(book: book, id: spell.baseID, iconSize: 16)
                }
                .font(.callout).foregroundStyle(Wow.muted)
            }
            Spacer()
            Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
            if spell != saved {
                Button("Revert") { if let saved { spell = saved } }.buttonStyle(WowSecondaryButtonStyle())
                Button(saving ? "Saving…" : "Save Spell") { Task { await save() } }.buttonStyle(WowButtonStyle()).disabled(saving)
            }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            c()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.25)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Wow.goldDark.opacity(0.6)))
    }

    private var texts: some View {
        section("TEXTS") {
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow { Text("Name").foregroundStyle(Wow.cream); TextField("", text: $spell.name).textFieldStyle(.roundedBorder) }
                GridRow { Text("Rank").foregroundStyle(Wow.cream); TextField("e.g. Rank 1", text: $spell.rank).textFieldStyle(.roundedBorder) }
                GridRow(alignment: .top) {
                    Text("Description").foregroundStyle(Wow.cream)
                    TextEditor(text: $spell.description).frame(minHeight: 60).scrollContentBackground(.hidden).padding(4)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.35)))
                }
                GridRow(alignment: .top) {
                    Text("Aura text").foregroundStyle(Wow.cream)
                    TextField("Shown on the buff / debuff", text: $spell.tooltip, axis: .vertical).textFieldStyle(.roundedBorder)
                }
            }
            Text("$s1 = value of effect 1, $d = duration, $o1 = total over time, $t1 = tick time — filled in from the values below.")
                .font(.caption).foregroundStyle(Wow.muted)
        }
    }

    private func int(_ f: Int, _ base: Data) -> Binding<Int> {
        Binding(get: { Int(spell.value(f, base: base)) }, set: { spell.set(f, Int32(truncatingIfNeeded: $0)) })
    }

    private func number(_ label: String, _ f: Int, _ base: Data, width: CGFloat = 80, help: String? = nil) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(Wow.muted)
            TextField("", value: int(f, base), format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: width)
        }
        .help(help ?? "")
    }

    private func indexPicker(_ label: String, _ f: Int, _ base: Data, options: [(Int, String)]) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(Wow.muted)
            Picker("", selection: int(f, base)) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden().fixedSize()
        }
    }

    private func basics(_ base: Data) -> some View {
        let casts = book.castTimes.sorted { $0.value < $1.value }.map { ($0.key, $0.value <= 0 ? "Instant" : SpellBook.timeText(ms: $0.value)) }
        let durations = [(0, "None")] + book.durations.sorted { ($0.value < 0 ? Int.max : $0.value) < ($1.value < 0 ? Int.max : $1.value) }
            .map { ($0.key, $0.value < 0 ? "Until cancelled" : SpellBook.timeText(ms: $0.value)) }
        let ranges = book.ranges.sorted { $0.value.max < $1.value.max }.map { ($0.key, $0.value.max >= 50000 ? "Unlimited" : "\(Int($0.value.max)) yd · \($0.value.name)") }
        return section("BASICS") {
            FlowLayout(spacing: 14, lineSpacing: 10) {
                HStack(spacing: 4) {
                    Text("School").font(.caption).foregroundStyle(Wow.muted)
                    Menu(SpellBook.schoolText(Int(spell.value(225, base: base)))) {
                        ForEach(SpellBook.schools, id: \.0) { sc in
                            Button(sc.1) { spell.set(225, Int32(sc.0)) }
                        }
                    }
                    .fixedSize()
                }
                indexPicker("Cast time", 28, base, options: casts)
                number("Cooldown ms", 29, base)
                indexPicker("Range", 46, base, options: ranges)
                indexPicker("Duration", 40, base, options: durations)
                indexPicker("Power", 41, base, options: [(0, "Mana"), (1, "Rage"), (2, "Focus"), (3, "Energy"), (6, "Runic Power")])
                number("Cost", 42, base, help: "Rage and runic power in tenths (100 = 10)")
                number("Cost % of base", 204, base, width: 60)
                number("Spell level", 39, base, width: 60)
            }
        }
    }

    private func effect(_ e: Int, _ base: Data) -> some View {
        let type = Int(spell.value(71 + e, base: base))
        let effectOptions = [(0, "None")] + SpellBook.effectNames.sorted { $0.value < $1.value }.map { ($0.key, $0.value) }
        let auraOptions = [(0, "None")] + SpellBook.auraNames.sorted { $0.value < $1.value }.map { ($0.key, $0.value) }
        let targets = [(0, "—")] + SpellBook.targetNames.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        let radii = [(0, "—")] + book.radii.sorted { $0.value < $1.value }.map { ($0.key, "\(Int($0.value)) yd") }
        return section("EFFECT \(e + 1)") {
            FlowLayout(spacing: 14, lineSpacing: 10) {
                indexPicker("Effect", 71 + e, base, options: effectOptions)
                if type != 0 {
                    if [6, 27, 35, 119, 128, 129, 143].contains(type) { indexPicker("Aura", 95 + e, base, options: auraOptions) }
                    HStack(spacing: 4) {
                        Text("Value").font(.caption).foregroundStyle(Wow.muted)
                        TextField("", value: Binding(get: { Int(spell.value(80 + e, base: base)) + 1 }, set: { spell.set(80 + e, Int32($0 - 1)) }),
                                  format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 80)
                    }
                    .help("The amount ($s): damage, healing, stat bonus …")
                    number("Random +", 74 + e, base, width: 60, help: "Die sides: the value goes up to value + this − 1")
                    number("Every ms", 98 + e, base, width: 70, help: "Tick time for periodic auras")
                    indexPicker("Target", 86 + e, base, options: targets)
                    indexPicker("Radius", 92 + e, base, options: radii)
                    number("Misc", 110 + e, base, width: 70, help: "Depends on the effect (stat, school, creature entry …)")
                    HStack(spacing: 4) {
                        Text("Triggers").font(.caption).foregroundStyle(Wow.muted)
                        SpellField(value: Binding(get: { .integer(Int64(spell.value(116 + e, base: base))) }, set: { spell.set(116 + e, Int32($0.int ?? 0)) }), compact: true)
                            .frame(width: 280)
                    }
                }
            }
        }
    }

    private func extras(_ base: Data) -> some View {
        section("PROCS & STACKS") {
            FlowLayout(spacing: 14, lineSpacing: 10) {
                number("Proc chance %", 35, base, width: 60)
                number("Charges", 36, base, width: 60)
                number("Stacks", 49, base, width: 60)
                number("Max targets", 212, base, width: 60)
            }
        }
    }

    // MARK: Saving

    private func save() async {
        guard let db = app.db, let chain = app.client, let schema = try? await db.schema("spell_dbc") else { return }
        saving = true; defer { saving = false }
        let before = app.clientPatch.project.spells ?? []
        var list = before
        list.removeAll { $0.id == spell.id }
        list.append(spell)
        let s = spell
        guard let t = app.clientPatch.spellTables(chain: chain, spells: [s]), let rec = t.spell.record(id: UInt32(s.id)) else { return }
        let row = t.spell.serverRow(rec, schema: schema)
        var sql = ["DELETE FROM `spell_dbc` WHERE `ID` = \(s.id);"]
        if let ins = SQLBuilder.insert("spell_dbc", schema: schema, rows: [row]) { sql.append(ins) }
        do {
            try await db.transaction(sql)
            app.clientPatch.project.spells = list
            app.clientPatch.save()
            app.journal.add(ChangeEntry(title: "Custom spell \(s.name) (\(s.id))", sql: sql.joined(separator: "\n"), database: db.worldName))
            saved = s
            app.show(.success, "Saved — restart the server, and rebuild the client patch")
        } catch {
            app.show(.error, error.localizedDescription)
        }
    }

    private func delete() async {
        guard let db = app.db else { return }
        let sql = ["DELETE FROM `spell_dbc` WHERE `ID` = \(spell.id);"]
        do {
            try await db.transaction(sql)
            app.clientPatch.project.spells?.removeAll { $0.id == spell.id }
            app.clientPatch.save()
            app.journal.add(ChangeEntry(title: "Deleted custom spell \(spell.name) (\(spell.id))", sql: sql[0], database: db.worldName))
            app.show(.success, "Deleted \(spell.name)")
        } catch { app.show(.error, error.localizedDescription) }
    }
}

/// Spell icons from the client (SpellIcon.dbc) and your own patch icons.
struct SpellIconPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let book: SpellBook
    let pick: (Int, String?) -> Void
    @State private var query = ""

    var body: some View {
        let q = query.lowercased()
        let icons = book.iconPaths.filter { !$0.value.isEmpty && (q.isEmpty || $0.value.lowercased().contains(q)) }.sorted { $0.value < $1.value }.prefix(400)
        VStack(spacing: 0) {
            HStack {
                Text("Choose an Icon").font(Wow.font(20)).foregroundStyle(Wow.gold)
                Spacer()
                TextField("Search icon names (fire, frost, sword …)", text: $query).textFieldStyle(.roundedBorder).frame(width: 300)
            }
            .padding(16)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !app.clientPatch.project.icons.isEmpty {
                        Text("YOUR ICONS").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 52))], spacing: 8) {
                            ForEach(app.clientPatch.project.icons) { i in
                                Button { pick(0, i.name); dismiss() } label: {
                                    WowIconSlot(image: app.clientPatch.image(i.file), symbol: "photo", tint: .pink, size: 44)
                                }
                                .buttonStyle(.plain).help(i.name)
                            }
                        }
                    }
                    Text("GAME ICONS").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 52))], spacing: 8) {
                        ForEach(Array(icons), id: \.key) { id, path in
                            Button { pick(id, nil); dismiss() } label: { SpellBookIcon(path: path, size: 44) }
                                .buttonStyle(.plain).help(path.components(separatedBy: "\\").last ?? path)
                        }
                    }
                }
                .padding(12)
            }
            HStack { Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(WowSecondaryButtonStyle()) }.padding(12)
        }
        .frame(width: 720, height: 600)
        .background(WowBackground())
    }
}
