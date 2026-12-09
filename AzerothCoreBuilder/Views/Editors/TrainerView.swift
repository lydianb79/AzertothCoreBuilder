import SwiftUI

struct TrainerView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    @Bindable var trainer: TrainerModel
    @State private var showPicker = false
    @State private var showCreate = false
    @State private var busy = false

    private var npcFlag: Int64 { model.value("npcflag").int ?? 0 }

    var body: some View {
        Group {
            if trainer.trainerID == 0 || trainer.trainer == nil {
                VStack(spacing: 14) {
                    EmptyStateView(symbol: "book.closed", title: "Not a trainer",
                                   message: "Link this NPC to a trainer to let players learn spells, professions or riding from it.")
                    HStack {
                        Button { showCreate = true } label: { Label("Create New Trainer", systemImage: "plus") }
                            .buttonStyle(WowButtonStyle())
                        Button { showPicker = true } label: { Label("Use Existing Trainer…", systemImage: "magnifyingglass") }
                    }
                    .controlSize(.large)
                    if trainer.trainerID > 0 && trainer.trainer == nil {
                        Text("Linked to trainer \(String(trainer.trainerID)), which does not exist.").foregroundStyle(.red).font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        issues
                        headerCard
                        spellsCard
                    }
                    .padding(20)
                    .frame(maxWidth: 1100, alignment: .leading)
                }
            }
        }
        .sheet(isPresented: $showPicker) {
            TrainerPickerSheet { id in
                Task {
                    guard let db = app.db else { return }
                    try? await trainer.use(id, db: db)
                    addTrainerFlags()
                }
            }
        }
        .sheet(isPresented: $showCreate) {
            NewTrainerSheet { type, req, greeting in
                Task {
                    guard let db = app.db else { return }
                    do {
                        try await trainer.createNew(db: db, type: type, requirement: req, greeting: greeting)
                        addTrainerFlags()
                    } catch { app.show(.error, error.localizedDescription) }
                }
            }
        }
    }

    private func addTrainerFlags() {
        let type = trainer.trainer?["Type"]?.int ?? 0
        var f = npcFlag | 0x1 | 0x10
        if type == 0 { f |= 0x20 } else if type == 2 { f |= 0x40 }
        model.binding("npcflag").wrappedValue = .integer(f)
    }

    // MARK: Issues

    @ViewBuilder private var issues: some View {
        let missingFlag = npcFlag & 0x10 == 0
        let root = model.value("gossip_menu_id").int ?? 0
        let needsOption = root > 0 && !(model.gossip?.options.values.flatMap { $0 }.contains { ($0.values["OptionType"]?.int ?? 0) == 5 } ?? true)
        if missingFlag || needsOption {
            VStack(alignment: .leading, spacing: 6) {
                if missingFlag {
                    issueRow("The NPC lacks the Trainer NPC flag, so the trainer window can't open.", "Add Flags") { addTrainerFlags() }
                }
                if needsOption {
                    issueRow("This NPC has a dialog, so players need a “Train me” option to reach the trainer.", "Add Option") {
                        model.gossip?.addOption(to: root, text: "I would like to train.", icon: 3, type: 5)
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.08)))
        }
    }

    private func issueRow(_ text: String, _ button: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.callout)
            Spacer()
            Button(button, action: action).controlSize(.small)
        }
    }

    // MARK: Header

    private var headerCard: some View {
        let schema = trainer.trainerSchema
        let type = trainer.trainer?["Type"]?.int ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IconTile(symbol: "book.closed.fill", color: .brown, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Trainer").wowHeadline()
                    Text(verbatim: "trainer.Id \(trainer.trainerID)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if trainer.sharedCount > 0 {
                    Badge(text: "Shared with \(trainer.sharedCount) other NPC\(trainer.sharedCount == 1 ? "" : "s")", color: .orange)
                        .help("Every class/profession trainer of the same kind usually shares one trainer — edits affect all of them")
                    Button("Make Private Copy") {
                        Task { guard let db = app.db else { return }; try? await trainer.makePrivateCopy(db: db) }
                    }.controlSize(.small)
                }
                Spacer()
                Menu {
                    Button("Switch to Another Trainer…") { showPicker = true }
                    Button("Unlink Trainer", role: .destructive) { trainer.remove() }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden).fixedSize()
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    label("Type")
                    FieldControl(spec: FieldSpec("Type", "Type", .enumeration(GossipEnums.trainerType)), column: schema?.column("Type"), value: trainer.trainerBinding("Type"))
                }
                GridRow {
                    label(type == 0 ? "Class" : "Requirement")
                    if type == 0 {
                        FieldControl(spec: FieldSpec("Requirement", "Class", .enumeration(GossipEnums.classes)), column: schema?.column("Requirement"), value: trainer.trainerBinding("Requirement"))
                    } else {
                        HStack {
                            FieldControl(spec: FieldSpec("Requirement", "Requirement", .integer), column: schema?.column("Requirement"), value: trainer.trainerBinding("Requirement"))
                            Text(type == 2 ? "Skill line ID (e.g. 164 Blacksmithing, 171 Alchemy)" : "Race / requirement (0 = none)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                GridRow {
                    label("Greeting")
                    MultilineField(text: Binding(get: { trainer.trainerBinding("Greeting").wrappedValue.string },
                                                 set: { trainer.trainerBinding("Greeting").wrappedValue = .text($0) }))
                }
            }
        }
        .card(padding: 12)
    }

    private func label(_ s: String) -> some View {
        Text(s).foregroundStyle(.secondary).frame(minWidth: 90, alignment: .trailing).gridColumnAlignment(.trailing)
    }

    // MARK: Spells

    private var spellsCard: some View {
        let schema = trainer.spellSchema
        let sorted = trainer.spells.sorted { ($0.values["ReqLevel"]?.int ?? 0, $0.values["SpellId"]?.int ?? 0) < ($1.values["ReqLevel"]?.int ?? 0, $1.values["SpellId"]?.int ?? 0) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Spells (\(trainer.spells.count))", systemImage: "wand.and.stars").wowHeadline()
                Spacer()
                Button { trainer.addSpell() } label: { Label("Add Spell", systemImage: "plus") }
            }
            if app.dbc.isEmpty {
                Text("Tip: add your client DBC folder in Settings to see spell names.").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Text("Spell").frame(maxWidth: .infinity, alignment: .leading)
                Text("Level").frame(width: 60, alignment: .leading)
                Text("Cost").frame(width: 215, alignment: .leading)
                Text("Skill / Rank").frame(width: 150, alignment: .leading)
                Text("Requires Spell").frame(width: 200, alignment: .leading)
                Color.clear.frame(width: 20)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(Array(sorted.enumerated()), id: \.element.id) { i, r in
                HStack(spacing: 10) {
                    FieldControl(spec: FieldSpec("SpellId", "Spell", .dbc(.spell)), column: schema?.column("SpellId"), value: trainer.spellBinding(r.id, "SpellId"), compact: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    IntegerField(value: trainer.spellBinding(r.id, "ReqLevel"), range: 0...255, width: 60)
                    MoneyField(value: trainer.spellBinding(r.id, "MoneyCost")).frame(width: 215, alignment: .leading)
                    HStack(spacing: 4) {
                        IntegerField(value: trainer.spellBinding(r.id, "ReqSkillLine"), width: 70)
                        IntegerField(value: trainer.spellBinding(r.id, "ReqSkillRank"), width: 70)
                    }.frame(width: 150, alignment: .leading)
                    FieldControl(spec: FieldSpec("ReqAbility1", "Requires", .dbc(.spell)), column: schema?.column("ReqAbility1"), value: trainer.spellBinding(r.id, "ReqAbility1"), compact: true)
                        .frame(width: 200, alignment: .leading)
                    Button { trainer.removeSpell(r.id) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).frame(width: 20)
                }
                .padding(.vertical, 3)
                .background(i.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
            }
        }
        .card(padding: 12)
    }
}

// MARK: - Sheets

struct TrainerPickerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let onPick: (Int64) -> Void
    struct Row: Identifiable { let id: Int64; let type: Int64; let req: Int64; let greeting: String; let spells: Int64; let npcs: Int64 }
    @State private var rows: [Row] = []
    @State private var selection: Int64?
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a Trainer").font(.title3.weight(.semibold))
            TextField("Filter by greeting, class or ID", text: $query).textFieldStyle(.roundedBorder)
            Table(filtered, selection: $selection) {
                TableColumn("ID") { (r: Row) in Text(verbatim: "\(r.id)").monospacedDigit() }.width(50)
                TableColumn("Type") { (r: Row) in Text(GossipEnums.trainerType.name(for: r.type) ?? "\(r.type)") }.width(90)
                TableColumn("For") { (r: Row) in Text(r.type == 0 ? (GossipEnums.classes.name(for: r.req) ?? "\(r.req)") : (r.req == 0 ? "—" : "\(r.req)")) }.width(90)
                TableColumn("Spells") { (r: Row) in Text(verbatim: "\(r.spells)").monospacedDigit() }.width(50)
                TableColumn("NPCs") { (r: Row) in Text(verbatim: "\(r.npcs)").monospacedDigit() }.width(45)
                TableColumn("Greeting") { (r: Row) in Text(r.greeting).lineLimit(1).foregroundStyle(.secondary) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Trainer") { if let s = selection { onPick(s); dismiss() } }
                    .keyboardShortcut(.defaultAction).disabled(selection == nil)
            }
        }
        .padding(20)
        .frame(width: 760, height: 520)
        .task {
            guard let db = app.db else { return }
            let r = try? await db.query("""
                SELECT t.Id, t.Type, t.Requirement, t.Greeting,
                  (SELECT COUNT(*) FROM trainer_spell s WHERE s.TrainerId = t.Id),
                  (SELECT COUNT(*) FROM creature_default_trainer c WHERE c.TrainerId = t.Id)
                FROM trainer t ORDER BY t.Id
                """)
            rows = r?.rows.map { Row(id: $0[0].int ?? 0, type: $0[1].int ?? 0, req: $0[2].int ?? 0, greeting: $0[3].string, spells: $0[4].int ?? 0, npcs: $0[5].int ?? 0) } ?? []
        }
    }

    private var filtered: [Row] {
        let q = query.lowercased()
        guard !q.isEmpty else { return rows }
        return rows.filter { r in
            r.greeting.lowercased().contains(q) || String(r.id) == q || (r.type == 0 && (GossipEnums.classes.name(for: r.req)?.lowercased().contains(q) ?? false))
        }
    }
}

struct NewTrainerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onCreate: (Int64, Int64, String) -> Void
    @State private var type: Int64 = 0
    @State private var classID: Int64 = 1
    @State private var requirement: Int64 = 0
    @State private var greeting = "Hello, $c! Ready for some training?"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Trainer").font(.title3.weight(.semibold))
            Form {
                Picker("Type", selection: $type) {
                    ForEach(GossipEnums.trainerType.options, id: \.0) { Text($0.1).tag($0.0) }
                }
                if type == 0 {
                    Picker("Class", selection: $classID) {
                        ForEach(GossipEnums.classes.options, id: \.0) { Text($0.1).tag($0.0) }
                    }
                } else {
                    TextField(type == 2 ? "Skill line ID" : "Requirement", value: $requirement, format: .number.grouping(.never))
                }
                TextField("Greeting", text: $greeting)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { onCreate(type, type == 0 ? classID : requirement, greeting); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
