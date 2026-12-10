import SwiftUI
import AppKit

enum SidebarItem: Hashable, Identifiable {
    case overview
    case entity(EntityKind)
    case teleports
    case paths
    case console
    case server
    case changes
    case module
    case stockDiff
    case worldCheck
    case backups
    case spells
    case talents
    case skills
    case conditions
    case clientPatch
    case races
    case itemSets
    case textSearch
    case liveServer
    case characters
    case events
    case areaTriggers
    case instances
    case mounts
    case achievements
    case project
    case serverLog
    case flightPaths
    case factions
    case sounds
    case questPlanner
    var id: Self { self }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .entity(let k): return k.title
        case .teleports: return "Locations"
        case .paths: return "Paths"
        case .console: return "SQL Console"
        case .server: return "Server Console"
        case .changes: return "Change Log"
        case .module: return "Module Export"
        case .stockDiff: return "Stock Diff"
        case .worldCheck: return "World Check"
        case .backups: return "Backups"
        case .spells: return "Spells"
        case .talents: return "Talents"
        case .skills: return "Skills & Professions"
        case .conditions: return "Conditions"
        case .clientPatch: return "Client Patch"
        case .races: return "Races & Classes"
        case .itemSets: return "Item Sets"
        case .textSearch: return "Text Search"
        case .liveServer: return "Live Server"
        case .characters: return "Characters"
        case .events: return "Events & Holidays"
        case .areaTriggers: return "Area Triggers"
        case .instances: return "Dungeons & Raids"
        case .mounts: return "Mounts & Pets"
        case .achievements: return "Achievements"
        case .project: return "Project"
        case .serverLog: return "Server Log"
        case .flightPaths: return "Flight Paths"
        case .factions: return "Factions"
        case .sounds: return "Sounds"
        case .questPlanner: return "Questline Planner"
        }
    }
    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2.fill"
        case .entity(let k): return k.icon
        case .teleports: return "mappin.and.ellipse"
        case .paths: return "point.topleft.down.to.point.bottomright.curvepath.fill"
        case .console: return "terminal.fill"
        case .server: return "server.rack"
        case .changes: return "clock.arrow.circlepath"
        case .module: return "shippingbox.fill"
        case .stockDiff: return "arrow.triangle.branch"
        case .worldCheck: return "stethoscope"
        case .backups: return "externaldrive.fill"
        case .spells: return "wand.and.stars"
        case .talents: return "point.3.connected.trianglepath.dotted"
        case .skills: return "hammer.circle.fill"
        case .conditions: return "checklist"
        case .clientPatch: return "paintbrush.pointed.fill"
        case .races: return "person.3.fill"
        case .itemSets: return "square.stack.3d.up.fill"
        case .textSearch: return "text.magnifyingglass"
        case .liveServer: return "dot.radiowaves.left.and.right"
        case .characters: return "person.crop.circle.fill"
        case .events: return "calendar"
        case .areaTriggers: return "circle.dashed.inset.filled"
        case .instances: return "building.columns.fill"
        case .mounts: return "hare.fill"
        case .achievements: return "trophy.fill"
        case .project: return "folder.fill.badge.gearshape"
        case .serverLog: return "doc.text.magnifyingglass"
        case .flightPaths: return "bird.fill"
        case .factions: return "flag.2.crossed.fill"
        case .sounds: return "speaker.wave.2.fill"
        case .questPlanner: return "map.fill"
        }
    }
    var tint: Color {
        switch self {
        case .overview: return .blue
        case .entity(let k): return k.tint
        case .teleports: return .green
        case .paths: return .mint
        case .console: return .gray
        case .server: return .indigo
        case .changes: return .pink
        case .module: return .brown
        case .stockDiff: return .orange
        case .worldCheck: return .green
        case .backups: return .blue
        case .spells: return .purple
        case .talents: return .orange
        case .skills: return .brown
        case .conditions: return .teal
        case .clientPatch: return .pink
        case .races: return .indigo
        case .itemSets: return .purple
        case .textSearch: return .gray
        case .liveServer: return .green
        case .characters: return .blue
        case .events: return .orange
        case .areaTriggers: return .cyan
        case .instances: return .red
        case .mounts: return .brown
        case .achievements: return .yellow
        case .project: return .teal
        case .serverLog: return .red
        case .flightPaths: return .cyan
        case .factions: return .indigo
        case .sounds: return .purple
        case .questPlanner: return .yellow
        }
    }
}

enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected(String)
    case failed(String)
}

struct Toast: Identifiable, Equatable {
    enum Style { case success, info, error }
    let id = UUID()
    let style: Style
    let message: String
}

/// User preferences (UserDefaults-backed).
enum Prefs {
    static func customStart(_ kind: EntityKind) -> Int64 {
        let v = UserDefaults.standard.object(forKey: "customStart.\(kind.rawValue)") as? Int
        return Int64(v ?? defaultCustomStart(kind))
    }
    /// Defaults chosen above the highest stock IDs in current AzerothCore data
    /// (creatures have a few stock entries up to ~183k, game objects up to ~401k).
    static func defaultCustomStart(_ kind: EntityKind) -> Int {
        switch kind {
        case .creature: return 200_000
        case .item: return 100_000
        case .quest: return 100_000
        case .gameObject: return 500_000
        }
    }
    static func setCustomStart(_ kind: EntityKind, _ v: Int64) {
        UserDefaults.standard.set(Int(v), forKey: "customStart.\(kind.rawValue)")
    }
    /// Stock AzerothCore records that sit above the default custom starts (as of master, Dec 2026).
    static let stockOutliers: [EntityKind: Set<Int64>] = [.creature: [3_460_602, 3_460_603]]

    static func isCustom(_ kind: EntityKind, _ id: Int64) -> Bool {
        id >= customStart(kind) && !(stockOutliers[kind]?.contains(id) ?? false)
    }

    /// SQL condition matching custom records of `kind` (column = primary key).
    static func customCondition(_ kind: EntityKind, column: String) -> String {
        var c = "\(column) >= \(customStart(kind))"
        if let s = stockOutliers[kind], !s.isEmpty { c += " AND \(column) NOT IN (\(s.sorted().map(String.init).joined(separator: ",")))" }
        return c
    }

    static var autoReload: Bool {
        get { UserDefaults.standard.object(forKey: "autoReload") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoReload") }
    }
}

@MainActor
@Observable
final class AppModel {
    // Connection
    var profiles: [ConnectionProfile] = []
    var activeProfile = ConnectionProfile()
    var state: ConnectionState = .disconnected
    private(set) var db: WorldDatabase?
    private(set) var serverVersion = ""

    // Navigation
    var section: SidebarItem = .overview
    var selection: [EntityKind: Int64] = [:]
    /// Incremented to ask lists to reload (after save/delete).
    var listRevision = 0
    /// The record editor in front (receives Undo / Redo)
    @ObservationIgnored weak var activeEditor: RecordEditorModel?
    /// ⌘K quick search sheet
    var showQuickSearch = false

    // Data
    let journal = ChangeJournal()
    let names = NameCache()
    /// Creature / quest / game object tooltips
    let entityInfo = EntityInfoCache()
    /// Custom icons and item looks for players' clients
    let clientPatch = ClientPatch()
    var dbc = DBCStore()
    var dbcFolderPath: String?
    /// WoW 3.3.5a client (MPQ archives): minimap tiles, icons and DBC names.
    var clientFolderPath: String?
    private(set) var client: MPQChain?
    private(set) var minimap: MinimapStore?
    private(set) var models: ModelLibrary?
    /// Spells, skills and talents from the client (loaded on first use)
    private(set) var spellBook: SpellBook?
    private(set) var spellBookLoading = false
    /// Spell to show when the Spells page opens
    var spellFocus: Int64?
    /// Custom spell to open on the Spells page
    var customSpellFocus: Int?
    /// Character to open on the Characters page
    var characterFocus: String?
    /// Server-extracted .map files: ground heights.
    var mapsFolderPath: String?
    private(set) var terrain: TerrainStore?
    @ObservationIgnored private var folderDBC = DBCStore()
    @ObservationIgnored private var clientDBC = DBCStore()
    let tiles = TileCache()
    @ObservationIgnored lazy var stock = StockReference(app: self)
    let icons = IconCache()
    /// Which templates are spawned in which zone (for the zone filters), built on first use.
    let spawnZones = SpawnZones()
    var toast: Toast?

