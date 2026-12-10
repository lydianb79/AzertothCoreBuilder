import SwiftUI

/// Talent trees per class (and pet type), laid out like the in-game talent frame. Read from the client:
/// changing talents would need the same change in every player's client.
struct TalentsView: View {
    var body: some View {
        SpellBookGate { book in TalentTrees(book: book) }
    }
}

private struct TalentTrees: View {
    @Environment(AppModel.self) private var app
    let book: SpellBook
    @AppStorage("talents.class") private var choice = 1   // class mask bit, or 10_000 + pet mask

    static let classes: [(Int, String)] = [(1, "Warrior"), (2, "Paladin"), (4, "Hunter"), (8, "Rogue"), (16, "Priest"),
                                           (32, "Death Knight"), (64, "Shaman"), (128, "Mage"), (256, "Warlock"), (1024, "Druid")]
    static let pets: [(Int, String)] = [(1, "Ferocity"), (2, "Tenacity"), (4, "Cunning")]

    private var tabs: [SpellBook.TalentTab] {
        let t = choice >= 10_000
            ? book.talentTabs.filter { $0.petMask & (choice - 10_000) != 0 }
            : book.talentTabs.filter { $0.classMask & choice != 0 }
        return t.sorted { $0.order < $1.order }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text("Talents").font(Wow.font(22)).foregroundStyle(Wow.gold)
                Picker("", selection: $choice) {
                    Section("Classes") { ForEach(Self.classes, id: \.0) { Text($0.1).tag($0.0) } }
                    Section("Hunter Pets") { ForEach(Self.pets, id: \.0) { Text("Pet: \($0.1)").tag(10_000 + $0.0) } }
                }
                .labelsHidden().fixedSize()
                Spacer()
                Text("Hover a talent for its tooltip, click to open the spell. Talents come from the client files.")
                    .font(.caption).foregroundStyle(Wow.muted)
            }
            ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(tabs) { tab in TalentTree(book: book, tab: tab) }
                }
                .padding(.bottom, 8)
            }
        }
        .padding(18)
    }
}

private struct TalentTree: View {
    @Environment(AppModel.self) private var app
    let book: SpellBook
    let tab: SpellBook.TalentTab
    static let cell: CGFloat = 46, gap: CGFloat = 18

    private var talents: [SpellBook.Talent] { book.talents.filter { $0.tab == tab.id } }

    var body: some View {
        let list = talents
        let rows = (list.map(\.row).max() ?? 0) + 1
        let width = 4 * Self.cell + 3 * Self.gap, height = CGFloat(rows) * Self.cell + CGFloat(rows - 1) * Self.gap
        let points = list.reduce(0) { $0 + $1.ranks.count }
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                SpellBookIcon(path: book.iconPath(icon: tab.iconID), size: 30)
                Text(tab.name).font(Wow.font(16)).foregroundStyle(Wow.gold)
                Spacer()
                Text("\(list.count) talents · \(points) points").font(.caption).foregroundStyle(Wow.muted)
            }
            ZStack(alignment: .topLeading) {
                // Prerequisite arrows
                Canvas { ctx, _ in
                    for t in list where t.dependsOn > 0 {
                        guard let from = list.first(where: { $0.id == t.dependsOn }) else { continue }
                        let a = center(from), b = center(t)
                        var p = Path()
                        p.move(to: a)
                        if from.row != t.row && from.col != t.col { p.addLine(to: CGPoint(x: b.x, y: a.y)) }
                        p.addLine(to: b)
                        ctx.stroke(p, with: .color(Wow.goldSoft.opacity(0.8)), lineWidth: 3)
                    }
                }
                .frame(width: width, height: height)
                ForEach(list) { t in
                    talentButton(t)
                        .position(center(t))
                }
            }
            .frame(width: width, height: height)
            .padding(14)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Wow.goldDark, lineWidth: 1.5))
        }
        .frame(width: width + 28)
    }

    private func center(_ t: SpellBook.Talent) -> CGPoint {
        CGPoint(x: CGFloat(t.col) * (Self.cell + Self.gap) + Self.cell / 2, y: CGFloat(t.row) * (Self.cell + Self.gap) + Self.cell / 2)
    }

    @ViewBuilder
    private func talentButton(_ t: SpellBook.Talent) -> some View {
        let first = t.ranks.first ?? 0
        Button { app.openSpell(Int64(first)) } label: {
            SpellBookIcon(path: book.iconPath(spell: first), size: Self.cell)
                .overlay(alignment: .bottomTrailing) {
                    Text("\(t.ranks.count)").font(.system(size: 11, weight: .bold)).foregroundStyle(.green)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.85)))
                        .offset(x: 6, y: 6)
                }
        }
        .buttonStyle(.plain)
        .spellTooltip(book, first, extra: "Talent · \(t.ranks.count) rank\(t.ranks.count == 1 ? "" : "s") · row \(t.row + 1)"
                      + (t.dependsOn > 0 ? " · needs \(book.spell(talents.first { $0.id == t.dependsOn }?.ranks.first ?? 0)?.name ?? "another talent")" : ""))
    }

    /// The tree's painted background from the client (four pieces), darkened.
    private var background: some View {
        let base = "Interface\\TalentFrame\\\(tab.background)-"
        return ZStack {
            Color.black
            if !tab.background.isEmpty, let tl = app.icons.icon(base + "TopLeft") {
                GeometryReader { g in
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            Image(nsImage: tl).resizable()
                            if let tr = app.icons.icon(base + "TopRight") { Image(nsImage: tr).resizable().frame(width: g.size.width * 0.2) }
                        }
                        .frame(height: g.size.height * 0.67)
                        HStack(spacing: 0) {
                            if let bl = app.icons.icon(base + "BottomLeft") { Image(nsImage: bl).resizable() }
                            if let br = app.icons.icon(base + "BottomRight") { Image(nsImage: br).resizable().frame(width: g.size.width * 0.2) }
                        }
                    }
                }
                .opacity(0.55)
            }
        }
    }
}
