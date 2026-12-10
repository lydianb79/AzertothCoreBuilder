import SwiftUI

/// One row of a *_loot_template table.
struct LootRow: Sendable {
    var item: Int64, reference: Int64, chance: Double, questRequired: Bool, lootMode: Int64, group: Int64, minCount: Int64, maxCount: Int64

    init(_ v: [String: SQLValue]) {
        func i(_ k: String) -> Int64 { v.first { $0.key.caseInsensitiveCompare(k) == .orderedSame }?.value.int ?? 0 }
        func d(_ k: String) -> Double { v.first { $0.key.caseInsensitiveCompare(k) == .orderedSame }?.value.double ?? 0 }
        item = i("Item"); reference = i("Reference"); chance = d("Chance"); questRequired = i("QuestRequired") != 0
        lootMode = i("LootMode"); group = i("GroupId"); minCount = i("MinCount"); maxCount = i("MaxCount")
    }
}

/// Rolls loot the way AzerothCore does (LootTemplate::Process): group 0 rows roll on their own; each other group
/// gives at most one item — first the rows with a chance, then one of the equal-chance (0 %) rows; a shared loot
/// table (Reference) is rolled MaxCount times.
struct LootSimulation: Sendable {
    struct Result: Sendable, Identifiable {
        var item: Int64
        var kills = 0          // kills that dropped it
        var total = 0          // items in all those kills
        var via: Set<String> = []
        var id: Int64 { item }
    }

    let root: [LootRow]
    let references: [Int64: [LootRow]]
    var includeQuest = true
    var lootMode: Int64 = 1

    func run(kills: Int) -> (results: [Result], empty: Int, perKill: Double) {
        var results: [Int64: Result] = [:]
        var empty = 0, items = 0
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<kills {
            var drop: [Int64: (count: Int, via: String)] = [:]
            process(root, via: "", depth: 0, into: &drop, &rng)
            if drop.isEmpty { empty += 1 }
            for (item, d) in drop {
                results[item, default: Result(item: item)].kills += 1
                results[item]!.total += d.count
                results[item]!.via.insert(d.via)
                items += d.count
            }
        }
        return (results.values.sorted { $0.kills > $1.kills }, empty, Double(items) / Double(max(kills, 1)))
    }

    private func usable(_ r: LootRow) -> Bool { (includeQuest || !r.questRequired) && (r.lootMode & lootMode) != 0 }

    private func process(_ rows: [LootRow], via: String, depth: Int, into drop: inout [Int64: (count: Int, via: String)], _ rng: inout SystemRandomNumberGenerator) {
        guard depth < 6 else { return }
        for r in rows where r.group == 0 && usable(r) {
            guard r.chance >= 100 || Double.random(in: 0..<100, using: &rng) < r.chance else { continue }
            give(r, via: via, depth: depth, into: &drop, &rng)
        }
        let groups = Set(rows.map(\.group)).filter { $0 > 0 }
        for g in groups.sorted() {
            let members = rows.filter { $0.group == g && usable($0) }
            let explicit = members.filter { $0.chance > 0 }, equal = members.filter { $0.chance == 0 }
            var roll = Double.random(in: 0..<100, using: &rng)
            var chosen: LootRow?
            for e in explicit {
                if e.chance >= 100 { chosen = e; break }
                roll -= e.chance
                if roll < 0 { chosen = e; break }
            }
            if chosen == nil, !equal.isEmpty { chosen = equal.randomElement(using: &rng) }
            if let c = chosen { give(c, via: via.isEmpty ? "group \(g)" : via, depth: depth, into: &drop, &rng) }
        }
    }

    private func give(_ r: LootRow, via: String, depth: Int, into drop: inout [Int64: (count: Int, via: String)], _ rng: inout SystemRandomNumberGenerator) {
        if r.reference != 0 {
            let ref = abs(r.reference)
            for _ in 0..<max(1, r.maxCount) {
                process(references[ref] ?? [], via: "shared loot \(ref)", depth: depth + 1, into: &drop, &rng)
            }
        } else {
            let lo = max(1, Int(r.minCount)), hi = max(lo, Int(r.maxCount))
            let n = Int.random(in: lo...hi, using: &rng)
            drop[r.item] = ((drop[r.item]?.count ?? 0) + n, via.isEmpty ? "own chance" : via)
        }
    }