    /// The app's model, for views AppKit lays out without the SwiftUI environment (table cells).
    static weak var current: AppModel?

    init() {
        AppModel.current = self
        loadProfiles()
        restoreDBCFolder()
        restoreClientData()
    }

    var isConnected: Bool { if case .connected = state { return true } else { return false } }

    // MARK: Profiles

    private let profilesKey = "connectionProfiles"

    private func loadProfiles() {
        if let d = UserDefaults.standard.data(forKey: profilesKey),
           let p = try? JSONDecoder().decode([ConnectionProfile].self, from: d), !p.isEmpty {
            profiles = p
        } else {
            profiles = [ConnectionProfile()]
        }
        let lastID = UserDefaults.standard.string(forKey: "lastProfile")
        activeProfile = profiles.first { $0.id.uuidString == lastID } ?? profiles[0]
    }

    func saveProfile(_ p: ConnectionProfile) {
        if let i = profiles.firstIndex(where: { $0.id == p.id }) { profiles[i] = p } else { profiles.append(p) }
        if activeProfile.id == p.id { activeProfile = p }
        if let d = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(d, forKey: profilesKey) }
    }

    func deleteProfile(_ p: ConnectionProfile) {
        profiles.removeAll { $0.id == p.id }
        if profiles.isEmpty { profiles = [ConnectionProfile()] }
        if activeProfile.id == p.id { activeProfile = profiles[0] }
        if let d = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(d, forKey: profilesKey) }
    }

    // MARK: Connection

    func connect(_ profile: ConnectionProfile, password: String) async {
        state = .connecting
        spawnZones.reset()
        var profile = profile
        profile.password = password.isEmpty ? nil : password
        saveProfile(profile)
        activeProfile = profile
        UserDefaults.standard.set(profile.id.uuidString, forKey: "lastProfile")
        let conn = MySQLConnection(config: .init(host: profile.host, port: profile.port, user: profile.user,
                                                 password: password, database: profile.worldDatabase))
        do {
            try await conn.open()
            let world = WorldDatabase(connection: conn, worldName: profile.worldDatabase, charactersName: profile.charactersDatabase)
            guard try await world.schema("creature_template") != nil else {
                await conn.close()
                state = .failed("Connected, but \(profile.worldDatabase) does not look like an AzerothCore world database (no creature_template table).")
                return
            }
            db = world
            serverVersion = await conn.serverVersion
            names.database = world
            names.clear()
            entityInfo.clear()
            state = .connected(serverVersion)
            Task { await stock.refresh() }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func disconnect() async {
        if let db { await db.connection.close() }
        db = nil
        names.database = nil
        state = .disconnected
    }

    // MARK: SOAP

    var soap: SOAPClient? {
        guard activeProfile.soapEnabled, !activeProfile.soapUser.isEmpty else { return nil }
        return SOAPClient(host: activeProfile.soapHost, port: activeProfile.soapPort,
                          user: activeProfile.soapUser, password: activeProfile.soapPassword ?? "")
    }

    /// Runs reload commands after a save. Silently skipped when SOAP is not configured.
    func runReloads(_ commands: [String]) async {
        guard Prefs.autoReload, let soap, !commands.isEmpty else { return }
        var failures: [String] = []
        for c in Array(NSOrderedSet(array: commands)) as? [String] ?? commands {
            do { _ = try await soap.execute(c) } catch { failures.append("\(c): \(error.localizedDescription)") }
        }
        if failures.isEmpty {
            show(.success, "Saved and reloaded on the worldserver")
        } else {
            show(.error, "Saved, but reload failed — \(failures.first!)")
        }
    }

    // MARK: Navigation

    func open(_ kind: EntityKind, id: Int64) {
        section = .entity(kind)
        selection[kind] = id
    }

    func openSpell(_ id: Int64) {
        spellFocus = id
        section = .spells
    }

    /// Reads spells, skills and talents from the client once (a few seconds).
    func ensureSpellBook() async {
        guard spellBook == nil, !spellBookLoading, let chain = client else { return }
        spellBookLoading = true
        let book = await Task.detached(priority: .userInitiated) { SpellBook.load(chain: chain) }.value
        spellBook = book
        spellBookLoading = false
    }

    func show(_ style: Toast.Style, _ message: String) {
        withAnimation(.spring(duration: 0.35)) { toast = Toast(style: style, message: message) }
        let id = toast?.id
        Task {
            try? await Task.sleep(for: .seconds(style == .error ? 6 : 3))
            if toast?.id == id { withAnimation(.easeOut) { toast = nil } }
        }
    }

    // MARK: DBC

    func chooseDBCFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use Folder"
        panel.message = "Choose the folder that contains Spell.dbc, AreaTable.dbc, Map.dbc …"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let bm = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bm, forKey: "dbcBookmark")
        }
        loadDBC(from: url)
    }

    func clearDBCFolder() {
        UserDefaults.standard.removeObject(forKey: "dbcBookmark")
        dbc = DBCStore()
        dbcFolderPath = nil
    }

    private func restoreDBCFolder() {
        guard let bm = UserDefaults.standard.data(forKey: "dbcBookmark") else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: bm, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
            loadDBC(from: url)
        }
    }

    private func loadDBC(from url: URL) {
        dbcFolderPath = url.path
        Task.detached(priority: .userInitiated) {
            let ok = url.startAccessingSecurityScopedResource()
            let store = DBCStore.load(from: url)
            if ok { url.stopAccessingSecurityScopedResource() }
            await MainActor.run {
                self.folderDBC = store
                self.mergeDBC()
                if store.isEmpty { self.show(.error, "No DBC files found in \(url.lastPathComponent)") }
            }
        }
    }

    /// The DBC folder (matches the server) wins for names; the client fills in anything missing, plus icons.
    private func mergeDBC() {
        var d = folderDBC.isEmpty ? clientDBC : folderDBC
        if d.itemIcons.isEmpty { d.itemIcons = clientDBC.itemIcons }
        d.spellIconIDs = clientDBC.spellIconIDs
        d.spellIconPaths = clientDBC.spellIconPaths
        dbc = d
    }

    // MARK: Client data (MPQ) & server maps

    func chooseClientFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use Client"
        panel.message = "Choose your World of Warcraft 3.3.5a folder (the one containing Wow.exe and Data)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let bm = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bm, forKey: "clientBookmark")
        }
        loadClient(url)
    }

    func clearClientFolder() {
        UserDefaults.standard.removeObject(forKey: "clientBookmark")
        client = nil; minimap = nil; models = nil; clientFolderPath = nil
        clientDBC = DBCStore(); mergeDBC()
        tiles.reset(nil); icons.reset(nil)
    }

    func chooseMapsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use Folder"
        panel.message = "Choose the server's “maps” folder (files like 0004134.map)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let bm = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bm, forKey: "mapsBookmark")
        }
        loadMaps(url)
    }

    func clearMapsFolder() {
        UserDefaults.standard.removeObject(forKey: "mapsBookmark")
        terrain = nil; mapsFolderPath = nil
    }

    private func restoreClientData() {
        var stale = false
        if let bm = UserDefaults.standard.data(forKey: "clientBookmark"),
           let url = try? URL(resolvingBookmarkData: bm, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
            loadClient(url)
        }
        if let bm = UserDefaults.standard.data(forKey: "mapsBookmark"),
           let url = try? URL(resolvingBookmarkData: bm, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
            loadMaps(url)
        }
    }

    func loadClient(_ url: URL) {
        clientFolderPath = url.path
        Task.detached(priority: .userInitiated) {
            // Access stays open for the app's lifetime: the archives are memory-mapped.
            _ = url.startAccessingSecurityScopedResource()
            do {
                let chain = try MPQChain.open(url)
                // Fonts and art first: the connect window shows them
                await MainActor.run { WowAssets.shared.load(chain) }
                let mm = MinimapStore(chain: chain)
                let dbc = DBCStore.load(chain: chain)
                await MainActor.run {
                    self.client = chain
                    self.spellBook = nil
                    self.minimap = mm
                    self.models = ModelLibrary(chain: chain)
                    self.clientDBC = dbc
                    self.mergeDBC()
                    self.tiles.reset(mm)
                    self.icons.reset(chain)
                    WowAssets.shared.icons = self.icons
                }
            } catch {
                await MainActor.run { self.show(.error, "Client: \(error.localizedDescription)") }
            }
        }
    }

    func loadMaps(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        mapsFolderPath = url.path
        let store = TerrainStore(folder: url)
        terrain = store.fileCount > 0 ? store : nil
        if terrain == nil { show(.error, "No .map files in \(url.lastPathComponent)") }
    }

    /// Ground height if terrain data is available.
    func groundZ(map: Int64, x: Double, y: Double) -> Double? { terrain?.height(map: map, x: x, y: y) }

    func dbcName(_ lookup: DBCLookup, _ id: Int64) -> String? {
        switch lookup {
        case .spell: return dbc.spells[id]
        case .area: return dbc.areas[id]
        case .map: return dbc.maps[id] ?? GameEnums.mapEnum.name(for: id)
        case .factionTemplate: return dbc.factionTemplates[id] ?? GameEnums.commonFactions.name(for: id)
        }
    }
}

