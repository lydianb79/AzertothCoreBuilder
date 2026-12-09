import SwiftUI

/// Teleports one of your characters to a spot, through the worldserver console (SOAP).
/// The console has no character of its own, so `.go xyz` can't be used: the spot is stored as a
/// teleport location named "ACBuilder" (game_tele) and `.tele name <character> ACBuilder` is run —
/// this also works for offline characters (they log in there).
struct TeleportButton: View {
    @Environment(AppModel.self) private var app
    let map: Int64
    let x: Double, y: Double, z: Double
    var o: Double = 0
    @State private var show = false

    var body: some View {
        Button { show = true } label: { Label("Teleport", systemImage: "location.fill") }
            .controlSize(.small)
            .help("Teleport one of your characters here (needs SOAP)")
            .popover(isPresented: $show, arrowEdge: .bottom) {
                TeleportPopover(map: map, x: x, y: y, z: z, o: o) { show = false }
            }
    }
}

private struct TeleportPopover: View {
    @Environment(AppModel.self) private var app
    let map: Int64
    let x: Double, y: Double, z: Double, o: Double
    let done: () -> Void
    @AppStorage("teleport.character") private var character = ""
    @State private var characters: [(name: String, online: Bool)] = []
    @State private var status: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Teleport Character").wowHeadline(14)
            Text(String(format: "%@ · %.1f, %.1f, %.1f", app.dbcName(.map, map) ?? "Map \(map)", x, y, z))
                .font(.caption.monospaced()).foregroundStyle(.secondary)
            if app.soap == nil {
                Text("Needs the worldserver console (SOAP). Set it up in Settings → Server.")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Button("Copy .go Command Instead") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(format: ".go xyz %.3f %.3f %.3f %lld %.3f", x, y, z, map, o), forType: .string)
                    app.show(.info, "Copied — paste it in the game chat")
                    done()
                }
            } else {
                Picker("Character", selection: $character) {
                    if character.isEmpty { Text("Choose…").tag("") }
                    ForEach(characters, id: \.name) { c in Text(c.online ? "\(c.name)  ● online" : c.name).tag(c.name) }
                }
                if let status { Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Spacer()
                    Button(busy ? "Teleporting…" : "Teleport") { Task { await teleport() } }
                        .buttonStyle(WowButtonStyle())
                        .keyboardShortcut(.defaultAction)
                        .disabled(character.isEmpty || busy)
                }
            }
        }
        .padding(14)
        .frame(width: 300)
        .task { await loadCharacters() }
    }

    private func loadCharacters() async {
        guard let db = app.db else { return }
        let chars = SQL.ident(app.activeProfile.charactersDatabase)
        if let r = try? await db.query("SELECT `name`, `online` FROM \(chars).`characters` ORDER BY `online` DESC, `logout_time` DESC LIMIT 60") {
            characters = r.rows.map { ($0[0].string, ($0[1].int ?? 0) != 0) }
            if character.isEmpty { character = characters.first(where: \.online)?.name ?? characters.first?.name ?? "" }
        }
    }

    private func teleport() async {
        guard let db = app.db, let soap = app.soap else { return }
        busy = true
        defer { busy = false }
        do {
            try await db.transaction([
                "DELETE FROM `game_tele` WHERE `name` = 'ACBuilder';",
                "INSERT INTO `game_tele` (`id`, `position_x`, `position_y`, `position_z`, `orientation`, `map`, `name`) SELECT COALESCE(MAX(`id`), 0) + 1, \(x), \(y), \(z), \(o), \(map), 'ACBuilder' FROM `game_tele`;",
            ])
            _ = try await soap.execute("reload game_tele")
            let out = try await soap.execute("tele name \(character) ACBuilder")
            status = out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Done." : out
            app.show(.success, "\(character) teleported")
            try? await Task.sleep(for: .seconds(1))
            done()
        } catch {
            status = error.localizedDescription
        }
    }
}
