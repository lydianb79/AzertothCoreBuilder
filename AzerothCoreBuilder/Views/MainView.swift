import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            List(selection: Binding(get: { app.section }, set: { if let s = $0 { app.section = s } })) {
                Section {
                    row(.overview)
                }
                Section {
                    ForEach(EntityKind.allCases) { row(.entity($0)) }
                    row(.itemSets)
                    row(.mounts)
                    row(.achievements)
                    row(.factions)
                    row(.sounds)
                } header: { sectionHeader("Content") }
                Section {
                    row(.spells)
                    row(.talents)
                    row(.skills)
                    row(.races)
                } header: { sectionHeader("Spells & Skills") }
                Section {
                    row(.teleports)
                    row(.paths)
                    row(.areaTriggers)
                    row(.instances)
                    row(.events)
                    row(.flightPaths)
                    row(.questPlanner)
                } header: { sectionHeader("World") }
                Section {
                    row(.liveServer)
                    row(.characters)
                    row(.serverLog)
                } header: { sectionHeader("Server") }
                Section {
                    row(.textSearch)
                    row(.project)
                    row(.console)
                    row(.server)
                    row(.changes)
                    row(.conditions)
                    row(.stockDiff)
                    row(.worldCheck)
                    row(.backups)
                    row(.module)
                    row(.clientPatch)
                } header: { sectionHeader("Tools") }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(WowBackground())
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom) { connectionFooter }
        } detail: {
            detail
                .background(WowBackground())
        }
        .sheet(isPresented: $app.showQuickSearch) { QuickSearchView() }
    }

    private func sectionHeader(_ t: String) -> some View {
        Text(t.uppercased()).font(Wow.font(10.5)).tracking(1.2).foregroundStyle(Wow.goldDim)
    }

    private func row(_ item: SidebarItem) -> some View {
        Label {
            HStack {
                Text(item.title).font(Wow.font(13)).foregroundStyle(app.section == item ? Wow.gold : Wow.cream)
                Spacer()
                if item == .changes, !app.journal.entries.isEmpty {
                    Text("\(app.journal.entries.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                if item == .clientPatch, app.clientPatch.hasUnbuiltChanges {
                    Circle().fill(.orange).frame(width: 7, height: 7).help("The patch has changes that aren't built yet")
                }
            }
        } icon: {
            IconTile(symbol: item.icon, color: item.tint, size: 22)
        }
        .tag(item)
    }

    private var connectionFooter: some View {
        HStack(spacing: 8) {
            Circle().fill(.green).frame(width: 8, height: 8)
                .shadow(color: .green.opacity(0.6), radius: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.activeProfile.name).font(.caption.weight(.semibold)).lineLimit(1)
                Text("\(app.activeProfile.worldDatabase) · MySQL \(app.serverVersion)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button {
                Task { await app.disconnect() }
            } label: { Image(systemName: "eject.fill") }
            .buttonStyle(.borderless)
            .help("Disconnect")
        }
        .padding(10)
        .background(.black.opacity(0.35))
        .overlay(alignment: .top) { Rectangle().fill(Wow.goldDark).frame(height: 1) }
    }

    @ViewBuilder
    private var detail: some View {
        switch app.section {
        case .overview: DashboardView()
        case .entity(let k): EntityWorkspace(kind: k).id(k)
        case .teleports: LocationsView()
        case .paths: PathsView()
        case .console: SQLConsoleView()
        case .server: ServerConsoleView()
        case .changes: ChangeLogView()
        case .module: ModuleExportView()
        case .stockDiff: StockDiffView()
        case .worldCheck: HealthCheckView()
        case .backups: BackupView()
        case .spells: SpellsView()
        case .talents: TalentsView()
        case .skills: SkillsView()
        case .conditions: ConditionsView()
        case .clientPatch: ClientPatchView()
        case .races: RacesClassesView()
        case .itemSets: ItemSetsView()
        case .textSearch: TextSearchView()
        case .liveServer: LiveServerView()
        case .characters: CharactersView()
        case .events: EventsView()
        case .areaTriggers: AreaTriggersView()
        case .instances: InstancesView()
        case .mounts: MountsView()
        case .achievements: AchievementsView()
        case .project: ProjectView()
        case .serverLog: ServerLogView()
        case .flightPaths: FlightPathsView()
        case .factions: FactionsView()
        case .sounds: SoundsView()
        case .questPlanner: QuestPlannerView()
        }
    }
}

// MARK: - Dashboard

