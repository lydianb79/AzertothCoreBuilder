import SwiftUI

/// Renders the right control for a column based on its FieldSpec and SQL type.
struct FieldControl: View {
    @Environment(AppModel.self) private var app
    let spec: FieldSpec
    let column: ColumnInfo?
    @Binding var value: SQLValue
    /// Reads sibling values (for dependent enums).
    var sibling: (String) -> SQLValue = { _ in .null }
    var compact = false

    var body: some View {
        switch effectiveKind {
        case .text: TextField("", text: textBinding).textFieldStyle(.roundedBorder)
        case .multiline: MultilineField(text: textBinding)
        case .integer: IntegerField(value: $value, range: column?.integerRange)
        case .display(let catalog): DisplayField(catalog: catalog, value: $value, compact: compact)
        case .sound: SoundField(value: $value, compact: compact)
        case .decimal: DecimalField(value: $value)
        case .bool:
            Toggle("", isOn: Binding(get: { (value.int ?? 0) != 0 }, set: { value = .integer($0 ? 1 : 0) }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
        case .enumeration(let e): EnumPicker(def: e, value: $value)
        case .dependentEnum(let on, let options): EnumPicker(def: options(sibling(on).int ?? 0), value: $value)
        case .flags(let f): FlagsField(def: f, value: $value, title: spec.label)
        case .reference(let k): ReferenceField(kind: k, value: $value, compact: compact)
        case .dbc(let l): DBCField(lookup: l, value: $value, compact: compact)
        case .money: MoneyField(value: $value)
        case .suggestions(let s): SuggestionField(text: textBinding, suggestions: s)
        case .milliseconds: UnitField(value: $value, unit: "ms", hint: { String(format: "%.2fs", Double($0) / 1000) }, range: column?.integerRange)
        case .seconds: UnitField(value: $value, unit: "s", hint: { Self.duration($0) }, range: column?.integerRange)
        case .auto: EmptyView()
        }
    }

    private var effectiveKind: FieldKind {
        if case .auto = spec.kind {
            guard let c = column else { return .text }
            if c.isInteger { return .integer }
            if c.isDecimal { return .decimal }
            if c.isLongText { return .multiline }
            return .text
        }
        return spec.kind
    }

    private var textBinding: Binding<String> {
        Binding(get: { value.string }, set: { value = .text($0) })
    }

    static func duration(_ s: Int64) -> String {
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }
}

// MARK: - Primitive fields

struct IntegerField: View {
    @Binding var value: SQLValue
    var range: ClosedRange<Int64>?
    var width: CGFloat? = nil

    var body: some View {
        TextField("", value: Binding<Int64>(
            get: { value.int ?? 0 },
            set: { v in
                var n = v
                if let r = range { n = min(max(v, r.lowerBound), r.upperBound) }
                value = .integer(n)
            }), format: .number.grouping(.never))
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .frame(width: width)
            .frame(maxWidth: width == nil ? 160 : nil, alignment: .leading)
    }
}

struct DecimalField: View {
    @Binding var value: SQLValue
    var body: some View {
        TextField("", value: Binding<Double>(get: { value.double ?? 0 }, set: { value = .double($0) }),
                  format: .number.grouping(.never).precision(.fractionLength(0...6)))
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .frame(maxWidth: 160, alignment: .leading)
    }
}

struct UnitField: View {
    @Binding var value: SQLValue
    let unit: String
    let hint: (Int64) -> String
    var range: ClosedRange<Int64>?
    var body: some View {
        HStack(spacing: 6) {
            IntegerField(value: $value, range: range, width: 90)
            Text(unit).foregroundStyle(.secondary)
            Text(hint(value.int ?? 0)).font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MultilineField: View {
    @Binding var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 70, maxHeight: 220)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            HStack(spacing: 8) {
                ForEach(["$N name", "$C class", "$R race", "$B newline", "$g male:female;"], id: \.self) { t in
                    Text(t).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                }
                Spacer()
                Text("\(text.count) chars").font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }
}

struct SuggestionField: View {
    @Binding var text: String
    let suggestions: [String]
    var body: some View {
        HStack(spacing: 4) {
            TextField("", text: $text).textFieldStyle(.roundedBorder)
            Menu {
                ForEach(suggestions, id: \.self) { s in
                    Button(s.isEmpty ? "(none)" : s) { text = s }
                }
            } label: { Image(systemName: "chevron.down") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

struct EnumPicker: View {
    let def: EnumDef
    @Binding var value: SQLValue

    var body: some View {
        let current = value.int ?? 0
        let known = def.options.contains { $0.0 == current }
        Picker("", selection: Binding(get: { current }, set: { value = .integer($0) })) {
            ForEach(def.options, id: \.0) { opt in
                Text("\(opt.1)").tag(opt.0)
            }
            if !known {
                Divider()
                Text("Other (\(current))").tag(current)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(maxWidth: 260, alignment: .leading)
    }
}

struct MoneyField: View {
    @Binding var value: SQLValue
    var body: some View {
        let copper = value.int ?? 0
        let p = Money.parts(copper)
        HStack(spacing: 4) {
            part(p.g, color: Color(red: 0.9, green: 0.7, blue: 0.0), width: 64) { value = .integer($0 * 10000 + p.s * 100 + p.c) }
            part(p.s, color: Color(white: 0.6), width: 40) { value = .integer(p.g * 10000 + min($0, 99) * 100 + p.c) }
            part(p.c, color: Color(red: 0.75, green: 0.45, blue: 0.2), width: 40) { value = .integer(p.g * 10000 + p.s * 100 + min($0, 99)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func part(_ v: Int64, color: Color, width: CGFloat, set: @escaping (Int64) -> Void) -> some View {
        HStack(spacing: 3) {
            TextField("", value: Binding(get: { v }, set: { set(max(0, $0)) }), format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .frame(width: width)
            Circle().fill(color.gradient).frame(width: 10, height: 10)
        }
    }
}

// MARK: - Flags

struct FlagsField: View {
    let def: FlagDef
    @Binding var value: SQLValue
    let title: String
    @State private var showPopover = false

    var body: some View {
        let v = value.int ?? 0
        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(v == -1 ? "All" : def.summary(for: v))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(v == 0 ? .secondary : .primary)
                Spacer(minLength: 4)
                Text("0x" + String(UInt32(truncatingIfNeeded: v), radix: 16, uppercase: true))
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            FlagsPopover(def: def, value: $value, title: title)
        }
    }
}

private struct FlagsPopover: View {
    let def: FlagDef
    @Binding var value: SQLValue
    let title: String

    var body: some View {
        let raw = value.int ?? 0
        let bits = UInt64(bitPattern: raw)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).wowHeadline()
                Spacer()
                Button("None") { value = .integer(0) }.controlSize(.small)
                if def.bits.count <= 12 {
                    Button("All") { value = .integer(-1) }.controlSize(.small)
                        .help("-1 means \"all\" for class/race masks")
                }
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
                    ForEach(def.bits, id: \.0) { bit, name in
                        Toggle(isOn: Binding(
                            get: { raw == -1 || bits & bit != 0 },
                            set: { on in
                                var b = raw == -1 ? def.bits.reduce(UInt64(0)) { $0 | $1.0 } : bits
                                if on { b |= bit } else { b &= ~bit }
                                value = .integer(Int64(bitPattern: b))
                            })) {
                            Text(name).font(.callout)
                        }
                        .toggleStyle(.checkbox)
                        .help("0x" + String(bit, radix: 16, uppercase: true))
                    }
                }
            }
            .frame(maxHeight: 420)
            Divider()
            HStack {
                Text("Raw value").foregroundStyle(.secondary)
                IntegerField(value: $value, width: 140)
                Spacer()
            }
        }
        .padding(16)
        .frame(width: 460)
    }
}

// MARK: - References

struct ReferenceField: View {
    @Environment(AppModel.self) private var app
    let kind: EntityKind
    @Binding var value: SQLValue
    var compact = false
    @State private var showPicker = false

    /// Quest objectives use negative IDs for game objects.
    private var resolved: (EntityKind, Int64) {
        let v = value.int ?? 0
        if kind == .creature && v < 0 { return (.gameObject, -v) }
        return (kind, v)
    }

    var body: some View {
        let (k, id) = resolved
        HStack(spacing: 6) {
            IntegerField(value: $value, width: compact ? 72 : 90)
            if id > 0 && k == .item {
                ItemLink(id: id)
            } else if id > 0 {
                let name = app.names.name(k, id)
                Button {
                    app.open(k, id: id)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: k.icon).font(.caption2).foregroundStyle(k.tint)
                        Text(name == nil ? "…" : (name!.isEmpty ? "Not found" : name!))
                            .lineLimit(1)
                            .foregroundStyle(name == "" ? Color.red : Color.accentColor)
                    }
                }
                .buttonStyle(.plain)
                .entityTooltip(k, id)
            }
            Spacer(minLength: 0)
            Button { showPicker = true } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless)
                .help("Search \(kind.title.lowercased())")
        }
        .sheet(isPresented: $showPicker) {
            EntityPickerSheet(kind: kind) { picked in
                value = .integer(picked)
            }
        }
    }
}

struct DBCField: View {
    @Environment(AppModel.self) private var app
    let lookup: DBCLookup
    @Binding var value: SQLValue
    var compact = false

    var body: some View {
        if lookup == .spell {
            SpellField(value: $value, compact: compact)
        } else {
            plain
        }
    }

    private var plain: some View {
        let id = value.int ?? 0
        return HStack(spacing: 6) {
            IntegerField(value: $value, width: compact ? 72 : 90)
            if id != 0 {
                if lookup == .spell { SpellIconView(spellID: id) }
                if let n = app.dbcName(lookup, id) {
                    Text(n).lineLimit(1).foregroundStyle(.secondary)
                } else if app.dbc.isEmpty {
                    Text("Add DBC folder for names").font(.caption).foregroundStyle(.tertiary)
                        .help("Settings → Client Data")
                }
                if lookup == .spell {
                    Link(destination: URL(string: "https://www.wowhead.com/wotlk/spell=\(id)")!) {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .help("Open spell \(id) on Wowhead")
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Entity picker

struct EntityPickerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let kind: EntityKind
    let onPick: (Int64) -> Void

    @State private var query = ""
    @State private var rows: [(Int64, String, SQLValue)] = []
    @State private var selection: Int64?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                IconTile(symbol: kind.icon, color: kind.tint, size: 26)
                Text("Choose \(kind.singular)").font(.title3.weight(.semibold))
                Spacer()
            }
            .padding(16)
            TextField("Search by name or ID", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 16)
                .onChange(of: query) { scheduleSearch() }
                .onSubmit { pick() }
            List(rows, id: \.0, selection: $selection) { row in
                HStack {
                    Text(verbatim: "\(row.0)").monospacedDigit().foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                    Text(row.1)
                        .foregroundStyle(kind == .item ? Theme.qualityColor(row.2.int ?? 1) : .primary)
                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { selection = row.0; pick() }
            }
            .listStyle(.inset)
            .frame(minHeight: 320)
            HStack {
                Button("Clear (0)") { onPick(0); dismiss() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Choose") { pick() }.keyboardShortcut(.defaultAction).disabled(selection == nil)
            }
            .padding(16)
        }
        .frame(width: 520, height: 520)
        .task { await search() }
    }

    private func pick() {
        guard let s = selection ?? rows.first?.0 else { return }
        onPick(s)
        dismiss()
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await search()
        }
    }

    private func search() async {
        guard let db = app.db else { return }
        let def = kind.definition
        let extra = kind == .item ? ", `Quality`" : ", 0"
        var sql = "SELECT \(SQL.ident(def.primaryKey)), \(SQL.ident(def.nameColumn))\(extra) FROM \(SQL.ident(def.table))"
        let q = query.trimmingCharacters(in: .whitespaces)
        if let id = Int64(q) {
            sql += " WHERE \(SQL.ident(def.primaryKey)) = \(id) OR \(SQL.ident(def.nameColumn)) LIKE \(SQL.quote("%\(SQL.likeEscape(q))%"))"
        } else if !q.isEmpty {
            sql += " WHERE \(SQL.ident(def.nameColumn)) LIKE \(SQL.quote("%\(SQL.likeEscape(q))%"))"
        }
        sql += " ORDER BY \(SQL.ident(def.primaryKey)) LIMIT 200"
        if let r = try? await db.query(sql) {
            rows = r.rows.map { ($0[0].int ?? 0, $0[1].string, $0[2]) }
            if selection == nil || !rows.contains(where: { $0.0 == selection }) { selection = rows.first?.0 }
        }
    }
}
