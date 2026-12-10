import SwiftUI

/// Game events and holidays: when they run, which spawns and quests they switch on, and new events.
struct EventsView: View {
    @Environment(AppModel.self) private var app
    struct Event: Identifiable, Equatable {
        var id: Int64
        var description: String
        var start: Date?, end: Date?
        var occurence: Int64, length: Int64   // minutes
        var holiday: Int64, announce: Int64, worldEvent: Int64
        var creatures: Int64 = 0, objects: Int64 = 0, quests: Int64 = 0

        /// Occurrences overlapping a time window
        func occurrences(from a: Date, to b: Date) -> [(Date, Date)] {
            guard let start, occurence > 0, length > 0 else { return [] }
            var out: [(Date, Date)] = []
            let period = Double(occurence) * 60, dur = Double(length) * 60
            var k = max(0, floor((a.timeIntervalSince(start) - dur) / period))
            while out.count < 60 {
                let s = start.addingTimeInterval(k * period)
                if s > b || (end.map { s > $0 } ?? false) { break }
                if s.addingTimeInterval(dur) > a { out.append((s, s.addingTimeInterval(dur))) }
                k += 1
            }
            return out
        }
        var isRunning: Bool { occurrences(from: Date(), to: Date()).contains { $0.0 <= Date() && $0.1 > Date() } }
    }

