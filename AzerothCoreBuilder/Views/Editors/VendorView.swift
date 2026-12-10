import SwiftUI

/// What an extended cost asks for: honor, arena points, personal rating and items.
struct ExtendedCostLabel: View {
    @Environment(AppModel.self) private var app
    let cost: SpellBook.ExtendedCost

    var body: some View {
        HStack(spacing: 8) {
            if cost.honor > 0 { Label("\(cost.honor.formatted()) Honor", systemImage: "shield.lefthalf.filled").foregroundStyle(Color(red: 1, green: 0.7, blue: 0.3)) }
            if cost.arena > 0 { Label("\(cost.arena.formatted()) Arena", systemImage: "trophy.fill").foregroundStyle(Color(red: 0.75, green: 0.55, blue: 1)) }
            if cost.rating > 0 { Text("rating \(cost.rating)").foregroundStyle(Wow.muted) }
            ForEach(Array(cost.items.enumerated()), id: \.offset) { _, it in
                HStack(spacing: 3) {
                    let info = app.names.item(Int64(it.item))
                    ItemIconView(displayID: info?.displayID ?? 0, quality: info?.quality ?? 1, size: 18)
                    Text("\(it.count)× \(info?.name ?? "item \(it.item)")").lineLimit(1).foregroundStyle(Theme.qualityColor(info?.quality ?? 1))
                }
            }
        }
        .font(.callout)
    }
}

/// An ExtendedCost field: readable cost and a picker.
struct ExtendedCostField: View {
    @Environment(AppModel.self) private var app
    @Binding var value: SQLValue
    @State private var picking = false

    var body: some View {
        let id = Int(value.int ?? 0)
        HStack(spacing: 6) {
            if id == 0 {
                Text("—").foregroundStyle(Wow.muted)
            } else if let c = app.spellBook?.extendedCosts[id] {
                ExtendedCostLabel(cost: c)
            } else {
                Text("Cost \(id)").foregroundStyle(app.spellBook == nil ? Wow.muted : .red)
            }
            Spacer(minLength: 0)
            Button { picking = true } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help("Choose an extended cost (honor, arena points, tokens)")
        }
        .task { await app.ensureSpellBook() }
        .sheet(isPresented: $picking) { ExtendedCostPicker(current: id) { value = .integer(Int64($0)) } }
    }
}

struct ExtendedCostPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let current: Int
    let pick: (Int) -> Void
    @State private var query = ""
    @State private var usage: [Int: Int] = [:]
    @State private var selected: Int?
    @State private var onlyUsed = true

    private var list: [SpellBook.ExtendedCost] {
        guard let book = app.spellBook else { return [] }
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        return book.extendedCosts.values.filter { c in
            if onlyUsed && usage[c.id] == nil && c.id != current { return false }
            if q.isEmpty { return true }
            if let n = Int(q) { return c.id == n || c.honor == n || c.arena == n || c.items.contains { $0.item == n } }
            return c.items.contains { app.names.item(Int64($0.item))?.name.lowercased().contains(q) == true }
                || (q.contains("honor") && c.honor > 0) || (q.contains("arena") && c.arena > 0)
        }
        .sorted { (usage[$0.id] ?? 0, $1.id) > (usage[$1.id] ?? 0, $0.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Extended Cost").font(Wow.font(20)).foregroundStyle(Wow.gold)
                Spacer()
                Toggle("Only costs vendors use", isOn: $onlyUsed).toggleStyle(.checkbox)
                TextField("Token item, honor, arena or ID", text: $query).textFieldStyle(.roundedBorder).frame(width: 260)
            }
            .padding(16)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(list.prefix(400)) { c in
                        HStack(spacing: 10) {
                            Text("\(c.id)").font(.caption.monospacedDigit()).foregroundStyle(Wow.muted).frame(width: 48, alignment: .trailing)
                            ExtendedCostLabel(cost: c)
                            Spacer()
                            if let n = usage[c.id] { Text("\(n) vendor item\(n == 1 ? "" : "s")").font(.caption).foregroundStyle(Wow.muted) }
                        }
                        .padding(.vertical, 4).padding(.horizontal, 8)
                        .background(RoundedRectangle(cornerRadius: 4).fill(selected == c.id ? Wow.red.opacity(0.35) : .clear))
                        .contentShape(Rectangle())
                        .onTapGesture { selected = c.id }
                        .onTapGesture(count: 2) { pick(c.id); dismiss() }
                    }
                }
                .padding(8)
            }
            Divider()
            HStack {
                Button("None (gold only)") { pick(0); dismiss() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Cost \(selected.map(String.init) ?? "")") { if let s = selected { pick(s); dismiss() } }
                    .buttonStyle(WowButtonStyle()).keyboardShortcut(.defaultAction).disabled(selected == nil)
            }
            .buttonStyle(WowSecondaryButtonStyle())
            .padding(12)
        }
        .frame(width: 780, height: 600)
        .background(WowBackground())
        .task {
            await app.ensureSpellBook()
            selected = current > 0 ? current : nil
            if let r = try? await app.db?.query("SELECT `ExtendedCost`, COUNT(*) FROM `npc_vendor` WHERE `ExtendedCost` > 0 GROUP BY 1") {
                usage = Dictionary(uniqueKeysWithValues: r.rows.map { (Int($0[0].int ?? 0), Int($0[1].int ?? 0)) })
            }
            for c in app.spellBook?.extendedCosts.values ?? [:].values where usage[c.id] != nil { for it in c.items { _ = app.names.item(Int64(it.item)) } }
        }
    }
}

