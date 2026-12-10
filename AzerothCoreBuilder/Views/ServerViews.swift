import SwiftUI

private func raceName(_ r: Int64) -> String { RaceClass.race(Int(r))?.name ?? "Race \(r)" }
private func className(_ c: Int64) -> String { RaceClass.cls(Int(c))?.name ?? "Class \(c)" }

/// Runs a console command and shows the answer as a toast.
@MainActor
private func console(_ app: AppModel, _ command: String, done: String? = nil) async -> String? {
    guard let soap = app.soap else { app.show(.error, "Needs the worldserver console (SOAP): Settings → Server"); return nil }
    do {
        let out = try await soap.execute(command).trimmingCharacters(in: .whitespacesAndNewlines)
        app.show(.success, done ?? (out.isEmpty ? "Done" : String(out.prefix(120))))
        return out
    } catch {
        app.show(.error, error.localizedDescription)
        return nil
    }
}

// MARK: - Live server

struct LiveServerView: View {
    @Environment(AppModel.self) private var app
    @State private var info: [String] = []
    @State private var online: [(guid: Int64, name: String, level: Int64, race: Int64, cls: Int64, zone: Int64)] = []
    @State private var message = ""
    @State private var mailSubject = ""
    @State private var mailBody = ""
    @State private var mailItem: Int64 = 0
    @State private var mailCount = 1
    @State private var confirmRestart = false
    @State private var restartSeconds = 300
    @State private var pickItem = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Live Server").font(Wow.font(24)).foregroundStyle(Wow.gold)
                    Spacer()
                    Button { Task { await refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }.buttonStyle(WowSecondaryButtonStyle())
                }
                if app.soap == nil {
                    Label("Status, announcements and actions need the worldserver console (SOAP): Settings → Server. The player list still works.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                card("STATUS") {
                    if info.isEmpty { Text(app.soap == nil ? "—" : "…").foregroundStyle(Wow.muted) }
                    ForEach(info, id: \.self) { Text($0).foregroundStyle(Wow.cream).textSelection(.enabled) }
                    HStack {
                        Button { Task { _ = await console(app, "saveall", done: "All players saved") } } label: { Label("Save All Players", systemImage: "square.and.arrow.down") }
                        Spacer()
                        Picker("", selection: $restartSeconds) {
                            Text("in 1 min").tag(60); Text("in 5 min").tag(300); Text("in 15 min").tag(900)
                        }
                        .labelsHidden().fixedSize()
                        Button { confirmRestart = true } label: { Label("Restart Server…", systemImage: "power") }
                        Button { Task { _ = await console(app, "server restart cancel", done: "Restart cancelled") } } label: { Text("Cancel Restart") }
                    }
                    .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small).disabled(app.soap == nil)
                }
                card("PLAYERS ONLINE (\(online.count))") {
                    if online.isEmpty { Text("Nobody is online.").foregroundStyle(Wow.muted) }
                    ForEach(online, id: \.guid) { c in
                        HStack(spacing: 10) {
                            Button { app.characterFocus = c.name; app.section = .characters } label: { Text(c.name).foregroundStyle(Wow.gold) }.buttonStyle(.plain)
                            Text("Level \(c.level) \(raceName(c.race)) \(className(c.cls))").foregroundStyle(Wow.cream)
                            Text(app.dbcName(.area, c.zone) ?? "").foregroundStyle(Wow.muted)
                            Spacer()
                        }
                    }
                }
                card("ANNOUNCE") {
                    TextField("Message to everyone online", text: $message).textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Announce in Chat") { Task { _ = await console(app, "announce \(message)", done: "Announced") } }
                        Button("Show on Screen") { Task { _ = await console(app, "notify \(message)", done: "Shown on screen") } }
                    }
                    .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small).disabled(message.isEmpty || app.soap == nil)
                }
                card("MAIL EVERYONE ONLINE") {
                    TextField("Subject", text: $mailSubject).textFieldStyle(.roundedBorder)
                    TextField("Text", text: $mailBody, axis: .vertical).textFieldStyle(.roundedBorder)
                    HStack {
                        if mailItem > 0 { ItemLink(id: mailItem, iconSize: 20); Stepper("× \(mailCount)", value: $mailCount, in: 1...200).fixedSize() }
                        Button(mailItem > 0 ? "Change Item…" : "Attach Item…") { pickItem = true }
                        if mailItem > 0 { Button("Remove Item") { mailItem = 0 } }
                        Spacer()
                        Button("Send to \(online.count) Player\(online.count == 1 ? "" : "s")") { Task { await mailAll() } }
                            .buttonStyle(WowButtonStyle()).disabled(mailSubject.isEmpty || online.isEmpty || app.soap == nil)
                    }
                    .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                }
            }
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .sheet(isPresented: $pickItem) { EntityPickerSheet(kind: .item) { mailItem = $0 } }
        .confirmationDialog("Restart the worldserver in \(restartSeconds / 60) minute\(restartSeconds == 60 ? "" : "s")?", isPresented: $confirmRestart) {
            Button("Restart", role: .destructive) { Task { _ = await console(app, "server restart \(restartSeconds)", done: "Restart scheduled") } }
        } message: { Text("Players get a countdown. Docker restarts the server automatically when it's set to restart.") }
    }

    private func card<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            c()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.25)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Wow.goldDark.opacity(0.6)))
    }

    private func refresh() async {
        if let soap = app.soap, let out = try? await soap.execute("server info") {
            info = out.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        guard let db = app.db else { return }
        let chars = SQL.ident(app.activeProfile.charactersDatabase)
        let r = try? await db.query("SELECT `guid`, `name`, `level`, `race`, `class`, `zone` FROM \(chars).`characters` WHERE `online` = 1 ORDER BY `name`")
        online = (r?.rows ?? []).map { ($0[0].int ?? 0, $0[1].string, $0[2].int ?? 0, $0[3].int ?? 0, $0[4].int ?? 0, $0[5].int ?? 0) }
    }

    private func mailAll() async {
        guard let soap = app.soap else { return }
        var sent = 0
        for c in online {
            let cmd = mailItem > 0
                ? "send items \(c.name) \"\(mailSubject)\" \"\(mailBody)\" \(mailItem):\(mailCount)"
                : "send mail \(c.name) \"\(mailSubject)\" \"\(mailBody)\""
            if (try? await soap.execute(cmd)) != nil { sent += 1 }
        }
        app.show(.success, "Mail sent to \(sent) player\(sent == 1 ? "" : "s")")
    }
}