struct DashboardView: View {
    @Environment(AppModel.self) private var app
    @State private var counts: [EntityKind: (Int64, Int64)] = [:]
    @State private var recent: [EntityKind: [(Int64, String)]] = [:]
    @State private var soapStatus: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
                    ForEach(EntityKind.allCases) { k in statCard(k) }
                }

                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Your Latest Custom Content", systemImage: "sparkles").wowHeadline()
                        ForEach(EntityKind.allCases) { k in
                            ForEach(recent[k] ?? [], id: \.0) { id, name in
                                Button { app.open(k, id: id) } label: {
                                    HStack {
                                        IconTile(symbol: k.icon, color: k.tint, size: 18)
                                        Text(name.isEmpty ? "Unnamed" : name).lineLimit(1)
                                        Spacer()
                                        Text(verbatim: "#\(id)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                        if recent.values.allSatisfy(\.isEmpty) {
                            Text("Nothing custom yet. Create your first creature with ⌘N in the Creatures section.")
                                .foregroundStyle(.secondary).font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()

                    VStack(alignment: .leading, spacing: 12) {
                        Label("Setup Checklist", systemImage: "checklist").wowHeadline()
                        check(true, "Database connected", "MySQL \(app.serverVersion)")
                        check(!app.dbc.isEmpty, "Client DBC files", app.dbc.isEmpty ? "Add in Settings for spell, zone and faction names" : "\(app.dbc.spells.count.formatted()) spells, \(app.dbc.areas.count.formatted()) areas")
                        check(app.soap != nil, "SOAP live reload", app.soap == nil ? "Optional — reload templates without restarting" : (soapStatus ?? "Configured"))
                        check(!app.journal.entries.isEmpty, "Change log", "\(app.journal.entries.count) recorded change(s)")
                        HStack {
                            SettingsLink { Text("Open Settings…") }
                            Spacer()
                        }
                    }
                    .frame(width: 340, alignment: .leading)
                    .card()
                }
            }
            .padding(28)
        }
        .navigationTitle("Overview")
        .task { await load() }
    }

    private var hero: some View {
        let assets = WowAssets.shared
        return ZStack(alignment: .bottomLeading) {
            if let b = assets.banner {
                Image(nsImage: b).resizable().aspectRatio(contentMode: .fill)
                    .frame(height: 190).frame(maxWidth: .infinity).clipped()
            } else {
                LinearGradient(colors: [Color(red: 0.1, green: 0.16, blue: 0.24), Wow.bg], startPoint: .top, endPoint: .bottom).frame(height: 190)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("AzerothCore Builder").font(Wow.display(38)).foregroundStyle(Wow.gold)
                        .shadow(color: .black, radius: 3, y: 2)
                    Text("Connected to \(app.activeProfile.worldDatabase) on \(app.activeProfile.host):\(String(app.activeProfile.port))")
                        .font(Wow.font(13)).foregroundStyle(Wow.cream)
                }
                Spacer()
                if let logo = assets.logo {
                    Image(nsImage: logo).resizable().aspectRatio(contentMode: .fit).frame(height: 110)
                        .shadow(color: .black.opacity(0.8), radius: 6)
                }
            }
            .padding(20)
        }
        .frame(height: 190)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(LinearGradient(colors: [Wow.goldSoft, Wow.goldDark], startPoint: .top, endPoint: .bottom), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.6), radius: 6, y: 3)
    }

    private func statCard(_ k: EntityKind) -> some View {
        Button { app.section = .entity(k) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    IconTile(symbol: k.icon, color: k.tint, size: 40)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                Text(k.title).wowHeadline(16)
                if let c = counts[k] {
                    HStack(alignment: .firstTextBaseline) {
                        Text(c.0.formatted()).font(Wow.font(26)).foregroundStyle(Wow.cream).monospacedDigit()
                        Spacer()
                        Text("\(c.1.formatted()) custom").font(.callout).foregroundStyle(c.1 > 0 ? Wow.gold : .secondary)
                    }
                } else {
                    ProgressView().controlSize(.small).frame(height: 32)
                }
            }
            .card()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func check(_ ok: Bool, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(ok ? .green : .secondary).font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        guard let db = app.db else { return }
        for k in EntityKind.allCases {
            let def = k.definition
            let total = (try? await db.count(def.table)) ?? 0
            let custom = (try? await db.count(def.table, where: Prefs.customCondition(k, column: SQL.ident(def.primaryKey)))) ?? 0
            counts[k] = (total, custom)
            if custom > 0, let r = try? await db.query("SELECT \(SQL.ident(def.primaryKey)), \(SQL.ident(def.nameColumn)) FROM \(SQL.ident(def.table)) WHERE \(Prefs.customCondition(k, column: SQL.ident(def.primaryKey))) ORDER BY \(SQL.ident(def.primaryKey)) DESC LIMIT 4") {
                recent[k] = r.rows.map { ($0[0].int ?? 0, $0[1].string) }
            }
        }
        if let soap = app.soap {
            do {
                let info = try await soap.execute("server info")
                soapStatus = info.components(separatedBy: "\n").first ?? "Online"
            } catch {
                soapStatus = "Not reachable: \(error.localizedDescription)"
            }
        }
    }
}