    /// Setups that make items drop less (or never) than the table suggests.
    func warnings(missingItems: Set<Int64>) -> [String] {
        var out: [String] = []
        func check(_ rows: [LootRow], _ name: String) {
            for g in Set(rows.map(\.group)).sorted() where g > 0 {
                let m = rows.filter { $0.group == g && $0.lootMode & lootMode != 0 }
                let sum = m.filter { $0.chance > 0 }.reduce(0) { $0 + $1.chance }
                if sum > 100.01 { out.append("\(name) group \(g): chances add up to \(Self.pct(sum)) — the rows after 100 % never drop.") }
                if sum >= 99.99 && m.contains(where: { $0.chance == 0 }) {
                    out.append("\(name) group \(g): the explicit chances reach 100 %, so its equal-chance (0 %) rows never drop.")
                }
            }
            for r in rows where r.group == 0 && r.chance <= 0 && r.reference == 0 {
                out.append("\(name): item \(r.item) has 0 % chance outside a group and never drops.")
            }
            for r in rows where r.reference != 0 && (references[abs(r.reference)]?.isEmpty ?? true) {
                out.append("\(name): shared loot table \(abs(r.reference)) is empty or missing.")
            }
            for r in rows where r.reference == 0 && r.minCount > r.maxCount {
                out.append("\(name): item \(r.item) has MinCount above MaxCount.")
            }
            for r in rows where r.reference == 0 && missingItems.contains(r.item) {
                out.append("\(name): item \(r.item) doesn't exist in item_template.")
            }
        }
        check(root, "This table")
        for (k, rows) in references.sorted(by: { $0.key < $1.key }) { check(rows, "Shared loot \(k)") }
        return Array(NSOrderedSet(array: out)) as? [String] ?? out
    }

    static func pct(_ v: Double) -> String { v >= 10 || v == v.rounded() ? String(format: "%.0f %%", v) : String(format: "%.1f %%", v) }
}

