import Foundation

/// Finds the zone of a world position from the client's terrain: every ADT map chunk
/// (33 yards square) stores the area it belongs to. AzerothCore leaves `creature.zoneId`
/// mostly empty, so this is the reliable way to know where a spawn is.
final class ZoneLookup: @unchecked Sendable {
    private let chain: MPQChain
    private let directories: [Int64: String]
    private var parent: [Int64: Int64] = [:]
    /// Fallback for maps without terrain tiles (dungeons are WMO-only): the map's own zone.
    private var mapZone: [Int64: Int64] = [:]
    private var tiles: [String: [UInt32]] = [:]
    private var missing: Set<String> = []
    private let lock = NSLock()

    init(chain: MPQChain, directories: [Int64: String]) {
        self.chain = chain
        self.directories = directories
        if let f = chain.read("DBFilesClient\\AreaTable.dbc").flatMap({ try? DBCFile(data: $0) }) {
            for r in 0..<f.recordCount {
                let id = Int64(f.uint(r, 0)), map = Int64(f.uint(r, 1)), p = Int64(f.uint(r, 2))
                parent[id] = p
                if p == 0, mapZone[map] == nil { mapZone[map] = id }
            }
        }
    }

    /// Top-level zone of an area (sub-zones like Goldshire → Elwynn Forest).
    func zone(ofArea area: Int64) -> Int64 {
        var a = area, hops = 0
        while let p = parent[a], p != 0, hops < 8 { a = p; hops += 1 }
        return a
    }

    /// Loads all tiles these positions fall on, in parallel (the archive reader is read-only and thread-safe).
    func prefetch(_ positions: [(map: Int64, x: Double, y: Double)]) {
        var wanted: [(Int64, String, Int, Int)] = []
        var seen = Set<String>()
        for p in positions {
            let (col, row) = WorldGrid.tile(x: p.x, y: p.y)
            guard (0..<64).contains(col), (0..<64).contains(row), let dir = directories[p.map] else { continue }
            if seen.insert("\(p.map)_\(col)_\(row)").inserted { wanted.append((p.map, dir, col, row)) }
        }
        DispatchQueue.concurrentPerform(iterations: wanted.count) { i in
            let w = wanted[i]
            _ = tile(map: w.0, dir: w.1, col: w.2, row: w.3)
        }
    }

    func zone(map: Int64, x: Double, y: Double) -> Int64 {
        let (col, row) = WorldGrid.tile(x: x, y: y)
        guard (0..<64).contains(col), (0..<64).contains(row), let dir = directories[map],
              let areas = tile(map: map, dir: dir, col: col, row: row) else { return mapZone[map] ?? 0 }
        let origin = WorldGrid.tileOrigin(col: col, row: row)
        let chunk = WorldGrid.tileSize / 16
        let cx = min(15, max(0, Int((origin.y - y) / chunk)))
        let cy = min(15, max(0, Int((origin.x - x) / chunk)))
        let area = Int64(areas[cy * 16 + cx])
        return area == 0 ? (mapZone[map] ?? 0) : zone(ofArea: area)
    }

    private func tile(map: Int64, dir: String, col: Int, row: Int) -> [UInt32]? {
        let key = "\(map)_\(col)_\(row)"
        lock.lock()
        if let t = tiles[key] { lock.unlock(); return t }
        if missing.contains(key) { lock.unlock(); return nil }
        lock.unlock()
        let areas = Self.readAreas(chain.read("World\\Maps\\\(dir)\\\(dir)_\(col)_\(row).adt"))
        lock.lock()
        if let areas { tiles[key] = areas } else { missing.insert(key) }
        lock.unlock()
        return areas
    }

    /// Area ID of each of the 16×16 MCNK chunks of an ADT tile.
    static func readAreas(_ data: Data?) -> [UInt32]? {
        guard let data, data.count > 8 else { return nil }
        var out = [UInt32](repeating: 0, count: 256)
        var found = false
        data.withUnsafeBytes { raw in
            var off = 0
            while off + 8 <= raw.count {
                let magic = raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)
                let size = Int(raw.loadUnaligned(fromByteOffset: off + 4, as: UInt32.self))
                if magic == 0x4D43_4E4B, off + 8 + 0x38 <= raw.count {   // "MCNK"
                    let h = off + 8
                    let ix = Int(raw.loadUnaligned(fromByteOffset: h + 4, as: UInt32.self))
                    let iy = Int(raw.loadUnaligned(fromByteOffset: h + 8, as: UInt32.self))
                    if ix < 16, iy < 16 {
                        out[iy * 16 + ix] = raw.loadUnaligned(fromByteOffset: h + 0x34, as: UInt32.self)
                        found = true
                    }
                }
                guard size >= 0 else { break }
                off += 8 + size
            }
        }
        return found ? out : nil
    }
}

/// Which creatures and game objects are spawned in which zone (built once per connection).
@MainActor
@Observable
final class SpawnZones {
    enum State: Equatable { case idle, building, ready, unavailable(String) }
    private(set) var state = State.idle
    /// zone ID → template entries with at least one spawn there
    private(set) var creatures: [Int64: Set<Int64>] = [:]
    private(set) var objects: [Int64: Set<Int64>] = [:]

    func reset() { state = .idle; creatures = [:]; objects = [:] }

    func build(_ app: AppModel) async {
        guard state != .building, state != .ready else { return }
        guard let db = app.db else { return }
        guard let chain = app.client, let dirs = app.minimap?.directories else {
            state = .unavailable("Add your WoW client in Settings → Client Data to filter by zone")
            return
        }
        state = .building
        let ce = SQL.ident(await db.spawnEntryColumn("creature"))
        do {
            let c = try await db.query("SELECT \(ce), map, position_x, position_y FROM creature").rows
            let g = try await db.query("SELECT id, map, position_x, position_y FROM gameobject").rows
            let (cz, gz) = await Task.detached(priority: .userInitiated) { () -> ([Int64: Set<Int64>], [Int64: Set<Int64>]) in
                let lookup = ZoneLookup(chain: chain, directories: dirs)
                lookup.prefetch((c + g).compactMap { r in
                    guard let m = r[1].int, let x = r[2].double, let y = r[3].double else { return nil }
                    return (m, x, y)
                })
                func index(_ rows: [[SQLValue]]) -> [Int64: Set<Int64>] {
                    var out: [Int64: Set<Int64>] = [:]
                    for r in rows {
                        guard let e = r[0].int, let m = r[1].int, let x = r[2].double, let y = r[3].double else { continue }
                        let z = lookup.zone(map: m, x: x, y: y)
                        if z != 0 { out[z, default: []].insert(e) }
                    }
                    return out
                }
                return (index(c), index(g))
            }.value
            creatures = cz; objects = gz
            state = .ready
        } catch {
            state = .unavailable(error.localizedDescription)
        }
    }

    /// Zones that have spawns of this kind, with the number of different templates.
    func zones(for kind: EntityKind) -> [Int64: Int] {
        (kind == .creature ? creatures : objects).mapValues(\.count)
    }

    func entries(kind: EntityKind, zone: Int64) -> Set<Int64> {
        (kind == .creature ? creatures : objects)[zone] ?? []
    }
}