// MARK: - Characters

struct CharactersView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var list: [(guid: Int64, name: String, level: Int64, race: Int64, cls: Int64, online: Bool)] = []
    @State private var selected: Int64?
    @State private var error: String?

    var body: some View {
        SplitPane(.leading, key: "characters.list", defaultWidth: 300, minWidth: 240, maxWidth: 440) {
            if let g = selected { CharacterDetail(guid: g).id(g) }
            else { ContentUnavailableView("Choose a character", systemImage: "person.crop.circle", description: Text(error ?? "Players' characters from \(app.activeProfile.charactersDatabase) — read only; changes go through the server console.")) }
        } side: {
            VStack(spacing: 8) {
                Text("Characters").font(Wow.font(18)).foregroundStyle(Wow.gold).frame(maxWidth: .infinity, alignment: .leading)
                TextField("Search by name", text: $query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(list, id: \.guid) { c in
                            Button { selected = c.guid } label: {
                                HStack {
                                    Circle().fill(c.online ? .green : .clear).frame(width: 7, height: 7)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(c.name).foregroundStyle(selected == c.guid ? Wow.gold : Wow.cream)
                                        Text("\(c.level) \(raceName(c.race)) \(className(c.cls))").font(.caption).foregroundStyle(Wow.muted)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 3).padding(.horizontal, 6)
                                .background(RoundedRectangle(cornerRadius: 4).fill(selected == c.guid ? Wow.red.opacity(0.35) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(10)
        }
        .task(id: query) {
            if let f = app.characterFocus { query = f; app.characterFocus = nil }
            try? await Task.sleep(for: .milliseconds(200))
            await search()
        }
    }

    private func search() async {
        guard let db = app.db else { return }
        let chars = SQL.ident(app.activeProfile.charactersDatabase)
        let w = query.isEmpty ? "1=1" : "`name` LIKE \(SQLValue.text("%\(query)%").sqlLiteral)"
        do {
            let r = try await db.query("SELECT `guid`, `name`, `level`, `race`, `class`, `online` FROM \(chars).`characters` WHERE \(w) ORDER BY `online` DESC, `logout_time` DESC LIMIT 300")
            list = r.rows.map { ($0[0].int ?? 0, $0[1].string, $0[2].int ?? 0, $0[3].int ?? 0, $0[4].int ?? 0, ($0[5].int ?? 0) != 0) }
            if selected == nil, list.count == 1 { selected = list[0].guid }
            error = nil
        } catch { self.error = "Couldn't read \(app.activeProfile.charactersDatabase): \(error.localizedDescription)" }
    }
}

private struct CharacterDetail: View {
    @Environment(AppModel.self) private var app
    let guid: Int64
    @State private var c: [String: SQLValue] = [:]
    @State private var items: [(slot: Int64, bag: Int64, item: Int64, count: Int64)] = []
    @State private var bagSlots: [Int64: Int64] = [:]   // bag item guid → equipped bag slot
    @State private var quests: [(id: Int64, status: Int64)] = []
    @State private var rewarded: Int64 = 0
    @State private var mail: Int64 = 0
    @State private var home: (map: Int64, x: Double, y: Double, z: Double)?
    @State private var pickItem = false
    @State private var gold = 10

    private var name: String { c["name"]?.string ?? "" }
    static let slots = ["Head", "Neck", "Shoulders", "Shirt", "Chest", "Waist", "Legs", "Feet", "Wrists", "Hands", "Finger", "Finger", "Trinket", "Trinket", "Back", "Main Hand", "Off Hand", "Ranged", "Tabard"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                actions
                HStack(alignment: .top, spacing: 18) {
                    section("EQUIPPED") {
                        ForEach(items.filter { $0.bag == 0 && $0.slot < 19 }.sorted { $0.slot < $1.slot }, id: \.slot) { it in
                            HStack {
                                Text(Self.slots[Int(it.slot)]).font(.caption).foregroundStyle(Wow.muted).frame(width: 70, alignment: .leading)
                                ItemLink(id: it.item, iconSize: 22)
                            }
                        }
                    }
                    section("BAGS") {
                        let carried = items.filter { ($0.bag == 0 && $0.slot >= 23 && $0.slot < 39) || bagSlots[$0.bag] != nil }
                        if carried.isEmpty { Text("Empty").foregroundStyle(Wow.muted) }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 40))], spacing: 6) {
                            ForEach(Array(carried.enumerated()), id: \.offset) { _, it in
                                ItemCountIcon(item: it.item, count: it.count)
                            }
                        }
                        let bank = items.filter { $0.bag == 0 && $0.slot >= 39 && $0.slot < 67 }.count
                        if bank > 0 { Text("\(bank) item\(bank == 1 ? "" : "s") in the bank").font(.caption).foregroundStyle(Wow.muted) }
                    }
                }
                section("QUESTS IN THE LOG (\(quests.count)) · \(rewarded) completed") {
                    ForEach(quests, id: \.id) { q in
                        HStack { EntityLink(kind: .quest, id: q.id); Text(q.status == 1 ? "ready to turn in" : "in progress").font(.caption).foregroundStyle(Wow.muted) }
                    }
                }
            }
            .padding(18)
        }
        .task { await load() }
        .sheet(isPresented: $pickItem) {
            EntityPickerSheet(kind: .item) { id in if id > 0 { Task { _ = await console(app, "send items \(name) \"AzerothCore Builder\" \"From the game masters\" \(id):1", done: "Item mailed to \(name)") } } }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(name).font(Wow.font(24)).foregroundStyle(Wow.gold)
                    if (c["online"]?.int ?? 0) != 0 { Badge(text: "ONLINE", color: .green) }
                }
                Text("Level \(c["level"]?.int ?? 0) \(raceName(c["race"]?.int ?? 0)) \(className(c["class"]?.int ?? 0)) · \(app.dbcName(.area, c["zone"]?.int ?? 0) ?? "") · \(app.dbcName(.map, c["map"]?.int ?? 0) ?? "")")
                    .foregroundStyle(Wow.cream)
                HStack(spacing: 14) {
                    SellPrice(copper: c["money"]?.int ?? 0, label: "Money:")
                    Text("Played \((c["totaltime"]?.int ?? 0) / 3600) h").foregroundStyle(Wow.muted)
                    Text("\(mail) mail\(mail == 1 ? "" : "s")").foregroundStyle(Wow.muted)
                    Text(String(format: "at %.0f, %.0f, %.0f", c["position_x"]?.double ?? 0, c["position_y"]?.double ?? 0, c["position_z"]?.double ?? 0))
                        .font(.caption.monospaced()).foregroundStyle(Wow.muted)
                }
                .font(.callout)
            }
            Spacer()
        }
    }

    private var actions: some View {
        FlowLayout(spacing: 8) {
            if let h = home {
                Button { Task { _ = try? await GameConsole.teleport(app: app, character: name, map: h.map, x: h.x, y: h.y, z: h.z, o: 0); app.show(.success, "\(name) sent home") } }
                    label: { Label("Teleport Home", systemImage: "house.fill") }
                    .help("To their hearthstone location — fixes stuck characters (works offline too)")
            }
            Button { Task { _ = await console(app, "revive \(name)") } } label: { Label("Revive", systemImage: "cross.fill") }
            Button { pickItem = true } label: { Label("Mail an Item…", systemImage: "envelope.fill") }
            HStack(spacing: 4) {
                Stepper("\(gold) g", value: $gold, in: 1...100_000).fixedSize()
                Button("Mail Gold") { Task { _ = await console(app, "send money \(name) \"AzerothCore Builder\" \"From the game masters\" \(gold * 10000)", done: "\(gold) gold mailed") } }
            }
            Button { Task { _ = await console(app, "character rename \(name)", done: "\(name) is asked to rename at next login") } } label: { Label("Rename at Login", systemImage: "pencil") }
            Button { Task { _ = await console(app, "reset talents \(name)") } } label: { Label("Reset Talents", systemImage: "arrow.counterclockwise") }
            Button { Task { _ = await console(app, "kick \(name)") } } label: { Label("Kick", systemImage: "door.left.hand.open") }
        }
        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
        .disabled(app.soap == nil)
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            c()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.25)))
    }

    private func load() async {
        guard let db = app.db else { return }
        let chars = SQL.ident(app.activeProfile.charactersDatabase)
        func rows(_ sql: String) async -> SQLResult? { try? await db.query(sql) }
        if let r = await rows("SELECT * FROM \(chars).`characters` WHERE `guid` = \(guid)"), let row = r.rows.first {
            c = Dictionary(uniqueKeysWithValues: zip(r.columns.map(\.name), row))
        }
        if let r = await rows("""
            SELECT ci.`slot`, ci.`bag`, ii.`itemEntry`, ii.`count`, ci.`item` FROM \(chars).`character_inventory` ci
            JOIN \(chars).`item_instance` ii ON ii.`guid` = ci.`item` WHERE ci.`guid` = \(guid)
            """) {
            items = r.rows.map { ($0[0].int ?? 0, $0[1].int ?? 0, $0[2].int ?? 0, $0[3].int ?? 1) }
            // Equipped bags (slots 19–22) hold more items: their item GUID is the `bag` of those
            var b: [Int64: Int64] = [:]
            for row in r.rows where (row[1].int ?? 0) == 0 && (19...22).contains(row[0].int ?? -1) { b[row[4].int ?? 0] = row[0].int ?? 0 }
            bagSlots = b
        }
        quests = (await rows("SELECT `quest`, `status` FROM \(chars).`character_queststatus` WHERE `guid` = \(guid) AND `status` IN (1, 3)")?.rows ?? [])
            .map { ($0[0].int ?? 0, $0[1].int ?? 0) }
        rewarded = await rows("SELECT COUNT(*) FROM \(chars).`character_queststatus_rewarded` WHERE `guid` = \(guid)")?.rows.first?[0].int ?? 0
        mail = await rows("SELECT COUNT(*) FROM \(chars).`mail` WHERE `receiver` = \(guid)")?.rows.first?[0].int ?? 0
        if let h = await rows("SELECT `mapId`, `posX`, `posY`, `posZ` FROM \(chars).`character_homebind` WHERE `guid` = \(guid)")?.rows.first {
            home = (h[0].int ?? 0, h[1].double ?? 0, h[2].double ?? 0, h[3].double ?? 0)
        }
    }
}

/// An item icon with its stack count and tooltip.
struct ItemCountIcon: View {
    @Environment(AppModel.self) private var app
    let item: Int64
    let count: Int64
    var body: some View {
        let info = app.names.item(item)
        ItemIconView(displayID: info?.displayID ?? 0, quality: info?.quality ?? 1, size: 36)
            .overlay(alignment: .bottomTrailing) {
                if count > 1 { Text("\(count)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).shadow(color: .black, radius: 1).padding(2) }
            }
            .entityTooltip(.item, item)
            .onTapGesture { app.open(.item, id: item) }
    }
}