/// "Kill it 1,000 times": drop rates of a loot table including its shared loot tables, plus setup warnings.
struct LootSimulatorSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let title: String
    @State var rows: [LootRow]
    /// Changes a row's Chance in the table being edited: (column "Item" or "Reference", its value, new chance)
    var onSetChance: ((String, Int64, Double) -> Void)? = nil
    @State private var targets: [Int64: String] = [:]
    @State private var references: [Int64: [LootRow]] = [:]
    @State private var loaded = false
    @State private var kills = 1000
    @State private var includeQuest = true
    @State private var mode: Int64 = 1
    @State private var outcome: (results: [LootSimulation.Result], empty: Int, perKill: Double)?
    @State private var warnings: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Loot Simulator").font(Wow.font(20)).foregroundStyle(Wow.gold)
                    Text(title).font(.callout).foregroundStyle(Wow.muted)
                }
                Spacer()
                Picker("Kills", selection: $kills) {
                    Text("100").tag(100); Text("1,000").tag(1000); Text("10,000").tag(10000); Text("100,000").tag(100_000)
                }
                .fixedSize()
                Picker("Mode", selection: $mode) {
                    Text("Normal").tag(Int64(1)); Text("Hard mode 1").tag(Int64(2)); Text("Hard mode 2").tag(Int64(4))
                }
                .fixedSize()
                .help("Loot mode: some boss tables have extra rows for hard modes")
                Toggle("Quest items", isOn: $includeQuest).toggleStyle(.checkbox)
                    .help("Count quest-only items (as if every killer had the quest)")
                Button("Roll Again") { run() }.disabled(!loaded)
            }
            .buttonStyle(WowSecondaryButtonStyle())
            .padding(16)
            Divider()
            if let o = outcome {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 24) {
                            stat("Items per kill", String(format: "%.2f", o.perKill))
                            stat("Kills with no loot", LootSimulation.pct(Double(o.empty) / Double(kills) * 100))
                            stat("Different items", "\(o.results.count)")
                        }
                        if !warnings.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(warnings, id: \.self) { w in
                                    Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 6).fill(.orange.opacity(0.1)))
                        }
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                            GridRow {
                                Text("Item"); Text("Drops in"); Text(""); Text("Avg. count"); Text("Comes from"); Text("Want")
                            }
                            .font(.caption.weight(.semibold)).foregroundStyle(Wow.muted)
                            ForEach(o.results) { r in
                                let p = Double(r.kills) / Double(kills) * 100
                                GridRow {
                                    ItemLink(id: r.item).frame(width: 260, alignment: .leading)
                                    Text(LootSimulation.pct(p)).monospacedDigit().foregroundStyle(Wow.cream)
                                    ProgressView(value: min(1, p / 100)).frame(width: 120).tint(Wow.goldSoft)
                                    Text(String(format: "%.1f", Double(r.total) / Double(max(r.kills, 1)))).monospacedDigit()
                                    Text(r.via.sorted().joined(separator: ", ")).font(.caption).foregroundStyle(Wow.muted)
                                    targetCell(r, observed: p)
                                }
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView("Loading shared loot tables…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text("Uses the rows as they are now, including unsaved changes. Same rules as the server; rates vary a little between runs.")
                    .font(.caption).foregroundStyle(Wow.muted)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(WowButtonStyle())
            }
            .padding(12)
        }
        .frame(width: 900, height: 640)
        .background(WowBackground())
        .task { await load(); run() }
        .onChange(of: kills) { run() }
        .onChange(of: includeQuest) { run() }
        .onChange(of: mode) { run() }
    }

    /// Type a wanted drop rate; get the Chance to set (scaled from the simulated rate) and apply it.
    @ViewBuilder
    private func targetCell(_ r: LootSimulation.Result, observed: Double) -> some View {
        HStack(spacing: 4) {
            TextField("%", text: Binding(get: { targets[r.item] ?? "" }, set: { targets[r.item] = $0 }))
                .textFieldStyle(.roundedBorder).frame(width: 52)
            if let want = Double((targets[r.item] ?? "").replacingOccurrences(of: ",", with: ".")), want > 0, let s = suggestion(r, want: want, observed: observed) {
                Text("→ \(s.label)").font(.caption).foregroundStyle(Wow.goldSoft).lineLimit(1)
                    .help(s.help)
                if let apply = onSetChance {
                    Button("Apply") {
                        apply(s.column, s.key, s.chance)
                        if let i = rows.firstIndex(where: { (s.column == "Item" ? $0.item : abs($0.reference)) == s.key && (s.column == "Item") == ($0.reference == 0) }) {
                            rows[i].chance = s.chance
                        }
                        targets[r.item] = nil
                        run()
                    }
                    .buttonStyle(WowSecondaryButtonStyle()).controlSize(.mini)
                }
            }
        }
    }

    private struct Suggestion { var column: String; var key: Int64; var chance: Double; var label: String; var help: String }

    private func suggestion(_ r: LootSimulation.Result, want: Double, observed: Double) -> Suggestion? {
        func round(_ v: Double) -> Double { min(100, (v * 100).rounded() / 100) }
        if let own = rows.first(where: { $0.item == r.item && $0.reference == 0 }) {
            let base = own.chance
            let new = base > 0 && observed > 0 ? round(base * want / observed) : round(want)
            let note = own.group > 0 && base == 0 ? " It's an equal-chance row in group \(own.group); this makes it an explicit chance." : ""
            return Suggestion(column: "Item", key: r.item, chance: new, label: "Chance \(LootSimulation.pct(new))",
                              help: "Set this row's Chance from \(LootSimulation.pct(base)) to \(LootSimulation.pct(new)).\(note) Roll again to check.")
        }
        // Comes from a shared loot table: scale the reference row of this table
        guard let via = r.via.first(where: { $0.hasPrefix("shared loot ") }), let ref = Int64(via.dropFirst("shared loot ".count)),
              let refRow = rows.first(where: { abs($0.reference) == ref }) else { return nil }
        let base = refRow.chance > 0 ? refRow.chance : 100
        let new = round(base * want / max(observed, 0.0001))
        return Suggestion(column: "Reference", key: ref, chance: new, label: "shared loot \(ref) at \(LootSimulation.pct(new))",
                          help: "The item comes from shared loot table \(ref). Changing the reference row's Chance from \(LootSimulation.pct(base)) to \(LootSimulation.pct(new)) changes every item of that table for this creature." + (new >= 100 ? " Even 100 % may not be enough — raise MaxCount or the item's chance inside the shared table." : ""))
    }

    private func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k.uppercased()).font(Wow.font(10)).tracking(1.1).foregroundStyle(Wow.goldDim)
            Text(v).font(Wow.font(20)).foregroundStyle(Wow.cream)
        }
    }

    /// Shared loot tables used by the rows (and by those tables, a few levels deep).
    private func load() async {
        guard let db = app.db else { return }
        var refs: [Int64: [LootRow]] = [:]
        var todo = Set(rows.filter { $0.reference != 0 }.map { abs($0.reference) })
        var depth = 0
        while !todo.isEmpty && depth < 5 {
            let ids = todo.subtracting(refs.keys)
            todo = []
            guard !ids.isEmpty else { break }
            let r = (try? await db.fetchRows("reference_loot_template", where: "`Entry` IN (\(ids.map(String.init).joined(separator: ",")))")) ?? []
            for id in ids { refs[id] = [] }
            for v in r {
                let key = v.first { $0.key.caseInsensitiveCompare("Entry") == .orderedSame }?.value.int ?? 0
                let row = LootRow(v)
                refs[key, default: []].append(row)
                if row.reference != 0 { todo.insert(abs(row.reference)) }
            }
            depth += 1
        }
        references = refs
        loaded = true
    }

    private func run() {
        guard loaded else { return }
        var sim = LootSimulation(root: rows, references: references)
        sim.includeQuest = includeQuest
        sim.lootMode = mode
        let n = kills
        let o = sim.run(kills: n)
        outcome = o
        for r in o.results { _ = app.names.item(r.item) }
        let allItems = Set((rows + references.values.flatMap { $0 }).filter { $0.reference == 0 }.map(\.item))
        let missing = allItems.filter { app.names.name(.item, $0) == "" }
        warnings = sim.warnings(missingItems: missing)
    }
}