/// What an item tooltip shows (loaded together with item names).
struct ItemInfo: Sendable {
    var name = "", quality: Int64 = 1, displayID: Int64 = 0
    var itemClass: Int64 = 0, subclass: Int64 = 0, inventoryType: Int64 = 0
    var itemLevel: Int64 = 0, requiredLevel: Int64 = 0, bonding: Int64 = 0
    var armor: Int64 = 0, dmgMin: Double = 0, dmgMax: Double = 0, delay: Int64 = 0
    var durability: Int64 = 0, stackable: Int64 = 1, sellPrice: Int64 = 0, startQuest: Int64 = 0
    var buyPrice: Int64 = 0, buyCount: Int64 = 1
    var stats: [(type: Int64, value: Int64)] = []
    var spells: [(id: Int64, trigger: Int64)] = []
    var description = ""
}

/// Batches and caches ID → name lookups for reference fields.
@MainActor
@Observable
final class NameCache {
    @ObservationIgnored var database: WorldDatabase?
    private var names: [EntityKind: [Int64: String]] = [:]
    /// Items: quality, icon and tooltip data, loaded with the name
    private var items: [Int64: ItemInfo] = [:]

    /// Item details (nil while loading or when the item doesn't exist).
    func item(_ id: Int64) -> ItemInfo? {
        guard id > 0 else { return nil }
        if let i = items[id] { return i }
        _ = name(.item, id)
        return nil
    }
    @ObservationIgnored private var missing: [EntityKind: Set<Int64>] = [:]
    @ObservationIgnored private var pending: [EntityKind: Set<Int64>] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    func clear() { names = [:]; items = [:]; missing = [:]; pending = [:] }

