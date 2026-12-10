import SwiftUI

/// Worldserver console helpers that work without a character of their own.
@MainActor
enum GameConsole {
    /// Teleports a character through a temporary game_tele entry ("ACBuilder").
    static func teleport(app: AppModel, character: String, map: Int64, x: Double, y: Double, z: Double, o: Double) async throws -> String {
        guard let db = app.db, let soap = app.soap else { throw MySQLError(code: 0, sqlState: "", message: "No SOAP connection") }
        try await db.transaction([
            "DELETE FROM `game_tele` WHERE `name` = 'ACBuilder';",
            "INSERT INTO `game_tele` (`id`, `position_x`, `position_y`, `position_z`, `orientation`, `map`, `name`) SELECT COALESCE(MAX(`id`), 0) + 1, \(x), \(y), \(z), \(o), \(map), 'ACBuilder' FROM `game_tele`;",
        ])
        _ = try await soap.execute("reload game_tele")
        return try await soap.execute("tele name \(character) ACBuilder")
    }

    static func characters(app: AppModel) async -> [(name: String, online: Bool)] {
        guard let db = app.db else { return [] }
        let chars = SQL.ident(app.activeProfile.charactersDatabase)
        let r = try? await db.query("SELECT `name`, `online` FROM \(chars).`characters` ORDER BY `online` DESC, `logout_time` DESC LIMIT 60")
        return (r?.rows ?? []).map { ($0[0].string, ($0[1].int ?? 0) != 0) }
    }
}

/// "Test in Game": send the item, teleport to a spawn or quest giver, reload the record on the server,
/// or copy the in-game command for what the console can't do (spawning next to you).
struct TestInGameButton: View {
    @Bindable var model: RecordEditorModel
    @State private var show = false

    var body: some View {
        Button { show = true } label: { Label("Test in Game", systemImage: "gamecontroller") }
            .disabled(model.isNew)
            .help("Try this in the game: mail the item to your character, go to a spawn or quest giver, reload it on the server")
            .popover(isPresented: $show, arrowEdge: .bottom) { TestInGamePopover(model: model) }
    }
}

