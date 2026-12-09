import SwiftUI

struct GossipView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    @Bindable var gossip: GossipModel

    /// Navigation path through submenus (root first).
    @State private var path: [Int64] = []
    @State private var selectedOption: UUID?
    @State private var busy = false

    private var root: Int64 { model.value("gossip_menu_id").int ?? 0 }
    private var current: Int64 { path.last ?? root }
    private var npcFlag: Int64 { model.value("npcflag").int ?? 0 }

    var body: some View {
        Group {
            if root == 0 || gossip.menus[root] == nil {
                emptyState
            } else {
                SplitPane(.leading, key: "gossip.preview", defaultWidth: 360, minWidth: 300, maxWidth: 520, mainMinWidth: 380) {
                    editor
                        .frame(maxHeight: .infinity, alignment: .top)
                } side: {
                    GossipPreview(gossip: gossip, npcName: model.displayName, menu: current, path: $path, root: root, selected: $selectedOption)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: root) { path = [] }
    }

    // MARK: Empty

    private var emptyState: some View {
        VStack(spacing: 14) {
            EmptyStateView(symbol: "bubble.left.and.bubble.right", title: "No dialog yet",
                           message: "Give this NPC a greeting and clickable options — open a vendor or trainer, branch into sub-dialogs, or trigger SmartAI with \"Gossip Option Selected\".")
            if root > 0 {
                Text("gossip_menu_id is \(String(root)), but that menu has no rows.").font(.callout).foregroundStyle(.secondary)
            }
            Button {
                Task { await createRoot() }
            } label: { Label("Create Dialog", systemImage: "plus.bubble") }
            .buttonStyle(WowButtonStyle()).controlSize(.large).disabled(busy)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func createRoot() async {
        guard let db = app.db else { return }
        busy = true; defer { busy = false }
        do {
            let m = try await gossip.newMenu(db)
            model.binding("gossip_menu_id").wrappedValue = .integer(m)
            model.binding("npcflag").wrappedValue = .integer(npcFlag | 0x1)
            path = []
        } catch { app.show(.error, error.localizedDescription) }
    }

    // MARK: Editor

    private var editor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                let issues = gossip.issues(npcFlag: npcFlag, hasTrainer: (model.trainer?.trainerID ?? 0) > 0, root: root)
                if !issues.isEmpty { issueList(issues) }
                menuHeader
                textsCard
                optionsCard
            }
            .padding(16)
        }
    }

    private func issueList(_ issues: [SmartIssue]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(issues) { i in
                HStack(spacing: 8) {
                    Image(systemName: i.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(i.severity == .error ? .red : .orange)
                    Text(i.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if i.message.contains("Gossip NPC flag") {
                        Button("Add Flag") { model.binding("npcflag").wrappedValue = .integer(npcFlag | 0x1) }.controlSize(.small)
                    } else if i.message.contains("matching NPC flag") {
                        Button("Add Flags") { model.binding("npcflag").wrappedValue = .integer(npcFlag | requiredFlags) }.controlSize(.small)
                    } else if i.message.contains("no option of type Trainer") {
                        Button("Add Option") { selectedOption = gossip.addOption(to: root, text: "I would like to train.", icon: 3, type: 5) }.controlSize(.small)
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.08)))
    }

    private var requiredFlags: Int64 {
        gossip.options.values.flatMap { $0 }.reduce(Int64(0x1)) { $0 | (GossipEnums.requiredNpcFlag[gossip.int($1, "OptionType")] ?? 0) }
    }

    private var menuHeader: some View {
        HStack(spacing: 10) {
            IconTile(symbol: "bubble.left.and.bubble.right.fill", color: .indigo, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(current == root ? "Main Dialog" : "Sub-dialog").wowHeadline()
                Text(verbatim: "Menu \(current)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            let shared = (gossip.usage[current] ?? 0) - (current == root ? 1 : 0)
            if shared > 0 {
                Badge(text: "Shared with \(shared) other NPC\(shared == 1 ? "" : "s")", color: .orange)
                    .help("Edits change the dialog of every creature using this menu")
                Button("Make Private Copy") { Task { await privateCopy() } }.controlSize(.small).disabled(busy)
            }
            Spacer()
        }
    }

    private func privateCopy() async {
        guard let db = app.db else { return }
        busy = true; defer { busy = false }
        do {
            let newRoot = try await gossip.makePrivateCopy(root: root, db: db)
            model.binding("gossip_menu_id").wrappedValue = .integer(newRoot)
            path = []
            app.show(.info, "Dialog copied to menu \(newRoot) — save to apply")
        } catch { app.show(.error, error.localizedDescription) }
    }

    // MARK: Texts

    private var textsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Greeting", systemImage: "text.quote").wowHeadline()
            ForEach(gossip.menus[current] ?? [], id: \.self) { tid in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(verbatim: "npc_text \(tid)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        if gossip.texts[tid]?.original == nil { Badge(text: "new", color: .green) }
                        Spacer()
                    }
                    if gossip.texts[tid] != nil {
                        let own = gossip.textBinding(tid, "text0_0")
                        if own.wrappedValue.string.isEmpty, let b = gossip.texts[tid]?.broadcast[0], !b.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(b).font(.callout).foregroundStyle(.secondary).italic()
                                HStack {
                                    Text("From broadcast_text \(String(gossip.texts[tid]?.values["BroadcastTextID0"]?.int ?? 0)) (shared, read-only).")
                                        .font(.caption).foregroundStyle(.tertiary)
                                    Button("Override") { own.wrappedValue = .text(b) }.controlSize(.small)
                                }
                            }
                        } else {
                            MultilineField(text: Binding(get: { own.wrappedValue.string }, set: { own.wrappedValue = .text($0) }))
                            DisclosureGroup("Female variant") {
                                let f = gossip.textBinding(tid, "text0_1")
                                MultilineField(text: Binding(get: { f.wrappedValue.string }, set: { f.wrappedValue = .text($0) }))
                            }
                            .font(.callout)
                        }
                    } else {
                        Text("npc_text \(String(tid)) does not exist.").foregroundStyle(.red).font(.callout)
                    }
                }
            }
            Text("npc_text has no live reload — restart the worldserver to see text changes.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .card(padding: 12)
    }

    // MARK: Options

    private var optionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Options", systemImage: "list.bullet.rectangle").wowHeadline()
                Spacer()
                Menu {
                    Button("Talk (opens a sub-dialog)") { selectedOption = gossip.addOption(to: current, text: "Tell me more.", icon: 0, type: 1) }
                    Button("Open Vendor") { selectedOption = gossip.addOption(to: current, text: "Let me browse your goods.", icon: 1, type: 3) }
                    Button("Open Trainer") { selectedOption = gossip.addOption(to: current, text: "I would like to train.", icon: 3, type: 5) }
                    Button("Flight Paths") { selectedOption = gossip.addOption(to: current, text: "Show me where I can fly.", icon: 2, type: 4) }
                    Button("Make This Inn Your Home") { selectedOption = gossip.addOption(to: current, text: "Make this inn your home.", icon: 5, type: 8) }
                    Button("Bank") { selectedOption = gossip.addOption(to: current, text: "I would like to check my deposit box.", icon: 6, type: 9) }
                    Divider()
                    Button("Run SmartAI Script") { selectedOption = gossip.addOption(to: current, text: "Do it.", icon: 0, type: 1) }
                } label: { Label("Add Option", systemImage: "plus") }
                .fixedSize()
            }
            let opts = gossip.options[current] ?? []
            if opts.isEmpty {
                Text("No options — the NPC only shows its greeting.").foregroundStyle(.secondary).font(.callout)
            }
            ForEach(opts) { o in
                GossipOptionCard(model: model, gossip: gossip, menu: current, option: o,
                                 isSelected: selectedOption == o.id,
                                 onSelect: { selectedOption = o.id },
                                 onOpenSubmenu: { m in path.append(m); selectedOption = nil })
            }
        }
        .card(padding: 12)
    }
}

