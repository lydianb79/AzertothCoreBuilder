import SwiftUI

/// Sketch a questline on the map — who gives what, where it happens, what comes next — then create it all at once.
struct QuestPlannerView: View {
    @Environment(AppModel.self) private var app
    @State private var plans: [QuestPlan] = []
    @State private var current: UUID?
    @State private var selStep: UUID?
    @State private var selNPC: UUID?
    /// What the next map click places: an NPC or a step's objective
    @State private var placing: UUID?
    @State private var viewport: MapViewport?
    @State private var panStart: MapViewport?
    @State private var busy = false
    @State private var report: String?
    var initialPlans: [QuestPlan]? = nil

    private var index: Int? { plans.firstIndex { $0.id == current } }
    private var plan: QuestPlan? { index.map { plans[$0] } }
    private func update(_ f: (inout QuestPlan) -> Void) { guard let i = index else { return }; f(&plans[i]); QuestPlanStore.save(plans) }

    var body: some View {
        SplitPane(.trailing, key: "planner.side", defaultWidth: 400, minWidth: 340, maxWidth: 560) {
            VStack(spacing: 8) {
                toolbar
                if let plan {
                    ZStack(alignment: .topTrailing) {
                        GeometryReader { g in canvas(plan, g.size) }
                        MapControls(map: Int64(plan.map), onZoom: { f in viewport = (viewport ?? fit(plan)).zoomed(f) }, onFit: { viewport = nil })
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    Text(placing != nil ? "Click the map to place it." : "Yellow: quest givers · red: where to kill or collect · blue: places to go. Arrows show the order.")
                        .font(.caption).foregroundStyle(placing != nil ? .orange : Wow.muted)
                } else {
                    ContentUnavailableView {
                        Label("Plan a questline", systemImage: "map")
                    } description: {
                        Text("Put the quest givers on the map, add the quests in order (kill, collect, talk to someone, go somewhere), and the app creates the NPCs, spawns, quests, quest items and the chain between them in one step.")
                    } actions: { Button("New Questline") { newPlan() }.buttonStyle(WowButtonStyle()) }
                }
            }
            .padding(12)
        } side: {
            if let plan { side(plan) } else { Color.clear }
        }
        .task {
            plans = initialPlans ?? QuestPlanStore.load()
            if current == nil { current = plans.first?.id; selStep = plans.first?.steps.first?.id }
        }
    }

    private var toolbar: some View {
        HStack {
            Text("Questline Planner").font(Wow.font(20)).foregroundStyle(Wow.gold)
            if !plans.isEmpty {
                Picker("", selection: $current) { ForEach(plans) { Text($0.name).tag(UUID?.some($0.id)) } }.labelsHidden().fixedSize()
                    .onChange(of: current) { viewport = nil; selStep = nil; selNPC = nil }
            }
            if let plan {
                Picker("", selection: Binding(get: { plan.map }, set: { v in update { $0.map = v }; viewport = nil })) {
                    ForEach([0, 1, 530, 571], id: \.self) { Text(app.dbcName(.map, Int64($0)) ?? "Map \($0)").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            Spacer()
            Button { newPlan() } label: { Label("New", systemImage: "plus") }.buttonStyle(WowSecondaryButtonStyle())
            if let plan {
                Menu {
                    Button("Rename…") { rename() }
                    Button("Delete Plan", role: .destructive) { plans.removeAll { $0.id == plan.id }; QuestPlanStore.save(plans); current = plans.first?.id }
                } label: { Image(systemName: "ellipsis.circle") }.fixedSize()
                let pending = plan.steps.filter { $0.questID == 0 }.count
                Button { Task { await createAll() } } label: { Label(pending == 0 ? "All Created" : "Create \(pending) Quest\(pending == 1 ? "" : "s")…", systemImage: "sparkles") }
                    .buttonStyle(WowButtonStyle()).disabled(busy || pending == 0 || app.db == nil)
            }
        }
        .controlSize(.small)
    }

    // MARK: Map

    private func fit(_ p: QuestPlan) -> MapViewport {
        let pts = p.npcs.filter(\.placed).map { ($0.x, $0.y) } + p.steps.filter(\.placed).map { ($0.x, $0.y) }
        if pts.isEmpty {
            let c: [Int: (Double, Double)] = [0: (-9460, 60), 1: (-620, -4250), 530: (-1850, 5400), 571: (5800, 600)]
            let x = c[p.map] ?? (0, 0)
            return MapViewport(centerX: x.0, centerY: x.1, span: 1200)
        }
        return MapViewport.fit(pts, minSpan: 400)
    }

    private func canvas(_ p: QuestPlan, _ size: CGSize) -> some View {
        let vp = viewport ?? fit(p)
        let _ = app.tiles.revision
        return Canvas { ctx, size in
            let has = MapLayer.drawTiles(ctx, size, vp, map: Int64(p.map), cache: app.tiles)
            MapLayer.drawGrid(ctx, size, vp, faint: has)
            func pt(_ x: Double, _ y: Double) -> CGPoint { vp.toScreen(x, y, in: size) }
            func arrow(_ a: CGPoint, _ b: CGPoint, _ c: Color) {
                var path = Path(); path.move(to: a); path.addLine(to: b)
                ctx.stroke(path, with: .color(c), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 4]))
                let ang = atan2(b.y - a.y, b.x - a.x), l: CGFloat = 10
                var h = Path(); h.move(to: b)
                h.addLine(to: CGPoint(x: b.x - l * cos(ang - 0.4), y: b.y - l * sin(ang - 0.4)))
                h.addLine(to: CGPoint(x: b.x - l * cos(ang + 0.4), y: b.y - l * sin(ang + 0.4))); h.closeSubpath()
                ctx.fill(h, with: .color(c))
            }
            func npcPoint(_ id: UUID?) -> CGPoint? { p.npcs.first { $0.id == id && $0.placed }.map { pt($0.x, $0.y) } }
            // Order: giver → objective → turn-in
            for (n, s) in p.steps.enumerated() {
                let c: Color = s.id == selStep ? .white : Wow.goldSoft.opacity(0.8)
                let g = npcPoint(s.giver), e = npcPoint(s.ender ?? s.giver)
                let o = s.placed ? pt(s.x, s.y) : nil
                if let g, let o { arrow(g, o, c) }
                if let o, let e { arrow(o, e, c) } else if o == nil, let g, let e, g != e { arrow(g, e, c) }
                if let o {
                    let col: Color = s.objective == .explore ? .cyan : .red
                    let r: CGFloat = s.objective == .explore ? max(8, s.radius * vp.scale(size)) : 11
                    ctx.fill(Path(ellipseIn: CGRect(x: o.x - r, y: o.y - r, width: r * 2, height: r * 2)), with: .color(col.opacity(0.3)))
                    ctx.stroke(Path(ellipseIn: CGRect(x: o.x - r, y: o.y - r, width: r * 2, height: r * 2)), with: .color(col), lineWidth: s.id == selStep ? 2.5 : 1.5)
                    ctx.draw(Text("\(n + 1)").font(.caption.bold()).foregroundStyle(.white), at: o)
                }
            }
            for npc in p.npcs where npc.placed {
                let s = pt(npc.x, npc.y), sel = npc.id == selNPC
                let r: CGFloat = sel ? 11 : 9
                ctx.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)), with: .color(.yellow))
                ctx.stroke(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)), with: .color(.black), lineWidth: 1.5)
                ctx.draw(Text("!").font(.system(size: 13, weight: .heavy)).foregroundStyle(.black), at: s)
                ctx.draw(Text(npc.name).font(.caption.bold()).foregroundStyle(.white), at: CGPoint(x: s.x, y: s.y - 19))
            }
        }
        .background(Color(red: 0.1, green: 0.13, blue: 0.11))
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if panStart == nil { panStart = vp }
                if let st = panStart, hypot(v.translation.width, v.translation.height) > 3 {
                    let sc = st.scale(size)
                    viewport = MapViewport(centerX: st.centerX + v.translation.height / sc, centerY: st.centerY + v.translation.width / sc, span: st.span)
                }
            }
            .onEnded { v in
                if hypot(v.translation.width, v.translation.height) < 3 { click(p, vp.toWorld(v.location, in: size), v.location, vp, size) }
                panStart = nil
            })
        .gesture(MagnifyGesture().onChanged { v in viewport = (panStart ?? vp).zoomed(1 / v.magnification) }.onEnded { _ in panStart = nil })
    }

    private func click(_ p: QuestPlan, _ w: (x: Double, y: Double), _ screen: CGPoint, _ vp: MapViewport, _ size: CGSize) {
        let z = app.groundZ(map: Int64(p.map), x: w.x, y: w.y) ?? 0
        let x = (w.x * 10).rounded() / 10, y = (w.y * 10).rounded() / 10
        if let target = placing {
            update { pl in
                if let i = pl.npcs.firstIndex(where: { $0.id == target }) { pl.npcs[i].x = x; pl.npcs[i].y = y; pl.npcs[i].z = z; pl.npcs[i].placed = true }
                if let i = pl.steps.firstIndex(where: { $0.id == target }) { pl.steps[i].x = x; pl.steps[i].y = y; pl.steps[i].z = z; pl.steps[i].placed = true }
            }
            placing = nil
            return
        }
        // select what was clicked
        if let n = p.npcs.filter(\.placed).min(by: { hypot(vp.toScreen($0.x, $0.y, in: size).x - screen.x, vp.toScreen($0.x, $0.y, in: size).y - screen.y) < hypot(vp.toScreen($1.x, $1.y, in: size).x - screen.x, vp.toScreen($1.x, $1.y, in: size).y - screen.y) }),
           hypot(vp.toScreen(n.x, n.y, in: size).x - screen.x, vp.toScreen(n.x, n.y, in: size).y - screen.y) < 14 { selNPC = n.id; selStep = nil; return }
        if let s = p.steps.filter(\.placed).first(where: { hypot(vp.toScreen($0.x, $0.y, in: size).x - screen.x, vp.toScreen($0.x, $0.y, in: size).y - screen.y) < 14 }) { selStep = s.id; selNPC = nil }
    }

    // MARK: Side

    private func side(_ p: QuestPlan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("NPCS").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    Spacer()
                    Button { addNPC() } label: { Label("Add", systemImage: "plus") }.buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                }
                ForEach(p.npcs) { n in
                    rowButton(selected: selNPC == n.id, action: { selNPC = n.id; selStep = nil }) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.yellow)
                        Text(n.name).foregroundStyle(Wow.cream)
                        Spacer()
                        if !n.placed { Text("not placed").font(.caption).foregroundStyle(.orange) }
                        if n.entry > 0 { Text("#\(n.entry)").font(.caption).foregroundStyle(Wow.muted) }
                    }
                }
                if let id = selNPC, let i = p.npcs.firstIndex(where: { $0.id == id }) { npcEditor(p, i) }
                Divider()
                HStack {
                    Text("QUESTS IN ORDER").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    Spacer()
                    Button { addStep() } label: { Label("Add", systemImage: "plus") }.buttonStyle(WowSecondaryButtonStyle()).controlSize(.small).disabled(p.npcs.isEmpty)
                }
                if p.npcs.isEmpty { Text("Add a quest giver first.").font(.callout).foregroundStyle(Wow.muted) }
                ForEach(Array(p.steps.enumerated()), id: \.element.id) { n, s in
                    rowButton(selected: selStep == s.id, action: { selStep = s.id; selNPC = nil }) {
                        Text("\(n + 1).").foregroundStyle(Wow.muted)
                        Text(s.title).foregroundStyle(Wow.cream).lineLimit(1)
                        Spacer()
                        Text(s.objective.title).font(.caption).foregroundStyle(Wow.muted)
                        if s.questID > 0 { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).help("Created: quest \(s.questID)") }
                    }
                }
                if let id = selStep, let i = p.steps.firstIndex(where: { $0.id == id }) { stepEditor(p, i) }
                if let report { Text(report).font(.callout).foregroundStyle(Wow.cream).textSelection(.enabled) }
            }
            .padding(14)
        }
    }

    private func rowButton<C: View>(selected: Bool, action: @escaping () -> Void, @ViewBuilder _ c: () -> C) -> some View {
        Button(action: action) {
            HStack(spacing: 6) { c() }
                .padding(.vertical, 4).padding(.horizontal, 6)
                .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Wow.red.opacity(0.35) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func npcEditor(_ p: QuestPlan, _ i: Int) -> some View {
        let n = p.npcs[i]
        func bind<T>(_ kp: WritableKeyPath<PlanNPC, T>) -> Binding<T> { Binding(get: { n[keyPath: kp] }, set: { v in update { $0.npcs[i][keyPath: kp] = v } }) }
        let created = n.spawned
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, verticalSpacing: 6) {
                GridRow { Text("Name").foregroundStyle(Wow.muted); TextField("", text: bind(\.name)).textFieldStyle(.roundedBorder).disabled(created) }
                GridRow { Text("Title").foregroundStyle(Wow.muted); TextField("e.g. Town Guard", text: bind(\.subname)).textFieldStyle(.roundedBorder).disabled(created) }
                GridRow {
                    Text("Who").foregroundStyle(Wow.muted)
                    Picker("", selection: Binding(get: { n.entry == 0 ? 0 : 1 }, set: { v in update { $0.npcs[i].entry = v == 0 ? 0 : max(1, $0.npcs[i].looksLike) } })) {
                        Text("A new NPC").tag(0); Text("An existing creature").tag(1)
                    }.labelsHidden().fixedSize().disabled(created)
                }
                if n.entry == 0 {
                    GridRow { Text("Looks like").foregroundStyle(Wow.muted); ReferenceField(kind: .creature, value: Binding(get: { .integer(n.looksLike) }, set: { v in update { $0.npcs[i].looksLike = v.int ?? 197 } })) }
                } else {
                    GridRow { Text("Creature").foregroundStyle(Wow.muted); ReferenceField(kind: .creature, value: Binding(get: { .integer(n.entry) }, set: { v in update { $0.npcs[i].entry = v.int ?? 0 } })).disabled(created) }
                }
            }
            HStack {
                Button(n.placed ? "Move on Map" : "Place on Map") { placing = n.id }.buttonStyle(WowSecondaryButtonStyle())
                if !created { Button("Remove", role: .destructive) { update { pl in pl.npcs.remove(at: i); for k in pl.steps.indices { if pl.steps[k].giver == n.id { pl.steps[k].giver = nil }; if pl.steps[k].ender == n.id { pl.steps[k].ender = nil } } }; selNPC = nil }.buttonStyle(WowSecondaryButtonStyle()) }
            }
            .controlSize(.small)
            if created { Text("Created and spawned (creature \(n.entry)).").font(.caption).foregroundStyle(.green) }
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.25)))
    }

    private func stepEditor(_ p: QuestPlan, _ i: Int) -> some View {
        let s = p.steps[i]
        func bind<T>(_ kp: WritableKeyPath<PlanStep, T>) -> Binding<T> { Binding(get: { s[keyPath: kp] }, set: { v in update { $0.steps[i][keyPath: kp] = v } }) }
        let done = s.questID > 0
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, verticalSpacing: 6) {
                GridRow { Text("Title").foregroundStyle(Wow.muted); TextField("", text: bind(\.title)).textFieldStyle(.roundedBorder) }
                GridRow {
                    Text("Given by").foregroundStyle(Wow.muted)
                    Picker("", selection: bind(\.giver)) { Text("—").tag(UUID?.none); ForEach(p.npcs) { Text($0.name).tag(UUID?.some($0.id)) } }.labelsHidden()
                }
                GridRow {
                    Text("Return to").foregroundStyle(Wow.muted)
                    Picker("", selection: bind(\.ender)) { Text("The same NPC").tag(UUID?.none); ForEach(p.npcs) { Text($0.name).tag(UUID?.some($0.id)) } }.labelsHidden()
                }
                GridRow {
                    Text("Objective").foregroundStyle(Wow.muted)
                    Picker("", selection: bind(\.objective)) { ForEach(PlanStep.Objective.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden()
                }
                switch s.objective {
                case .kill:
                    GridRow { Text("Creature").foregroundStyle(Wow.muted); HStack { ReferenceField(kind: .creature, value: idBinding(i, \.target)); Stepper("× \(s.count)", value: bind(\.count), in: 1...50).fixedSize() } }
                case .collect:
                    GridRow { Text("Dropped by").foregroundStyle(Wow.muted); ReferenceField(kind: .creature, value: idBinding(i, \.target)) }
                    GridRow { Text("Item").foregroundStyle(Wow.muted); HStack { TextField("New quest item, e.g. Wolf Pelt", text: bind(\.newItemName)).textFieldStyle(.roundedBorder); Text("or").foregroundStyle(Wow.muted); ReferenceField(kind: .item, value: idBinding(i, \.item), compact: true) } }
                    GridRow { Text("Amount").foregroundStyle(Wow.muted); HStack { Stepper("× \(s.count)", value: bind(\.count), in: 1...50).fixedSize(); Text("drop chance").foregroundStyle(Wow.muted); TextField("", value: bind(\.dropChance), format: .number).textFieldStyle(.roundedBorder).frame(width: 50); Text("%") } }
                case .talk:
                    GridRow { Text("").foregroundStyle(Wow.muted); Text("Set Return to: the player only has to bring the message there.").font(.caption).foregroundStyle(Wow.muted) }
                case .explore:
                    GridRow { Text("Radius").foregroundStyle(Wow.muted); HStack { Slider(value: bind(\.radius), in: 5...60, step: 1).frame(width: 140); Text("\(Int(s.radius)) yd") } }
                }
                GridRow { Text("Level").foregroundStyle(Wow.muted); Stepper("\(s.level)", value: bind(\.level), in: 1...80).fixedSize() }
                GridRow { Text("Story").foregroundStyle(Wow.muted); TextField("What the giver says", text: bind(\.story), axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder) }
                GridRow { Text("Objective text").foregroundStyle(Wow.muted); TextField("e.g. Kill 8 Young Wolves", text: bind(\.objectiveText)).textFieldStyle(.roundedBorder) }
                GridRow { Text("On return").foregroundStyle(Wow.muted); TextField("What they say when it's done", text: bind(\.completionText)).textFieldStyle(.roundedBorder) }
                GridRow { Text("Money").foregroundStyle(Wow.muted); MoneyField(value: Binding(get: { .integer(Int64(s.money)) }, set: { v in update { $0.steps[i].money = Int(v.int ?? 0) } })) }
            }
            .disabled(done)
            HStack {
                if s.objective != .talk { Button(s.placed ? "Move Objective on Map" : "Mark Where on Map") { placing = s.id }.buttonStyle(WowSecondaryButtonStyle()) }
                Button { update { $0.steps.swapAt(i, max(0, i - 1)) } } label: { Image(systemName: "arrow.up") }.disabled(i == 0 || done)
                Button { update { $0.steps.swapAt(i, min(p.steps.count - 1, i + 1)) } } label: { Image(systemName: "arrow.down") }.disabled(i == p.steps.count - 1 || done)
                if !done { Button("Remove", role: .destructive) { update { $0.steps.remove(at: i) }; selStep = nil }.buttonStyle(WowSecondaryButtonStyle()) }
                if done { EntityLink(kind: .quest, id: s.questID) }
            }
            .controlSize(.small)
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.25)))
    }

    private func idBinding(_ i: Int, _ kp: WritableKeyPath<PlanStep, Int64>) -> Binding<SQLValue> {
        Binding(get: { .integer(plan?.steps[safe: i]?[keyPath: kp] ?? 0) }, set: { v in update { $0.steps[i][keyPath: kp] = v.int ?? 0 } })
    }

    // MARK: Actions

    private func newPlan() {
        let p = QuestPlan(name: "Questline \(plans.count + 1)")
        plans.append(p); QuestPlanStore.save(plans)
        current = p.id; selStep = nil; selNPC = nil
    }

    private func rename() {
        guard let plan else { return }
        let a = NSAlert(); a.messageText = "Rename questline"
        let f = NSTextField(string: plan.name); f.frame = NSRect(x: 0, y: 0, width: 260, height: 24); a.accessoryView = f
        a.addButton(withTitle: "Rename"); a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { update { $0.name = f.stringValue } }
    }

    private func addNPC() {
        let n = PlanNPC(name: "New NPC \((plan?.npcs.count ?? 0) + 1)")
        update { $0.npcs.append(n) }
        selNPC = n.id; selStep = nil; placing = n.id
    }

    private func addStep() {
        guard let p = plan else { return }
        let last = p.steps.last
        var s = PlanStep(title: "Quest \(p.steps.count + 1)")
        s.giver = last.map { $0.ender ?? $0.giver } ?? p.npcs.first?.id
        s.level = last?.level ?? 10
        update { $0.steps.append(s) }
        selStep = s.id; selNPC = nil
    }

    private func createAll() async {
        guard let p = plan, let db = app.db else { return }
        let unplaced = p.npcs.filter { !$0.placed && $0.entry == 0 }
        if !unplaced.isEmpty { app.show(.error, "Place these NPCs on the map first: \(unplaced.map(\.name).joined(separator: ", "))"); return }
        busy = true; defer { busy = false }
        do {
            let r = try await QuestPlanBuilder.build(p, app: app)
            let alert = NSAlert()
            alert.messageText = "Create questline \(p.name)?"
            alert.informativeText = "\(r.sql.count) statements: new NPCs and spawns, \(r.plan.steps.filter { $0.questID > 0 }.count - p.steps.filter { $0.questID > 0 }.count) quests" + (r.triggers.isEmpty ? "" : ", \(r.triggers.count) area triggers (rebuild the client patch)") + "." + (r.notes.isEmpty ? "" : "\n\n" + r.notes.joined(separator: "\n"))
            alert.addButton(withTitle: "Create"); alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            try await db.transaction(r.sql)
            app.journal.add(ChangeEntry(title: "Questline \(p.name)", sql: r.sql.joined(separator: "\n"), database: db.worldName))
            if !r.triggers.isEmpty {
                app.clientPatch.project.areaTriggers = (app.clientPatch.project.areaTriggers ?? []) + r.triggers
                app.clientPatch.save()
            }
            update { $0 = r.plan }
            report = "Created. Restart the server to see it" + (r.triggers.isEmpty ? "." : ", and rebuild the client patch (explore spots).") + (r.notes.isEmpty ? "" : "\n" + r.notes.joined(separator: "\n"))
            app.show(.success, "Questline \(p.name) created")
        } catch { app.show(.error, error.localizedDescription) }
    }
}