private struct TestInGamePopover: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    @AppStorage("teleport.character") private var character = ""
    @State private var characters: [(name: String, online: Bool)] = []
    @State private var count = 1
    @State private var status: String?
    @State private var busy = false

    private var kind: EntityKind { model.def.kind }
    private var id: Int64 { model.recordID }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Test \(model.displayName) in Game").wowHeadline(15)
            if model.isDirty {
                Label("Unsaved changes: save first, the server only sees what's in the database.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if app.soap == nil {
                Text("Sending, teleporting and reloading need the worldserver console (SOAP): Settings → Server. You can still copy the command for the game chat.")
                    .font(.callout).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Character", selection: $character) {
                    if character.isEmpty { Text("Choose…").tag("") }
                    ForEach(characters, id: \.name) { c in Text(c.online ? "\(c.name)  ● online" : c.name).tag(c.name) }
                }
            }
            actions
            Divider()
            HStack {
                Text("In the game chat:").font(.caption).foregroundStyle(Wow.muted)
                Text(chatCommand).font(.caption.monospaced()).foregroundStyle(Wow.cream).textSelection(.enabled)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(chatCommand, forType: .string)
                    app.show(.info, "Copied — paste it in the game chat")
                }
            }
            Text(chatHint).font(.caption).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
            if let status {
                Text(status).font(.caption.monospaced()).foregroundStyle(Wow.cream).fixedSize(horizontal: false, vertical: true)
                    .padding(6).background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.3)))
            }
        }
        .buttonStyle(WowSecondaryButtonStyle())
        .controlSize(.small)
        .padding(16)
        .frame(width: 420)
        .task {
            characters = await GameConsole.characters(app: app)
            if character.isEmpty { character = characters.first(where: \.online)?.name ?? characters.first?.name ?? "" }
        }
    }

    private var canRun: Bool { app.soap != nil && !character.isEmpty && !busy }

    @ViewBuilder
    private var actions: some View {
        switch kind {
        case .item:
            HStack {
                Stepper("Count: \(count)", value: $count, in: 1...200)
                Spacer()
                Button { run { try await app.soap!.execute("send items \(character) \"AzerothCore Builder\" \"Test item from the editor\" \(id):\(count)") } }
                    label: { Label("Send by Mail", systemImage: "envelope.fill") }
                    .buttonStyle(WowButtonStyle()).disabled(!canRun)
            }
            Text("Arrives in the character's mailbox (online characters get it right away).").font(.caption).foregroundStyle(Wow.muted)
        case .creature:
            HStack {
                Button { Task { await goToSpawn() } } label: { Label("Go to a Spawn", systemImage: "location.fill") }.disabled(!canRun)
                Button { run { try await app.soap!.execute("reload creature_template \(id)") } } label: { Label("Reload in Game", systemImage: "arrow.clockwise") }
                    .disabled(app.soap == nil || busy)
                    .help("Existing spawns pick up the saved template changes (respawn them to see model changes)")
            }
        case .gameObject:
            Button { Task { await goToSpawn() } } label: { Label("Go to a Spawn", systemImage: "location.fill") }.disabled(!canRun)
        case .quest:
            HStack {
                Button { Task { await goToQuestGiver() } } label: { Label("Go to the Quest Giver", systemImage: "location.fill") }.disabled(!canRun)
                Button { run { try await app.soap!.execute("reload quest_template") } } label: { Label("Reload Quests", systemImage: "arrow.clockwise") }
                    .disabled(app.soap == nil || busy)
            }
        }
    }

    private var chatCommand: String {
        switch kind {
        case .item: return ".additem \(id) \(count)"
        case .creature: return ".npc add temp \(id)"
        case .gameObject: return ".gobject add temp \(id)"
        case .quest: return ".quest add \(id)"
        }
    }

    private var chatHint: String {
        switch kind {
        case .item: return "Adds it to the bags of your target (or yourself)."
        case .creature, .gameObject: return "Spawns it where you stand, until the server restarts — nothing is saved in the database."
        case .quest: return "Puts the quest in your target's quest log (or your own)."
        }
    }

    private func run(_ op: @escaping () async throws -> String) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let out = try await op()
                status = out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Done." : out
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func goToSpawn() async {
        guard let db = app.db else { return }
        let table = kind == .creature ? "creature" : "gameobject"
        let col = await db.spawnEntryColumn(table)
        guard let r = try? await db.query("SELECT `map`, `position_x`, `position_y`, `position_z`, `orientation` FROM `\(table)` WHERE \(SQL.ident(col)) = \(id) LIMIT 1").rows.first else {
            status = "It has no spawns yet. Use the command below to spawn it where you stand."
            return
        }
        run { try await GameConsole.teleport(app: app, character: character, map: r[0].int ?? 0, x: r[1].double ?? 0, y: r[2].double ?? 0,
                                             z: (r[3].double ?? 0) + 0.5, o: r[4].double ?? 0) }
    }

    private func goToQuestGiver() async {
        guard let db = app.db else { return }
        let col = await db.spawnEntryColumn("creature")
        let sql = """
            SELECT c.`map`, c.`position_x`, c.`position_y`, c.`position_z`, c.`orientation` FROM `creature_queststarter` s
            JOIN `creature` c ON c.\(SQL.ident(col)) = s.`id` WHERE s.`quest` = \(id) LIMIT 1
            """
        let sqlGO = """
            SELECT g.`map`, g.`position_x`, g.`position_y`, g.`position_z`, g.`orientation` FROM `gameobject_queststarter` s
            JOIN `gameobject` g ON g.`id` = s.`id` WHERE s.`quest` = \(id) LIMIT 1
            """
        var found = (try? await db.query(sql))?.rows.first
        if found == nil { found = (try? await db.query(sqlGO))?.rows.first }
        guard let r = found else {
            status = "No spawned NPC or object starts this quest (it may start from an item or area)."
            return
        }
        run { try await GameConsole.teleport(app: app, character: character, map: r[0].int ?? 0, x: r[1].double ?? 0, y: r[2].double ?? 0,
                                             z: (r[3].double ?? 0) + 0.5, o: r[4].double ?? 0) }
    }
}