// MARK: - Option card

struct GossipOptionCard: View {
    @Environment(AppModel.self) private var app
    let model: RecordEditorModel
    let gossip: GossipModel
    let menu: Int64
    let option: RelatedRow
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpenSubmenu: (Int64) -> Void

    private func b(_ c: String) -> Binding<SQLValue> { gossip.optionBinding(menu, option.id, c) }
    private var optionID: Int64 { gossip.int(option, "OptionID") }

    /// SmartAI rules that react to this option (event 62).
    private var smartRules: [RelatedRow] {
        guard let s = model.smart else { return [] }
        return s.rows(for: s.mainKey).filter { s.int($0, "event_type") == 62 && s.int($0, "event_param1") == menu && s.int($0, "event_param2") == optionID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(GossipEnums.icon.options, id: \.0) { id, name in
                        Button { b("OptionIcon").wrappedValue = .integer(id) } label: { Label(name, systemImage: GossipEnums.iconSymbol[id] ?? "circle") }
                    }
                } label: {
                    Image(systemName: GossipEnums.iconSymbol[gossip.int(option, "OptionIcon")] ?? "bubble.left.fill")
                        .foregroundStyle(Theme.tooltipGold)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Icon")
                TextField("Option text", text: Binding(get: { b("OptionText").wrappedValue.string }, set: { b("OptionText").wrappedValue = .text($0) }))
                    .textFieldStyle(.roundedBorder)
                Button { gossip.moveOption(menu, option.id, by: -1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless)
                Button { gossip.moveOption(menu, option.id, by: 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless)
                Button(role: .destructive) { gossip.removeOption(menu, option.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
            }
            if isSelected {
                details
            } else {
                summary
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(isSelected ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
    }

    private var summary: some View {
        HStack(spacing: 8) {
            Text(GossipEnums.optionType.name(for: gossip.int(option, "OptionType")) ?? "Type \(gossip.int(option, "OptionType"))")
                .font(.caption).foregroundStyle(.secondary)
            let a = gossip.int(option, "ActionMenuID")
            if a > 0 { Label("Menu \(String(a))", systemImage: "arrow.turn.down.right").font(.caption).foregroundStyle(.secondary) }
            if gossip.int(option, "BoxMoney") > 0 { MoneyText(copper: gossip.int(option, "BoxMoney")).font(.caption) }
            if !smartRules.isEmpty { Badge(text: "\(smartRules.count) SmartAI", color: .purple) }
            Spacer()
            Text(verbatim: "#\(optionID)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
        }
    }

    private var details: some View {
        let schema = gossip.optionSchema
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                row(FieldSpec("OptionType", "Action", .enumeration(GossipEnums.optionType), help: "What clicking the option does"), schema)
                row(FieldSpec("OptionNpcFlag", "Needs NPC Flag", .flags(GameEnums.npcFlags), help: "Option is only shown if the NPC has one of these flags"), schema)
                GridRow {
                    Text("Opens Sub-dialog").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    HStack {
                        IntegerField(value: b("ActionMenuID"), width: 100)
                        let a = gossip.int(option, "ActionMenuID")
                        if a > 0 {
                            Button("Open") { onOpenSubmenu(a) }.controlSize(.small).disabled(gossip.menus[a] == nil)
                        } else {
                            Button("Create Sub-dialog") {
                                Task {
                                    guard let db = app.db else { return }
                                    if let m = try? await gossip.addSubmenu(for: menu, option: option.id, db: db) { onOpenSubmenu(m) }
                                }
                            }.controlSize(.small)
                        }
                        Spacer()
                    }
                }
                row(FieldSpec("ActionPoiID", "Map POI", .integer), schema)
                row(FieldSpec("BoxCoded", "Ask for Code", .bool), schema)
                row(FieldSpec("BoxMoney", "Costs", .money), schema)
                row(FieldSpec("BoxText", "Confirm Text", .text, help: "Shows a confirmation popup with this text"), schema)
            }
            HStack {
                Image(systemName: "brain.head.profile").foregroundStyle(.purple)
                if smartRules.isEmpty {
                    Text("No SmartAI reaction").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("\(smartRules.count) SmartAI rule\(smartRules.count == 1 ? "" : "s") react to this option").font(.callout)
                }
                Spacer()
                if let s = model.smart {
                    Button("Add SmartAI Reaction") {
                        if (model.value("AIName").string).isEmpty { model.binding("AIName").wrappedValue = .text("SmartAI") }
                        s.addRow(to: s.mainKey, values: [
                            "event_type": .integer(62), "event_param1": .integer(menu), "event_param2": .integer(optionID),
                            "action_type": .integer(72), "target_type": .integer(7),
                        ])
                        app.show(.info, "Added a \"Gossip Option Selected\" rule — edit it in the SmartAI tab")
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func row(_ spec: FieldSpec, _ schema: TableSchema?) -> some View {
        GridRow {
            Text(spec.label).foregroundStyle(.secondary).lineLimit(1).gridColumnAlignment(.trailing)
                .help(spec.help ?? spec.column)
            FieldControl(spec: spec, column: schema?.column(spec.column), value: b(spec.column))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - In-game style preview

struct GossipPreview: View {
    let gossip: GossipModel
    let npcName: String
    let menu: Int64
    @Binding var path: [Int64]
    let root: Int64
    @Binding var selected: UUID?

    private static let parchment = Color(red: 0.95, green: 0.89, blue: 0.75)
    private static let ink = Color(red: 0.22, green: 0.13, blue: 0.04)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Breadcrumb
            HStack(spacing: 4) {
                Button { path = [] } label: { Text("Main") }.buttonStyle(.link).disabled(path.isEmpty)
                ForEach(Array(path.enumerated()), id: \.offset) { i, m in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    Button { path = Array(path.prefix(i + 1)) } label: { Text(verbatim: "Menu \(m)") }
                        .buttonStyle(.link).disabled(i == path.count - 1)
                }
                Spacer()
                if !path.isEmpty {
                    Button { path.removeLast() } label: { Label("Back", systemImage: "chevron.left") }.controlSize(.small)
                }
            }
            .font(.callout)
            .padding(12)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Circle().fill(Color(red: 0.35, green: 0.25, blue: 0.15).gradient).frame(width: 38, height: 38)
                            .overlay(Image(systemName: "person.fill").foregroundStyle(Self.parchment))
                        Text(npcName).font(.system(size: 15, weight: .bold, design: .serif))
                    }
                    let text = (gossip.menus[menu] ?? []).map { gossip.greeting($0) }.first { !$0.isEmpty } ?? ""
                    Text(render(text.isEmpty ? "(no text)" : text))
                        .font(.system(size: 13, design: .serif))
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(gossip.options[menu] ?? []) { o in
                            Button {
                                selected = o.id
                                let a = gossip.int(o, "ActionMenuID")
                                if a > 0, gossip.menus[a] != nil { path.append(a) }
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: GossipEnums.iconSymbol[gossip.int(o, "OptionIcon")] ?? "bubble.left.fill")
                                        .foregroundStyle(Color(red: 0.55, green: 0.38, blue: 0.08))
                                        .frame(width: 18)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(render(o.values["OptionText"]?.string ?? ""))
                                            .font(.system(size: 13, design: .serif))
                                            .foregroundStyle(Color(red: 0.1, green: 0.1, blue: 0.45))
                                            .multilineTextAlignment(.leading)
                                        Text(destination(o)).font(.caption2).foregroundStyle(Self.ink.opacity(0.55))
                                    }
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(RoundedRectangle(cornerRadius: 4).fill(selected == o.id ? Self.ink.opacity(0.08) : .clear).padding(-4))
                        }
                    }
                }
                .foregroundStyle(Self.ink)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Self.parchment.gradient))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Self.ink.opacity(0.3), lineWidth: 1))
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .environment(\.colorScheme, .light)
            }
            Text("Click an option to follow it, like in game.").font(.caption).foregroundStyle(.tertiary).padding(.horizontal, 12).padding(.bottom, 10)
        }
    }

    private func destination(_ o: RelatedRow) -> String {
        let a = gossip.int(o, "ActionMenuID")
        let type = GossipEnums.optionType.name(for: gossip.int(o, "OptionType")) ?? ""
        if a > 0 { return "→ opens menu \(a)" }
        return "→ \(type)"
    }

    private func render(_ t: String) -> String {
        t.replacingOccurrences(of: "$B", with: "\n").replacingOccurrences(of: "$b", with: "\n")
            .replacingOccurrences(of: "$N", with: "Adventurer").replacingOccurrences(of: "$n", with: "Adventurer")
            .replacingOccurrences(of: "$C", with: "Mage").replacingOccurrences(of: "$c", with: "mage")
            .replacingOccurrences(of: "$R", with: "Human").replacingOccurrences(of: "$r", with: "human")
    }
}
