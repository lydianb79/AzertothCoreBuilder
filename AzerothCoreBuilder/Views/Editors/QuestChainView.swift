import SwiftUI

/// The chain a quest belongs to: which quests lead to it and which it unlocks, with who gives and takes them.
struct QuestChainView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel

    struct Node: Identifiable, Equatable {
        let id: Int64
        var title: String
        var level: Int64
        var starters: [String] = []
        var enders: [String] = []
        var exclusive: Int64 = 0
    }
    struct Edge: Hashable {
        enum Kind { case prerequisite, mustBeActive, unlocks, offered }
        let from: Int64, to: Int64
        let kind: Kind
    }

    @State private var nodes: [Int64: Node] = [:]
    @State private var edges: Set<Edge> = []
    @State private var loading = true

    private let cardW: CGFloat = 220, cardH: CGFloat = 92, gapX: CGFloat = 70, gapY: CGFloat = 18

    var body: some View {
        VStack(spacing: 0) {
            editBar
            Divider()
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if nodes.count <= 1 && liveEdges.isEmpty {
                EmptyStateView(symbol: "point.3.connected.trianglepath.dotted", title: "Not part of a chain",
                               message: "Set a previous quest or a follow-up above to link this quest into a chain.")
            } else {
                graph
            }
        }
        .task(id: "\(model.recordID)-\(model.saveCount)") { await load() }
    }

    // MARK: Editing the current quest's links

    private var editBar: some View {
        HStack(alignment: .top, spacing: 18) {
            link("Previous quest", "Must be done first (negative: must be active)") {
                FieldControl(spec: FieldSpec("PrevQuestID", "Previous", .reference(.quest)), column: nil,
                             value: model.extBinding("quest_template_addon", "PrevQuestID"))
            }
            link("Unlocks", "Becomes available after this one") {
                FieldControl(spec: FieldSpec("NextQuestID", "Next", .reference(.quest)), column: nil,
                             value: model.extBinding("quest_template_addon", "NextQuestID"))
            }
            link("Offered right after", "The quest giver offers it immediately") {
                FieldControl(spec: FieldSpec("RewardNextQuest", "Follow-up", .reference(.quest)), column: nil, value: model.binding("RewardNextQuest"))
            }
            Spacer()
            legend
        }
        .padding(14)
    }

    private func link<C: View>(_ title: String, _ help: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(Wow.font(10)).tracking(1.2).foregroundStyle(Wow.goldDim)
            c().frame(width: 230)
            Text(help).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            legendRow(Wow.goldSoft, false, "Required before")
            legendRow(.orange, true, "Must be active")
            legendRow(.green, false, "Offered right after")
        }
        .font(.caption)
    }

    private func legendRow(_ c: Color, _ dashed: Bool, _ t: String) -> some View {
        HStack(spacing: 6) {
            Path { p in p.move(to: CGPoint(x: 0, y: 5)); p.addLine(to: CGPoint(x: 26, y: 5)) }
                .stroke(c, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : []))
                .frame(width: 26, height: 10)
            Text(t).foregroundStyle(.secondary)
        }
    }

    // MARK: Graph

    /// Edges including unsaved edits of the current quest.
    private var liveEdges: Set<Edge> {
        let me = model.recordID
        var e = edges.filter { !($0.to == me && ($0.kind == .prerequisite || $0.kind == .mustBeActive)) && !($0.from == me && ($0.kind == .unlocks || $0.kind == .offered)) }
        let prev = model.extBinding("quest_template_addon", "PrevQuestID").wrappedValue.int ?? 0
        let next = model.extBinding("quest_template_addon", "NextQuestID").wrappedValue.int ?? 0
        let offered = model.value("RewardNextQuest").int ?? 0
        if prev != 0 { e.insert(Edge(from: abs(prev), to: me, kind: prev > 0 ? .prerequisite : .mustBeActive)) }
        if next > 0 { e.insert(Edge(from: me, to: next, kind: .unlocks)) }
        if offered > 0 { e.insert(Edge(from: me, to: offered, kind: .offered)) }
        // also keep the original edges from the database for the current quest's
        return e
    }

    private var layout: [Int64: CGPoint] {
        let e = liveEdges
        let ids = Set(nodes.keys).union(e.flatMap { [$0.from, $0.to] })
        // depth = longest path from a root (cycles are cut by the iteration limit)
        var depth: [Int64: Int] = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0) })
        for _ in 0..<ids.count {
            var changed = false
            for edge in e where (depth[edge.from] ?? 0) + 1 > (depth[edge.to] ?? 0) && (depth[edge.from] ?? 0) < 40 {
                depth[edge.to] = (depth[edge.from] ?? 0) + 1; changed = true
            }
            if !changed { break }
        }
        var columns: [Int: [Int64]] = [:]
        for (id, d) in depth { columns[d, default: []].append(id) }
        var pos: [Int64: CGPoint] = [:]
        for (d, list) in columns {
            for (i, id) in list.sorted().enumerated() {
                pos[id] = CGPoint(x: CGFloat(d) * (cardW + gapX) + 20, y: CGFloat(i) * (cardH + gapY) + 20)
            }
        }
        return pos
    }

    private var graph: some View {
        let pos = layout
        let e = liveEdges
        let width = (pos.values.map(\.x).max() ?? 0) + cardW + 40
        let height = (pos.values.map(\.y).max() ?? 0) + cardH + 40
        return ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    // "offered right after" drawn last so it stays visible when it overlaps a requirement
                    for edge in e.sorted(by: { ($0.kind == .offered ? 1 : 0) < ($1.kind == .offered ? 1 : 0) }) {
                        guard let a = pos[edge.from], let b = pos[edge.to] else { continue }
                        let start = CGPoint(x: a.x + cardW, y: a.y + cardH / 2), end = CGPoint(x: b.x, y: b.y + cardH / 2)
                        var p = Path()
                        p.move(to: start)
                        p.addCurve(to: end, control1: CGPoint(x: start.x + gapX * 0.6, y: start.y), control2: CGPoint(x: end.x - gapX * 0.6, y: end.y))
                        let color: Color = edge.kind == .offered ? .green : (edge.kind == .mustBeActive ? .orange : Wow.goldSoft)
                        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: edge.kind == .mustBeActive ? [5, 4] : []))
                        // arrow head
                        var head = Path()
                        head.move(to: end); head.addLine(to: CGPoint(x: end.x - 9, y: end.y - 5)); head.addLine(to: CGPoint(x: end.x - 9, y: end.y + 5)); head.closeSubpath()
                        ctx.fill(head, with: .color(color))
                    }
                }
                .frame(width: width, height: height)
                ForEach(Array(pos.keys), id: \.self) { id in
                    card(id).position(x: pos[id]!.x + cardW / 2, y: pos[id]!.y + cardH / 2)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
        }
    }

    private func card(_ id: Int64) -> some View {
        let n = nodes[id] ?? Node(id: id, title: app.names.name(.quest, id) ?? "Quest \(id)", level: 0)
        let isMe = id == model.recordID
        return Button { if !isMe { app.open(.quest, id: id) } } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(isMe ? model.displayName : n.title).font(Wow.font(13)).foregroundStyle(Wow.gold).lineLimit(1)
                    Spacer(minLength: 0)
                    if n.level > 0 { Text("\(n.level)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                }
                Text(verbatim: "#\(id)\(n.exclusive != 0 ? " · group \(n.exclusive)" : "")").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                if !n.starters.isEmpty { Label(n.starters.joined(separator: ", "), systemImage: "exclamationmark").font(.caption2).lineLimit(1).foregroundStyle(Wow.cream) }
                if !n.enders.isEmpty { Label(n.enders.joined(separator: ", "), systemImage: "questionmark").font(.caption2).lineLimit(1).foregroundStyle(Wow.cream.opacity(0.8)) }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: cardW, height: cardH, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 6).fill(isMe ? Wow.red.opacity(0.55) : Color.black.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isMe ? Wow.gold : Wow.goldDark, lineWidth: isMe ? 2 : 1))
        }
        .buttonStyle(.plain)
        .help(isMe ? "This quest" : "Open quest \(id)")
    }

    // MARK: Loading

    private func load() async {
        guard let db = app.db else { return }
        loading = true
        defer { loading = false }
        var found: Set<Int64> = [model.recordID]
        var frontier: Set<Int64> = [model.recordID]
        var newEdges: Set<Edge> = []
        let hasAddon = (try? await db.schema("quest_template_addon")) != nil
        for _ in 0..<25 where !frontier.isEmpty && found.count < 150 {
            let list = frontier.map(String.init).joined(separator: ",")
            var next: Set<Int64> = []
            if hasAddon, let r = try? await db.query("""
                SELECT `ID`, `PrevQuestID`, `NextQuestID` FROM `quest_template_addon`
                WHERE `ID` IN (\(list)) OR ABS(`PrevQuestID`) IN (\(list)) OR `NextQuestID` IN (\(list))
                """) {
                for row in r.rows {
                    let id = row[0].int ?? 0, prev = row[1].int ?? 0, nxt = row[2].int ?? 0
                    if prev != 0 { newEdges.insert(Edge(from: abs(prev), to: id, kind: prev > 0 ? .prerequisite : .mustBeActive)); next.insert(abs(prev)) }
                    if nxt > 0 { newEdges.insert(Edge(from: id, to: nxt, kind: .unlocks)); next.insert(nxt) }
                    next.insert(id)
                }
            }
            if let r = try? await db.query("SELECT `ID`, `RewardNextQuest` FROM `quest_template` WHERE (`ID` IN (\(list)) OR `RewardNextQuest` IN (\(list))) AND `RewardNextQuest` > 0") {
                for row in r.rows {
                    let id = row[0].int ?? 0, o = row[1].int ?? 0
                    newEdges.insert(Edge(from: id, to: o, kind: .offered)); next.insert(id); next.insert(o)
                }
            }
            frontier = next.subtracting(found)
            found.formUnion(next)
        }
        // Quest details, givers and takers
        let ids = found.map(String.init).joined(separator: ",")
        var out: [Int64: Node] = [:]
        if let r = try? await db.query("SELECT q.`ID`, q.`LogTitle`, q.`QuestLevel`\(hasAddon ? ", a.`ExclusiveGroup`" : "") FROM `quest_template` q\(hasAddon ? " LEFT JOIN `quest_template_addon` a ON a.`ID` = q.`ID`" : "") WHERE q.`ID` IN (\(ids))") {
            for row in r.rows {
                let id = row[0].int ?? 0
                out[id] = Node(id: id, title: row[1].string, level: row[2].int ?? 0, exclusive: hasAddon ? (row[3].int ?? 0) : 0)
            }
        }
        for (table, other, isStart) in [("creature_queststarter", "creature_template", true), ("creature_questender", "creature_template", false),
                                         ("gameobject_queststarter", "gameobject_template", true), ("gameobject_questender", "gameobject_template", false)] {
            guard let r = try? await db.query("SELECT s.`quest`, t.`name` FROM `\(table)` s JOIN `\(other)` t ON t.`entry` = s.`id` WHERE s.`quest` IN (\(ids)) LIMIT 600") else { continue }
            for row in r.rows {
                let q = row[0].int ?? 0
                if isStart { out[q]?.starters.append(row[1].string) } else { out[q]?.enders.append(row[1].string) }
            }
        }
        for k in Array(out.keys) {
            guard var n = out[k] else { continue }
            n.starters = Array(Set(n.starters).sorted().prefix(3))
            n.enders = Array(Set(n.enders).sorted().prefix(3))
            out[k] = n
        }
        nodes = out
        edges = newEdges
    }
}