/// The vendor's item list with prices, extended costs, stock and order.
struct VendorView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    let spec: RelatedSpec
    @State private var picking = false

    private var rows: [RelatedRow] {
        (model.related[spec.id]?.rows ?? []).sorted { int($0, "slot") < int($1, "slot") }
    }
    private func col(_ c: String) -> String { model.related[spec.id]?.schema.resolve(c) ?? c }
    private func int(_ r: RelatedRow, _ c: String) -> Int64 { r.values[col(c)]?.int ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("\(rows.count) item\(rows.count == 1 ? "" : "s")").wowHeadline()
                if (model.value("npcflag").int ?? 0) & 0x80 == 0 {
                    Label("Not flagged as vendor", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                    Button("Set Vendor Flag") { model.binding("npcflag").wrappedValue = .integer((model.value("npcflag").int ?? 0) | 0x80) }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                }
                Spacer()
                Button { picking = true } label: { Label("Add Item…", systemImage: "plus.magnifyingglass") }
                    .buttonStyle(WowSecondaryButtonStyle())
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Text("Gold prices come from each item's Buy Price (edit it on the item). An extended cost adds honor, arena points or token items.")
                .font(.caption).foregroundStyle(Wow.muted).padding(.horizontal, 20).padding(.bottom, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in row(r, index: i) }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
        }
        .sheet(isPresented: $picking) {
            EntityPickerSheet(kind: .item) { id in
                guard id > 0 else { return }
                model.addRelatedRow(spec, prefill: [col("item"): .integer(id)])
            }
        }
        .task { await app.ensureSpellBook() }
    }

    private func row(_ r: RelatedRow, index i: Int) -> some View {
        let item = int(r, "item")
        let info = app.names.item(item)
        return HStack(spacing: 12) {
            Text("\(int(r, "slot"))").font(.caption.monospacedDigit()).foregroundStyle(Wow.muted).frame(width: 26, alignment: .trailing)
            ItemLink(id: item, iconSize: 26).frame(width: 260, alignment: .leading)
            Group {
                if let info, info.buyPrice > 0 {
                    HStack(spacing: 4) {
                        SellPrice(copper: info.buyPrice, label: "")
                        if info.buyCount > 1 { Text("for \(info.buyCount)").font(.caption).foregroundStyle(Wow.muted) }
                    }
                } else {
                    Text(info == nil ? "…" : "free").foregroundStyle(Wow.muted)
                }
            }
            .frame(width: 140, alignment: .leading)
            ExtendedCostField(value: model.relatedBinding(spec, row: r.id, column: col("ExtendedCost"))).frame(width: 340, alignment: .leading)
            labeled("Stock") { IntegerField(value: model.relatedBinding(spec, row: r.id, column: col("maxcount")), width: 56) }
                .help("0 = unlimited")
            labeled("Restock s") { IntegerField(value: model.relatedBinding(spec, row: r.id, column: col("incrtime")), width: 64) }
            Button { move(r, -1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless).disabled(i == 0)
            Button { move(r, 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless).disabled(i == rows.count - 1)
            Button(role: .destructive) { model.removeRelatedRows(spec, ids: [r.id]) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
        }
        .padding(.vertical, 4).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.22)))
    }

    private func labeled<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 4) { Text(t).font(.caption).foregroundStyle(Wow.muted); c() }
    }

    /// Swap slots with the neighbour.
    private func move(_ r: RelatedRow, _ d: Int) {
        let list = rows
        guard let i = list.firstIndex(where: { $0.id == r.id }), list.indices.contains(i + d) else { return }
        let other = list[i + d]
        var a = int(r, "slot"), b = int(other, "slot")
        if a == b { b = a + Int64(d); }
        swap(&a, &b)
        model.relatedBinding(spec, row: r.id, column: col("slot")).wrappedValue = .integer(a)
        model.relatedBinding(spec, row: other.id, column: col("slot")).wrappedValue = .integer(b)
    }
}
