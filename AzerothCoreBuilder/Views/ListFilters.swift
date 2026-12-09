import SwiftUI

/// A filter offered above a record list (quality, zone, level …).
struct ListFilterDef: Identifiable {
    struct Option: Hashable {
        let label: String
        let sql: String
        var value: Int64? = nil
        var tint: Color? = nil
        static func == (a: Self, b: Self) -> Bool { a.sql == b.sql }
        func hash(into h: inout Hasher) { h.combine(sql) }
    }
    enum Kind {
        /// Pick one of these (each option carries its own WHERE condition)
        case options([Option])
        /// Numeric range; `upper` set means "overlaps lo…hi" for min/max column pairs
        case range(column: String, upper: String?)
        /// Templates spawned in a zone (from the client's terrain)
        case spawnZone
        /// quest_template.QuestSortID > 0 is the quest's zone
        case questZone
        /// Item subclass — options depend on the chosen class
        case itemSubclass
    }
    let id: String
    let label: String
    let kind: Kind

    static func options(_ column: String, _ e: EnumDef, tint: ((Int64) -> Color)? = nil) -> Kind {
        .options(e.options.map { Option(label: $0.1, sql: "\(SQL.ident(column)) = \($0.0)", value: $0.0, tint: tint?($0.0)) })
    }

    static func flags(_ column: String, _ list: [(Int64, String)]) -> Kind {
        .options(list.map { Option(label: $0.1, sql: "(\(SQL.ident(column)) & \($0.0)) <> 0", value: $0.0) })
    }

    static func filters(for kind: EntityKind) -> [ListFilterDef] {
        switch kind {
        case .creature:
            return [
                .init(id: "zone", label: "Zone", kind: .spawnZone),
                .init(id: "level", label: "Level", kind: .range(column: "minlevel", upper: "maxlevel")),
                .init(id: "type", label: "Type", kind: options("type", GameEnums.creatureType)),
                .init(id: "rank", label: "Rank", kind: options("rank", GameEnums.creatureRank)),
                .init(id: "role", label: "Role", kind: flags("npcflag", [
                    (0x2, "Quest Giver"), (0x80, "Vendor"), (0x10, "Trainer"), (0x1000, "Repairs"), (0x2000, "Flight Master"),
                    (0x10000, "Innkeeper"), (0x20000, "Banker"), (0x200000, "Auctioneer"), (0x400000, "Stable Master"), (0x1, "Gossip"),
                ])),
                .init(id: "ai", label: "Script", kind: .options([
                    Option(label: "SmartAI", sql: "`AIName` = 'SmartAI'"),
                    Option(label: "C++ script", sql: "`ScriptName` <> ''"),
                    Option(label: "No script", sql: "`AIName` = '' AND `ScriptName` = ''"),
                ])),
            ]
        case .item:
            return [
                .init(id: "quality", label: "Quality", kind: options("Quality", GameEnums.itemQuality, tint: { Theme.tooltipQualityColor($0) })),
                .init(id: "class", label: "Class", kind: options("class", GameEnums.itemClass)),
                .init(id: "subclass", label: "Subclass", kind: .itemSubclass),
                .init(id: "slot", label: "Slot", kind: options("InventoryType", GameEnums.inventoryType)),
                .init(id: "ilvl", label: "Item Level", kind: .range(column: "ItemLevel", upper: nil)),
                .init(id: "req", label: "Req. Level", kind: .range(column: "RequiredLevel", upper: nil)),
            ]
        case .quest:
            return [
                .init(id: "zone", label: "Zone", kind: .questZone),
                .init(id: "level", label: "Level", kind: .range(column: "QuestLevel", upper: nil)),
                .init(id: "min", label: "Min Level", kind: .range(column: "MinLevel", upper: nil)),
                .init(id: "type", label: "Type", kind: options("QuestInfoID", GameEnums.questInfo)),
                .init(id: "repeat", label: "Repeatable", kind: .options([
                    Option(label: "Repeatable", sql: "(`SpecialFlags` & 1) <> 0"),
                    Option(label: "Daily", sql: "(`Flags` & 4096) <> 0"),
                    Option(label: "Weekly", sql: "(`Flags` & 32768) <> 0"),
                ])),
            ]
        case .gameObject:
            return [
                .init(id: "zone", label: "Zone", kind: .spawnZone),
                .init(id: "type", label: "Type", kind: options("type", GameEnums.gameObjectType)),
            ]
        }
    }
}