    /// Returns the cached name, scheduling a lookup if unknown. "" means "does not exist".
    func name(_ kind: EntityKind, _ id: Int64) -> String? {
        guard id > 0 else { return nil }
        if let n = names[kind]?[id] { return n }
        if missing[kind]?.contains(id) == true { return "" }
        pending[kind, default: []].insert(id)
        scheduleFlush()
        return nil
    }

    func set(_ kind: EntityKind, _ id: Int64, _ name: String) {
        names[kind, default: [:]][id] = name
        missing[kind]?.remove(id)
    }

    func invalidate(_ kind: EntityKind, _ id: Int64) {
        names[kind]?[id] = nil
        if kind == .item { items[id] = nil }
        missing[kind]?.remove(id)
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            await self?.flush()
        }
    }

    private func flush() async {
        let batch = pending
        pending = [:]
        flushTask = nil
        guard let database else { return }
        for (kind, ids) in batch where !ids.isEmpty {
            if kind == .item { await flushItems(ids, database); continue }
            let def = kind.definition
            let list = ids.map(String.init).joined(separator: ",")
            let sql = "SELECT \(SQL.ident(def.primaryKey)), \(SQL.ident(def.nameColumn)) FROM \(SQL.ident(def.table)) WHERE \(SQL.ident(def.primaryKey)) IN (\(list))"
            guard let r = try? await database.query(sql) else { continue }
            var found = Set<Int64>()
            for row in r.rows {
                if let id = row[0].int { names[kind, default: [:]][id] = row[1].string; found.insert(id) }
            }
            missing[kind, default: []].formUnion(ids.subtracting(found))
        }
    }

    private static let itemColumns = ["entry", "name", "Quality", "displayid", "class", "subclass", "InventoryType", "ItemLevel",
                                      "RequiredLevel", "bonding", "armor", "dmg_min1", "dmg_max1", "delay", "MaxDurability",
                                      "stackable", "SellPrice", "startquest", "description"]
        + (1...10).flatMap { ["stat_type\($0)", "stat_value\($0)"] }
        + (1...5).flatMap { ["spellid_\($0)", "spelltrigger_\($0)"] }
        + ["BuyPrice", "BuyCount"]

    private func flushItems(_ ids: Set<Int64>, _ database: WorldDatabase) async {
        let list = ids.map(String.init).joined(separator: ",")
        let sql = "SELECT \(Self.itemColumns.map(SQL.ident).joined(separator: ", ")) FROM `item_template` WHERE `entry` IN (\(list))"
        guard let r = try? await database.query(sql) else {
            // Older / customised schemas: names only
            if let r = try? await database.query("SELECT `entry`, `name` FROM `item_template` WHERE `entry` IN (\(list))") {
                var found = Set<Int64>()
                for row in r.rows { if let id = row[0].int { names[.item, default: [:]][id] = row[1].string; found.insert(id) } }
                missing[.item, default: []].formUnion(ids.subtracting(found))
            }
            return
        }
        var found = Set<Int64>()
        for row in r.rows {
            guard let id = row[0].int else { continue }
            func i(_ c: Int) -> Int64 { row[c].int ?? 0 }
            var info = ItemInfo(name: row[1].string, quality: i(2), displayID: i(3), itemClass: i(4), subclass: i(5),
                                inventoryType: i(6), itemLevel: i(7), requiredLevel: i(8), bonding: i(9), armor: i(10),
                                dmgMin: row[11].double ?? 0, dmgMax: row[12].double ?? 0, delay: i(13), durability: i(14),
                                stackable: i(15), sellPrice: i(16), startQuest: i(17), description: row[18].string)
            for k in 0..<10 where i(19 + k * 2) != 0 && i(20 + k * 2) != 0 { info.stats.append((i(19 + k * 2), i(20 + k * 2))) }
            for k in 0..<5 where i(39 + k * 2) > 0 { info.spells.append((i(39 + k * 2), i(40 + k * 2))) }
            info.buyPrice = i(49); info.buyCount = max(1, i(50))
            items[id] = info
            names[.item, default: [:]][id] = info.name
            found.insert(id)
        }
        missing[.item, default: []].formUnion(ids.subtracting(found))
    }
}