    @State private var events: [Event] = []
    @State private var selected: Int64?
    @State private var query = ""
    var initial: Int64? = nil
    static let df: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; f.timeZone = .current; return f }()

    var body: some View {
        SplitPane(.leading, key: "events.list", defaultWidth: 330, minWidth: 260, maxWidth: 480) {
            VStack(spacing: 0) {
                calendar.padding(14)
                Divider()
                if let id = selected, let e = events.first(where: { $0.id == id }) {
                    EventDetail(event: e) { await load() }.id(id)
                } else {
                    ContentUnavailableView("Choose an event", systemImage: "calendar",
                                           description: Text("Events switch spawns, quests and vendor items on (or off) while they run — holidays, fairs, invasions."))
                }
            }
        } side: {
            VStack(spacing: 8) {
                HStack {
                    Text("Events").font(Wow.font(18)).foregroundStyle(Wow.gold)
                    Spacer()
                    Button { Task { await newEvent() } } label: { Label("New", systemImage: "plus") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                }
                TextField("Search events", text: $query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(events.filter { query.isEmpty || $0.description.localizedCaseInsensitiveContains(query) || String($0.id) == query }) { e in
                            Button { selected = e.id } label: {
                                HStack {
                                    Circle().fill(e.isRunning ? Color.green : .clear).frame(width: 7, height: 7)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(e.description.isEmpty ? "Event \(e.id)" : e.description).foregroundStyle(selected == e.id ? Wow.gold : Wow.cream).lineLimit(1)
                                        Text("#\(e.id) · \(e.creatures + e.objects) spawns · \(e.quests) quests").font(.caption).foregroundStyle(Wow.muted)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 3).padding(.horizontal, 6)
                                .background(RoundedRectangle(cornerRadius: 4).fill(selected == e.id ? Wow.red.opacity(0.35) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(10)
        }
        .task { await load(); if selected == nil { selected = initial } }
    }

    /// The next 90 days, one lane per event that has dates.
    private var calendar: some View {
        let from = Calendar.current.startOfDay(for: Date()), to = from.addingTimeInterval(90 * 86400)
        let lanes = events.compactMap { e -> (Event, [(Date, Date)])? in
            let o = e.occurrences(from: from, to: to)
            return o.isEmpty ? nil : (e, o)
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text("NEXT 90 DAYS").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            if lanes.isEmpty { Text("No dated events in this time. Holidays without dates follow the client's holiday calendar.").font(.caption).foregroundStyle(Wow.muted) }
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(lanes, id: \.0.id) { e, occ in
                        HStack(spacing: 6) {
                            Text(e.description).font(.caption).foregroundStyle(selected == e.id ? Wow.gold : Wow.cream).frame(width: 190, alignment: .leading).lineLimit(1)
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(Color.white.opacity(0.04))
                                    ForEach(Array(occ.enumerated()), id: \.offset) { _, o in
                                        let x0 = max(0, o.0.timeIntervalSince(from) / to.timeIntervalSince(from)), x1 = min(1, o.1.timeIntervalSince(from) / to.timeIntervalSince(from))
                                        RoundedRectangle(cornerRadius: 2).fill(Wow.goldSoft.opacity(0.8))
                                            .frame(width: max(2, g.size.width * (x1 - x0)), height: 10).offset(x: g.size.width * x0)
                                    }
                                }
                            }
                            .frame(height: 12)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { selected = e.id }
                    }
                }
            }
            .frame(maxHeight: 180)
            HStack {
                Text("").frame(width: 190)
                ForEach(0..<4) { m in
                    Text(Calendar.current.date(byAdding: .day, value: m * 30, to: from)!.formatted(.dateTime.month(.abbreviated).day()))
                        .font(.caption2).foregroundStyle(Wow.muted).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    func load() async {
        guard let db = app.db else { return }
        let r = try? await db.query("""
            SELECT e.`eventEntry`, e.`description`, e.`start_time`, e.`end_time`, e.`occurence`, e.`length`, e.`holiday`, e.`announce`, e.`world_event`,
              (SELECT COUNT(*) FROM `game_event_creature` c WHERE ABS(c.`eventEntry`) = e.`eventEntry`),
              (SELECT COUNT(*) FROM `game_event_gameobject` g WHERE ABS(g.`eventEntry`) = e.`eventEntry`),
              (SELECT COUNT(*) FROM `game_event_seasonal_questrelation` q WHERE q.`eventEntry` = e.`eventEntry`)
            FROM `game_event` e ORDER BY e.`eventEntry`
            """)
        events = (r?.rows ?? []).map { row in
            Event(id: row[0].int ?? 0, description: row[1].string,
                  start: row[2].isNull ? nil : Self.df.date(from: row[2].string), end: row[3].isNull ? nil : Self.df.date(from: row[3].string),
                  occurence: row[4].int ?? 0, length: row[5].int ?? 0, holiday: row[6].int ?? 0, announce: row[7].int ?? 0, worldEvent: row[8].int ?? 0,
                  creatures: row[9].int ?? 0, objects: row[10].int ?? 0, quests: row[11].int ?? 0)
        }
    }

    private func newEvent() async {
        guard let db = app.db else { return }
        let next = (events.map(\.id).max() ?? 0) + 1
        guard next <= 255 else { app.show(.error, "game_event is full (event IDs only go up to 255)"); return }
        let start = Self.df.string(from: Calendar.current.startOfDay(for: Date().addingTimeInterval(86400)))
        let sql = "INSERT INTO `game_event` (`eventEntry`, `start_time`, `end_time`, `occurence`, `length`, `holiday`, `holidayStage`, `description`, `world_event`, `announce`) VALUES (\(next), '\(start)', '2030-12-31 00:00:00', 10080, 2880, 0, 0, 'New event', 0, 2);"
        do {
            try await db.transaction([sql])
            app.journal.add(ChangeEntry(title: "New game event \(next)", sql: sql, database: db.worldName))
            await load()
            selected = next
        } catch { app.show(.error, error.localizedDescription) }
    }
}

private struct EventDetail: View {
    @Environment(AppModel.self) private var app
    @State var event: EventsView.Event
    let reload: () async -> Void
    @State private var original: EventsView.Event?
    @State private var spawns: [(kind: EntityKind, entry: Int64, name: String, count: Int64, removed: Bool)] = []
    @State private var quests: KeyedTablesModel?
    @State private var addKind: EntityKind?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    TextField("Name", text: $event.description).font(Wow.font(20)).textFieldStyle(.plain).foregroundStyle(Wow.gold)
                    if event.isRunning { Badge(text: "RUNNING", color: .green) }
                    Spacer()
                    Button("Start Now") { Task { _ = try? await app.soap?.execute("event start \(event.id)"); app.show(.success, "Event started") } }
                    Button("Stop") { Task { _ = try? await app.soap?.execute("event stop \(event.id)"); app.show(.success, "Event stopped") } }
                    if event != original { Button("Save") { Task { await save() } }.buttonStyle(WowButtonStyle()) }
                }
                .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                schedule
                spawnSection
                if let quests { KeyedTablesEditor(model: quests) }
            }
            .padding(16)
        }
        .task { original = event; await load() }
        .sheet(item: Binding(get: { addKind.map(KindBox.init) }, set: { addKind = $0?.kind })) { k in
            EntityPickerSheet(kind: k.kind) { id in Task { await addSpawns(k.kind, id) } }
        }
    }

    private struct KindBox: Identifiable { let kind: EntityKind; var id: String { kind.rawValue } }

    private var schedule: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SCHEDULE").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            if event.start == nil {
                HStack {
                    Text(event.holiday > 0 ? "Dates come from the client's holiday calendar (holiday \(event.holiday))." : "No dates — the event only runs when started by hand or by a script.")
                        .foregroundStyle(Wow.muted)
                    Button("Give It Dates") { event.start = Date(); event.end = Calendar.current.date(byAdding: .year, value: 5, to: Date()) }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                }
            } else {
                HStack(spacing: 14) {
                    DatePicker("First start", selection: Binding(get: { event.start ?? Date() }, set: { event.start = $0 }))
                    DatePicker("Ends", selection: Binding(get: { event.end ?? Date() }, set: { event.end = $0 }))
                }
                .fixedSize()
            }
            HStack(spacing: 14) {
                durationField("Repeats every", $event.occurence)
                durationField("Lasts", $event.length)
                Picker("Announce", selection: $event.announce) { Text("No").tag(Int64(0)); Text("Yes").tag(Int64(1)); Text("Server default").tag(Int64(2)) }.fixedSize()
            }
        }
    }

    private func durationField(_ label: String, _ minutes: Binding<Int64>) -> some View {
        let days = Binding<Double>(get: { Double(minutes.wrappedValue) / 1440 }, set: { minutes.wrappedValue = Int64(($0 * 1440).rounded()) })
        return HStack(spacing: 4) {
            Text(label).foregroundStyle(Wow.muted)
            TextField("", value: days, format: .number.precision(.fractionLength(0...2))).textFieldStyle(.roundedBorder).frame(width: 70)
            Text("days").foregroundStyle(Wow.muted)
        }
    }

    private var spawnSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("SPAWNS DURING THE EVENT").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                Spacer()
                Button("Add Creature Spawns…") { addKind = .creature }
                Button("Add Object Spawns…") { addKind = .gameObject }
            }
            .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
            if spawns.isEmpty { Text("None. Add a creature or object: all its spawns then only appear while the event runs.").font(.callout).foregroundStyle(Wow.muted) }
            ForEach(Array(spawns.enumerated()), id: \.offset) { _, s in
                HStack {
                    EntityLink(kind: s.kind, id: s.entry, name: s.name)
                    Text("× \(s.count)").foregroundStyle(Wow.muted)
                    if s.removed { Badge(text: "HIDDEN DURING EVENT", color: .orange) }
                    Spacer()
                    Button(role: .destructive) { Task { await removeSpawns(s.kind, s.entry, removed: s.removed) } } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
                .padding(4).background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.2)))
            }
        }
    }

    private func load() async {
        guard let db = app.db else { return }
        let ce = SQL.ident(await db.spawnEntryColumn("creature"))
        var out: [(EntityKind, Int64, String, Int64, Bool)] = []
        for r in (try? await db.query("""
            SELECT t.`entry`, t.`name`, COUNT(*), e.`eventEntry` < 0 FROM `game_event_creature` e JOIN `creature` c ON c.`guid` = e.`guid`
            JOIN `creature_template` t ON t.`entry` = c.\(ce) WHERE ABS(e.`eventEntry`) = \(event.id) GROUP BY t.`entry`, t.`name`, e.`eventEntry` < 0 ORDER BY 3 DESC
            """))?.rows ?? [] { out.append((.creature, r[0].int ?? 0, r[1].string, r[2].int ?? 0, (r[3].int ?? 0) != 0)) }
        for r in (try? await db.query("""
            SELECT t.`entry`, t.`name`, COUNT(*), e.`eventEntry` < 0 FROM `game_event_gameobject` e JOIN `gameobject` g ON g.`guid` = e.`guid`
            JOIN `gameobject_template` t ON t.`entry` = g.`id` WHERE ABS(e.`eventEntry`) = \(event.id) GROUP BY t.`entry`, t.`name`, e.`eventEntry` < 0 ORDER BY 3 DESC
            """))?.rows ?? [] { out.append((.gameObject, r[0].int ?? 0, r[1].string, r[2].int ?? 0, (r[3].int ?? 0) != 0)) }
        spawns = out.map { ($0.0, $0.1, $0.2, $0.3, $0.4) }
        let m = KeyedTablesModel(specs: [KeyedTableSpec(table: "game_event_seasonal_questrelation", key: "eventEntry", title: "Quests",
                                                        help: "Quests that can only be taken while the event runs.", kinds: ["questid": .reference(.quest)])],
                                 key: event.id, label: "event \(event.description)")
        await m.load(db)
        quests = m
    }

    private func save() async {
        guard let db = app.db else { return }
        func ts(_ d: Date?) -> String { d.map { "'\(EventsView.df.string(from: $0))'" } ?? "NULL" }
        let sql = "UPDATE `game_event` SET `description` = \(SQLValue.text(event.description).sqlLiteral), `start_time` = \(ts(event.start)), `end_time` = \(ts(event.end)), `occurence` = \(event.occurence), `length` = \(event.length), `announce` = \(event.announce) WHERE `eventEntry` = \(event.id);"
        do {
            try await db.transaction([sql])
            app.journal.add(ChangeEntry(title: "Game event \(event.description) (\(event.id))", sql: sql, database: db.worldName))
            original = event
            await reload()
            app.show(.success, "Saved — applies after a server restart (or .reload game_event)")
        } catch { app.show(.error, error.localizedDescription) }
    }

    private func addSpawns(_ kind: EntityKind, _ entry: Int64) async {
        guard entry > 0, let db = app.db else { return }
        let (table, link, col) = kind == .creature ? ("creature", "game_event_creature", await db.spawnEntryColumn("creature")) : ("gameobject", "game_event_gameobject", "id")
        let sql = "INSERT IGNORE INTO `\(link)` (`eventEntry`, `guid`) SELECT \(event.id), `guid` FROM `\(table)` WHERE \(SQL.ident(col)) = \(entry);"
        do {
            try await db.transaction([sql], captureUndo: false)
            app.journal.add(ChangeEntry(title: "Spawns of \(kind.singular.lowercased()) \(entry) added to event \(event.description)", sql: sql, database: db.worldName,
                                        undo: ["DELETE e FROM `\(link)` e JOIN `\(table)` s ON s.`guid` = e.`guid` WHERE e.`eventEntry` = \(event.id) AND s.\(SQL.ident(col)) = \(entry);"]))
            await load()
        } catch { app.show(.error, error.localizedDescription) }
    }

    private func removeSpawns(_ kind: EntityKind, _ entry: Int64, removed: Bool) async {
        guard let db = app.db else { return }
        let (table, link, col) = kind == .creature ? ("creature", "game_event_creature", await db.spawnEntryColumn("creature")) : ("gameobject", "game_event_gameobject", "id")
        let ev = removed ? -event.id : event.id
        let sql = "DELETE e FROM `\(link)` e JOIN `\(table)` s ON s.`guid` = e.`guid` WHERE e.`eventEntry` = \(ev) AND s.\(SQL.ident(col)) = \(entry);"
        do {
            try await db.transaction([sql], captureUndo: false)
            app.journal.add(ChangeEntry(title: "Spawns of \(kind.singular.lowercased()) \(entry) removed from event \(event.description)", sql: sql, database: db.worldName,
                                        undo: ["INSERT IGNORE INTO `\(link)` (`eventEntry`, `guid`) SELECT \(ev), `guid` FROM `\(table)` WHERE \(SQL.ident(col)) = \(entry);"]))
            await load()
        } catch { app.show(.error, error.localizedDescription) }
    }
}