/// The value chosen for one filter.
struct ActiveFilter: Equatable {
    var label: String
    var sql: String = ""
    var value: Int64? = nil
    /// Spawn zone — the SQL is built when the list loads (the zone index may still be building)
    var zone: Int64? = nil
}

// MARK: - Chips

/// Row of filter chips shown under the search field.
struct FilterBar: View {
    @Environment(AppModel.self) private var app
    @Bindable var list: EntityListModel
    @State private var showBulk = false

    var body: some View {
        FlowLayout(spacing: 5, lineSpacing: 5) {
            ForEach(list.filterDefs) { def in
                FilterChip(list: list, def: def)
            }
            if !list.active.isEmpty {
                Button("Clear") { list.active = [:]; list.scheduleReload(immediate: true) }
                    .buttonStyle(.borderless).font(.caption).foregroundStyle(Wow.goldSoft)
            }
            Button { showBulk = true } label: { Label("Bulk Edit…", systemImage: "slider.horizontal.below.square.and.square.filled") }
                .buttonStyle(.borderless).font(.caption).foregroundStyle(Wow.goldSoft)
                .disabled(list.rows.isEmpty)
                .help("Change one field on every \(list.def.kind.singular.lowercased()) matching the current search and filters")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showBulk) { BulkEditSheet(list: list) }
    }
}

private struct FilterChip: View {
    @Environment(AppModel.self) private var app
    @Bindable var list: EntityListModel
    let def: ListFilterDef
    @State private var showPopover = false

    var body: some View {
        let active = list.active[def.id]
        Group {
            switch def.kind {
            case .options(let opts): menu(opts, active)
            case .itemSubclass:
                let cls = list.active["class"]?.value
                if let cls, let subs = GameEnums.itemSubclasses[cls] {
                    menu(subs.map { .init(label: $0.1, sql: "`subclass` = \($0.0)", value: $0.0) }, active)
                }
            case .range, .spawnZone, .questZone:
                Button { showPopover = true } label: { chipLabel(active) }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showPopover, arrowEdge: .bottom) { popover }
            }
        }
    }

    /// Options open in a small popover (macOS menus would drop the chip styling).
    private func menu(_ opts: [ListFilterDef.Option], _ active: ActiveFilter?) -> some View {
        Button { showPopover = true } label: { chipLabel(active) }
            .buttonStyle(.plain)
            .popover(isPresented: $showPopover, arrowEdge: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        optionRow("Any \(def.label)", tint: nil, selected: active == nil) { set(nil) }
                        Divider().padding(.vertical, 3)
                        ForEach(opts, id: \.self) { o in
                            optionRow(o.label, tint: o.tint, selected: active?.sql == o.sql) {
                                set(ActiveFilter(label: o.label, sql: o.sql, value: o.value))
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(width: 230, height: min(CGFloat(opts.count + 1) * 25 + 30, 420))
            }
    }

    private func optionRow(_ label: String, tint: Color?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            showPopover = false
            action()
        } label: {
            HStack {
                Text(label).foregroundStyle(tint ?? .primary)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Wow.gold) }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Wow.red.opacity(0.35) : .clear))
    }

    private func chipLabel(_ active: ActiveFilter?) -> some View {
        HStack(spacing: 4) {
            Text(active.map { "\(def.label): \($0.label)" } ?? def.label).lineLimit(1)
            Image(systemName: active == nil ? "chevron.down" : "xmark.circle.fill")
                .font(.system(size: 9, weight: .bold))
                .onTapGesture { if active != nil { set(nil) } }
        }
        .font(.system(size: 11.5, weight: active == nil ? .regular : .semibold))
        .foregroundStyle(active == nil ? Wow.cream.opacity(0.85) : Wow.gold)
        .padding(.horizontal, 8).padding(.vertical, 3.5)
        .background(RoundedRectangle(cornerRadius: 4).fill(active == nil ? Color.black.opacity(0.35) : Wow.red.opacity(0.75)))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(active == nil ? Wow.goldDark : Wow.goldSoft, lineWidth: 1))
        .contentShape(Rectangle())
    }

    private func set(_ v: ActiveFilter?) {
        list.active[def.id] = v
        if def.id == "class" { list.active["subclass"] = nil }
        list.scheduleReload(immediate: true)
    }

    @ViewBuilder private var popover: some View {
        switch def.kind {
        case .range(let column, let upper):
            RangePopover(title: def.label, initial: list.active[def.id]) { lo, hi in
                showPopover = false
                guard lo != nil || hi != nil else { set(nil); return }
                let low = upper ?? column   // for min/max pairs: overlaps lo…hi
                var parts: [String] = []
                if let lo { parts.append("\(SQL.ident(low)) >= \(lo)") }
                if let hi { parts.append("\(SQL.ident(column)) <= \(hi)") }
                let label = lo == hi ? "\(lo!)" : "\(lo.map(String.init) ?? "…")–\(hi.map(String.init) ?? "…")"
                set(ActiveFilter(label: label, sql: parts.joined(separator: " AND ")))
            }
        case .spawnZone:
            ZonePopover(kind: list.def.kind, source: .spawns) { id, name in
                showPopover = false
                set(ActiveFilter(label: name, zone: id))
            }
        case .questZone:
            ZonePopover(kind: .quest, source: .questSort(list.questZones)) { id, name in
                showPopover = false
                set(ActiveFilter(label: name, sql: "`QuestSortID` = \(id)", value: id))
            }
        default: EmptyView()
        }
    }
}

private struct RangePopover: View {
    let title: String
    let initial: ActiveFilter?
    let apply: (Int64?, Int64?) -> Void
    @State private var lo = ""
    @State private var hi = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).wowHeadline(14)
            HStack {
                TextField("from", text: $lo).frame(width: 70)
                Text("–")
                TextField("to", text: $hi).frame(width: 70)
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { apply(Int64(lo), Int64(hi)) }
            HStack {
                Button("Clear") { apply(nil, nil) }
                Spacer()
                Button("Apply") { apply(Int64(lo), Int64(hi)) }.buttonStyle(WowButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 220)
    }
}

private struct ZonePopover: View {
    enum Source { case spawns; case questSort([Int64: Int]) }
    @Environment(AppModel.self) private var app
    let kind: EntityKind
    let source: Source
    let pick: (Int64, String) -> Void
    @State private var search = ""

    var body: some View {
        let zones = app.spawnZones
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search zones", text: $search).textFieldStyle(.roundedBorder)
            switch (source, zones.state) {
            case (.spawns, .building), (.spawns, .idle):
                HStack { ProgressView().controlSize(.small); Text("Finding the zone of every spawn…").font(.caption).foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 120)
            case (.spawns, .unavailable(let why)):
                Text(why).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            default:
                let counts: [Int64: Int] = { if case .questSort(let c) = source { return c } else { return zones.zones(for: kind) } }()
                let rows = counts.map { (id: $0.key, name: app.dbc.areas[$0.key] ?? "Zone \($0.key)", count: $0.value) }
                    .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
                    .sorted { $0.name < $1.name }
                List(rows, id: \.id) { z in
                    Button { pick(z.id, z.name) } label: {
                        HStack {
                            Text(z.name)
                            Spacer()
                            Text("\(z.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
                .frame(height: 300)
            }
        }
        .padding(12)
        .frame(width: 280)
        .task { if case .spawns = source { await app.spawnZones.build(app) } }
    }
}
