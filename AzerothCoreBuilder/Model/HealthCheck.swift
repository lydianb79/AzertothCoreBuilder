import Foundation
import SwiftUI

/// One problem found in the database.
struct HealthIssue: Identifiable {
    let id = UUID()
    var title: String
    var detail: String
    /// Record to open (editor), if any
    var open: (kind: EntityKind, id: Int64)?
    /// SQL that fixes just this issue (combined for "Fix All")
    var fix: [String] = []
}

/// A group of issues of the same kind.
struct HealthCheckResult: Identifiable {
    let id: String
    let title: String
    let icon: String
    let explanation: String
    var fixLabel: String?
    var issues: [HealthIssue]
}

/// Terrain heights from the client's map tiles, for "under the ground / floating" checks.
final class TerrainHeights: @unchecked Sendable {
    private struct Tile { var chunks: [Int: ADTTile.Chunk]; var buildings: [(xMin: Double, xMax: Double, yMin: Double, yMax: Double, zMin: Double, zMax: Double)] }
    private let chain: MPQChain
    private let directories: [Int64: String]
    private var tiles: [String: Tile?] = [:]
    private let lock = NSLock()

    init(chain: MPQChain, directories: [Int64: String]) {
        self.chain = chain
        self.directories = directories
    }

    private func tile(_ map: Int64, _ col: Int, _ row: Int) -> Tile? {
        let key = "\(map)_\(col)_\(row)"
        lock.lock()
        if let t = tiles[key] { lock.unlock(); return t }
        lock.unlock()
        var result: Tile?
        if let dir = directories[map], let d = chain.read(ADTTile.path(directory: dir, col: col, row: row)), let t = ADTTile.parse(d) {
            var chunks: [Int: ADTTile.Chunk] = [:]
            for c in t.chunks { chunks[c.iy * 16 + c.ix] = c }
            let o = Double(ADTTile.mapOrigin)
            let b = t.wmos.map { w in (o - Double(w.extentsMax.z), o - Double(w.extentsMin.z), o - Double(w.extentsMax.x), o - Double(w.extentsMin.x),
                                       Double(w.extentsMin.y), Double(w.extentsMax.y)) }
            result = Tile(chunks: chunks, buildings: b)
        }
        lock.lock(); tiles[key] = result; lock.unlock()
        return result
    }

    func prefetch(_ points: [(map: Int64, x: Double, y: Double)]) {
        var wanted = Set<String>(), list: [(Int64, Int, Int)] = []
        for p in points {
            let (c, r) = WorldGrid.tile(x: p.x, y: p.y)
            if wanted.insert("\(p.map)_\(c)_\(r)").inserted { list.append((p.map, c, r)) }
        }
        DispatchQueue.concurrentPerform(iterations: list.count) { i in _ = tile(list[i].0, list[i].1, list[i].2) }
    }

    enum Ground { case height(Double), insideBuilding, unknown }

    /// Terrain height at a point (same triangle interpolation as the server), or why it can't be judged.
    func ground(map: Int64, x: Double, y: Double, z: Double) -> Ground {
        let (col, row) = WorldGrid.tile(x: x, y: y)
        guard (0..<64).contains(col), (0..<64).contains(row), let t = tile(map, col, row) else { return .unknown }
        // Inside a building's box (with some margin): terrain says nothing about the floor there
        for b in t.buildings where x >= b.xMin - 2 && x <= b.xMax + 2 && y >= b.yMin - 2 && y <= b.yMax + 2 && z >= b.zMin - 10 && z <= b.zMax + 10 {
            return .insideBuilding
        }
        let T = WorldGrid.tileSize, chunk = T / 16, unit = chunk / 8
        let o = WorldGrid.tileOrigin(col: col, row: row)
        let ix = min(15, max(0, Int((o.y - y) / chunk))), iy = min(15, max(0, Int((o.x - x) / chunk)))
        guard let c = t.chunks[iy * 16 + ix], c.heights.count == 145 else { return .unknown }
        let fy = (Double(c.position.y) - y) / unit, fx = (Double(c.position.x) - x) / unit   // column (east), row (south)
        let k = min(7, max(0, Int(fy))), r = min(7, max(0, Int(fx)))
        if c.holes != 0, c.holes & (1 << ((r / 2) * 4 + k / 2)) != 0 { return .unknown }   // cave / building entrance
        let u = fy - Double(k), v = fx - Double(r)
        func h(_ i: Int) -> Double { Double(c.position.z) + Double(c.heights[i]) }
        let a = h(r * 17 + k), b = h(r * 17 + k + 1), d = h((r + 1) * 17 + k), e = h((r + 1) * 17 + k + 1), m = h(r * 17 + 9 + k)
        // The cell is split into four triangles around its centre vertex (as the server does);
        // interpolate on the plane of the triangle containing the point.
        func plane(_ p1: (Double, Double, Double), _ p2: (Double, Double, Double), _ p3: (Double, Double, Double)) -> Double {
            let det = (p2.0 - p1.0) * (p3.1 - p1.1) - (p3.0 - p1.0) * (p2.1 - p1.1)
            guard abs(det) > 1e-9 else { return p1.2 }
            let l2 = ((u - p1.0) * (p3.1 - p1.1) - (p3.0 - p1.0) * (v - p1.1)) / det
            let l3 = ((p2.0 - p1.0) * (v - p1.1) - (u - p1.0) * (p2.1 - p1.1)) / det
            return p1.2 + l2 * (p2.2 - p1.2) + l3 * (p3.2 - p1.2)
        }
        let center = (0.5, 0.5, m)
        let result: Double
        if v <= u && v <= 1 - u { result = plane(center, (0, 0, a), (1, 0, b)) }          // north edge
        else if v >= u && v >= 1 - u { result = plane(center, (0, 1, d), (1, 1, e)) }     // south edge
        else if u < v { result = plane(center, (0, 0, a), (0, 1, d)) }                    // west edge
        else { result = plane(center, (1, 0, b), (1, 1, e)) }                            // east edge
        return .height(result)
    }
}

/// Runs all checks against the world database.
@MainActor
@Observable
final class HealthChecker {
    @ObservationIgnored let app: AppModel
    var results: [HealthCheckResult] = []
    var running = false
    var status = ""
    var customOnly = true

    init(app: AppModel) { self.app = app }

    private func cond(_ kind: EntityKind, _ col: String) -> String {
        customOnly ? Prefs.customCondition(kind, column: col) : "1=1"
    }

    func run() async {
        guard let db = app.db, !running else { return }
        running = true
        results = []
        defer { running = false; status = "" }
        let ce = SQL.ident(await db.spawnEntryColumn("creature"))
        let cSpawnScope = customOnly ? "(s.`guid` >= \(CustomRanges.spawnGUID) OR \(Prefs.customCondition(.creature, column: "s.\(ce)")))" : "1=1"
        let gSpawnScope = customOnly ? "(s.`guid` >= \(CustomRanges.spawnGUID) OR \(Prefs.customCondition(.gameObject, column: "s.`id`")))" : "1=1"

        func rows(_ sql: String) async -> [[SQLValue]] { (try? await db.query(sql + " LIMIT 500").rows) ?? [] }
        func add(_ r: HealthCheckResult) { if !r.issues.isEmpty { results.append(r) } }

        // Spawns of templates that don't exist
        status = "Checking spawns…"
        add(HealthCheckResult(id: "orphanC", title: "Creature spawns without a template", icon: "questionmark.square.dashed",
                              explanation: "These spawns point to a creature entry that doesn't exist. The server skips them on startup.", fixLabel: "Delete Spawns",
                              issues: await rows("SELECT s.`guid`, s.\(ce), s.`map` FROM `creature` s LEFT JOIN `creature_template` t ON t.`entry` = s.\(ce) WHERE t.`entry` IS NULL AND \(cSpawnScope)").map {
                                  HealthIssue(title: "Spawn \($0[0].string)", detail: "Entry \($0[1].string) on map \($0[2].string)",
                                              fix: ["DELETE FROM `creature` WHERE `guid` = \($0[0].string);", "DELETE FROM `creature_addon` WHERE `guid` = \($0[0].string);"])
                              }))
        add(HealthCheckResult(id: "orphanG", title: "Object spawns without a template", icon: "questionmark.square.dashed",
                              explanation: "These spawns point to a game object entry that doesn't exist.", fixLabel: "Delete Spawns",
                              issues: await rows("SELECT s.`guid`, s.`id`, s.`map` FROM `gameobject` s LEFT JOIN `gameobject_template` t ON t.`entry` = s.`id` WHERE t.`entry` IS NULL AND \(gSpawnScope)").map {
                                  HealthIssue(title: "Spawn \($0[0].string)", detail: "Entry \($0[1].string) on map \($0[2].string)",
                                              fix: ["DELETE FROM `gameobject` WHERE `guid` = \($0[0].string);"])
                              }))

        // Stacked spawns (same template, same spot)
        status = "Looking for stacked spawns…"
        for (table, kind, entry, scope) in [("creature", EntityKind.creature, ce, cSpawnScope), ("gameobject", .gameObject, "`id`", gSpawnScope)] {
            let r = await rows("""
                SELECT s.\(entry), s.`map`, ROUND(s.`position_x`), ROUND(s.`position_y`), ROUND(s.`position_z`), COUNT(*), MIN(s.`guid`), GROUP_CONCAT(s.`guid`),
                       (SELECT t.`name` FROM `\(table)_template` t WHERE t.`entry` = s.\(entry))
                FROM `\(table)` s WHERE \(scope) GROUP BY s.\(entry), s.`map`, ROUND(s.`position_x`), ROUND(s.`position_y`), ROUND(s.`position_z`) HAVING COUNT(*) > 1
                """)
            add(HealthCheckResult(id: "stack\(table)", title: "Stacked \(kind == .creature ? "creatures" : "objects")", icon: "square.stack.3d.up.fill",
                                  explanation: "The same \(kind.singular.lowercased()) spawned several times on the same spot — usually an accidental double placement. Fix keeps the oldest spawn.",
                                  fixLabel: "Keep One Each", issues: r.map { row in
                let extra = row[7].string.split(separator: ",").map(String.init).filter { $0 != row[6].string }
                var fix = ["DELETE FROM `\(table)` WHERE `guid` IN (\(extra.joined(separator: ",")));"]
                if table == "creature" { fix.append("DELETE FROM `creature_addon` WHERE `guid` IN (\(extra.joined(separator: ",")));") }
                return HealthIssue(title: "\(row[8].string.isEmpty ? "Entry \(row[0].string)" : row[8].string) × \(row[5].string)",
                                   detail: "Map \(row[1].string) at \(row[2].string), \(row[3].string), \(row[4].string)",
                                   open: (kind, row[0].int ?? 0), fix: fix)
            }))
        }

        // Loot and vendor rows pointing to missing items
        status = "Checking loot and vendors…"
        for t in ["creature_loot_template", "gameobject_loot_template", "item_loot_template", "pickpocketing_loot_template", "skinning_loot_template", "reference_loot_template"] {
            guard (try? await db.schema(t)) != nil else { continue }
            let r = await rows("SELECT l.`Entry`, l.`Item` FROM `\(t)` l LEFT JOIN `item_template` i ON i.`entry` = l.`Item` WHERE l.`Reference` = 0 AND i.`entry` IS NULL")
            add(HealthCheckResult(id: "loot\(t)", title: "\(t): items that don't exist", icon: "bag.badge.questionmark",
                                  explanation: "Loot rows for item entries that aren't in item_template. They can never drop.", fixLabel: "Delete Rows",
                                  issues: r.map { HealthIssue(title: "Loot \($0[0].string) → item \($0[1].string)", detail: t,
                                                              fix: ["DELETE FROM `\(t)` WHERE `Entry` = \($0[0].string) AND `Item` = \($0[1].string) AND `Reference` = 0;"]) }))
        }
        let vendor = await rows("SELECT v.`entry`, v.`item`, (SELECT t.`name` FROM `creature_template` t WHERE t.`entry` = v.`entry`) FROM `npc_vendor` v LEFT JOIN `item_template` i ON i.`entry` = v.`item` WHERE v.`item` > 0 AND i.`entry` IS NULL")
        add(HealthCheckResult(id: "vendor", title: "Vendors selling items that don't exist", icon: "cart.badge.questionmark",
                              explanation: "npc_vendor rows for missing items. The server logs an error for each.", fixLabel: "Delete Rows",
                              issues: vendor.map { HealthIssue(title: "\($0[2].string.isEmpty ? "Vendor \($0[0].string)" : $0[2].string) → item \($0[1].string)",
                                                               detail: "npc_vendor", open: (.creature, $0[0].int ?? 0),
                                                               fix: ["DELETE FROM `npc_vendor` WHERE `entry` = \($0[0].string) AND `item` = \($0[1].string);"]) }))

        // Quests nobody can start / finish
        status = "Checking quests…"
        let qScope = cond(.quest, "q.`ID`")
        let noStart = await rows("""
            SELECT q.`ID`, q.`LogTitle` FROM `quest_template` q WHERE \(qScope)
              AND NOT EXISTS (SELECT 1 FROM `creature_queststarter` c WHERE c.`quest` = q.`ID`)
              AND NOT EXISTS (SELECT 1 FROM `gameobject_queststarter` g WHERE g.`quest` = q.`ID`)
              AND NOT EXISTS (SELECT 1 FROM `item_template` i WHERE i.`startquest` = q.`ID`)
              AND NOT EXISTS (SELECT 1 FROM `quest_template` p WHERE p.`RewardNextQuest` = q.`ID`)
            """)
        add(HealthCheckResult(id: "qstart", title: "Quests nobody can start", icon: "exclamationmark.bubble",
                              explanation: "No NPC, object or item offers these quests, and no other quest leads to them.", fixLabel: nil,
                              issues: noStart.map { HealthIssue(title: $0[1].string.isEmpty ? "Quest \($0[0].string)" : $0[1].string, detail: "Quest \($0[0].string)", open: (.quest, $0[0].int ?? 0)) }))
        let noEnd = await rows("""
            SELECT q.`ID`, q.`LogTitle` FROM `quest_template` q WHERE \(qScope)
              AND NOT EXISTS (SELECT 1 FROM `creature_questender` c WHERE c.`quest` = q.`ID`)
              AND NOT EXISTS (SELECT 1 FROM `gameobject_questender` g WHERE g.`quest` = q.`ID`)
            """)
        add(HealthCheckResult(id: "qend", title: "Quests nobody can finish", icon: "questionmark.bubble",
                              explanation: "No NPC or object accepts these quests when they are done.", fixLabel: nil,
                              issues: noEnd.map { HealthIssue(title: $0[1].string.isEmpty ? "Quest \($0[0].string)" : $0[1].string, detail: "Quest \($0[0].string)", open: (.quest, $0[0].int ?? 0)) }))

        // SmartAI set but no script
        status = "Checking scripts…"
        let smartC = await rows("""
            SELECT t.`entry`, t.`name` FROM `creature_template` t WHERE t.`AIName` = 'SmartAI' AND \(cond(.creature, "t.`entry`"))
              AND NOT EXISTS (SELECT 1 FROM `smart_scripts` s WHERE s.`source_type` = 0 AND s.`entryorguid` = t.`entry`)
              AND NOT EXISTS (SELECT 1 FROM `smart_scripts` s JOIN `creature` c ON s.`entryorguid` = -c.`guid` WHERE s.`source_type` = 0 AND c.\(ce) = t.`entry`)
            """)
        add(HealthCheckResult(id: "smartC", title: "Creatures with SmartAI but no script", icon: "brain",
                              explanation: "AIName is SmartAI but there are no smart_scripts rows — the creature just stands there. Fix clears AIName.", fixLabel: "Clear AIName",
                              issues: smartC.map { HealthIssue(title: $0[1].string, detail: "Creature \($0[0].string)", open: (.creature, $0[0].int ?? 0),
                                                              fix: ["UPDATE `creature_template` SET `AIName` = '' WHERE `entry` = \($0[0].string);"]) }))
        let smartG = await rows("""
            SELECT t.`entry`, t.`name` FROM `gameobject_template` t WHERE t.`AIName` = 'SmartGameObjectAI' AND \(cond(.gameObject, "t.`entry`"))
              AND NOT EXISTS (SELECT 1 FROM `smart_scripts` s WHERE s.`source_type` = 1 AND s.`entryorguid` = t.`entry`)
            """)
        add(HealthCheckResult(id: "smartG", title: "Objects with SmartAI but no script", icon: "brain",
                              explanation: "AIName is SmartGameObjectAI but there are no smart_scripts rows. Fix clears AIName.", fixLabel: "Clear AIName",
                              issues: smartG.map { HealthIssue(title: $0[1].string, detail: "Game object \($0[0].string)", open: (.gameObject, $0[0].int ?? 0),
                                                              fix: ["UPDATE `gameobject_template` SET `AIName` = '' WHERE `entry` = \($0[0].string);"]) }))

        // Missing gossip menus / models
        let gossip = await rows("""
            SELECT t.`entry`, t.`name`, t.`gossip_menu_id` FROM `creature_template` t WHERE t.`gossip_menu_id` > 0 AND \(cond(.creature, "t.`entry`"))
              AND NOT EXISTS (SELECT 1 FROM `gossip_menu` g WHERE g.`MenuID` = t.`gossip_menu_id`)
            """)
        add(HealthCheckResult(id: "gossip", title: "Creatures with a dialog that doesn't exist", icon: "bubble.left.and.exclamationmark.bubble.right",
                              explanation: "gossip_menu_id points to a menu that isn't in gossip_menu. Fix sets it to 0.", fixLabel: "Clear Menu",
                              issues: gossip.map { HealthIssue(title: $0[1].string, detail: "Creature \($0[0].string) → menu \($0[2].string)", open: (.creature, $0[0].int ?? 0),
                                                              fix: ["UPDATE `creature_template` SET `gossip_menu_id` = 0 WHERE `entry` = \($0[0].string);"]) }))
        if (try? await db.schema("creature_template_model")) != nil {
            let noModel = await rows("""
                SELECT t.`entry`, t.`name` FROM `creature_template` t WHERE \(cond(.creature, "t.`entry`"))
                  AND NOT EXISTS (SELECT 1 FROM `creature_template_model` m WHERE m.`CreatureID` = t.`entry`)
                """)
            add(HealthCheckResult(id: "model", title: "Creatures without a model", icon: "person.crop.circle.badge.questionmark",
                                  explanation: "No creature_template_model row — the server can't show these creatures.", fixLabel: nil,
                                  issues: noModel.map { HealthIssue(title: $0[1].string, detail: "Creature \($0[0].string)", open: (.creature, $0[0].int ?? 0)) }))
        }

        await checkLinks(db: db, rows: rows, add: add)

        // Under the ground / floating (client terrain)
        await checkHeights(db: db, ce: ce, cScope: cSpawnScope, gScope: gSpawnScope)
    }

    private func checkHeights(db: WorldDatabase, ce: String, cScope: String, gScope: String) async {
        guard let chain = app.client, let dirs = app.minimap?.directories else {
            results.append(HealthCheckResult(id: "heights", title: "Spawn heights not checked", icon: "mountain.2",
                                             explanation: "Add your WoW client in Settings → Client Data to find spawns under the ground or floating.", issues: []))
            return
        }
        status = "Comparing spawn heights with the terrain…"
        let flying = (try? await db.schema("creature_template_movement")) != nil
            ? "AND NOT EXISTS (SELECT 1 FROM `creature_template_movement` mv WHERE mv.`CreatureId` = s.\(ce) AND (mv.`Flight` > 0 OR mv.`Swim` > 0))" : ""
        let limit = customOnly ? 20000 : 200000
        let creatures = (try? await db.query("SELECT s.`guid`, s.\(ce), s.`map`, s.`position_x`, s.`position_y`, s.`position_z` FROM `creature` s WHERE \(cScope) \(flying) LIMIT \(limit)").rows) ?? []
        let objects = (try? await db.query("SELECT s.`guid`, s.`id`, s.`map`, s.`position_x`, s.`position_y`, s.`position_z` FROM `gameobject` s WHERE \(gScope) LIMIT \(limit)").rows) ?? []
        let (under, floating) = await Task.detached(priority: .userInitiated) { () -> ([HealthIssue], [HealthIssue]) in
            let terrain = TerrainHeights(chain: chain, directories: dirs)
            terrain.prefetch((creatures + objects).compactMap { r in r[2].int.flatMap { m in r[3].double.flatMap { x in r[4].double.map { (m, x, $0) } } } })
            var under: [HealthIssue] = [], floating: [HealthIssue] = []
            for (rows, kind, table) in [(creatures, EntityKind.creature, "creature"), (objects, .gameObject, "gameobject")] {
                for r in rows {
                    guard let guid = r[0].int, let entry = r[1].int, let m = r[2].int, let x = r[3].double, let y = r[4].double, let z = r[5].double else { continue }
                    guard case .height(let h) = terrain.ground(map: m, x: x, y: y, z: z) else { continue }
                    let fixed = (h * 100).rounded() / 100
                    let issue = { (what: String) in
                        HealthIssue(title: "\(kind.singular) spawn \(guid) — \(what)", detail: String(format: "Entry %lld · z %.1f, ground %.1f", entry, z, h),
                                    open: (kind, entry), fix: ["UPDATE `\(table)` SET `position_z` = \(fixed) WHERE `guid` = \(guid);"])
                    }
                    if z < h - 2.5 { under.append(issue(String(format: "%.1f yd under the ground", h - z))) }
                    else if kind == .creature && z > h + 8 { floating.append(issue(String(format: "%.1f yd in the air", z - h))) }
                }
            }
            return (Array(under.prefix(500)), Array(floating.prefix(500)))
        }.value
        if !under.isEmpty {
            results.append(HealthCheckResult(id: "under", title: "Spawns under the ground", icon: "arrow.down.to.line",
                                             explanation: "More than 2.5 yards below the terrain (outside buildings and caves). Players can't reach them. Fix puts them on the ground.",
                                             fixLabel: "Put on Ground", issues: under))
        }
        if !floating.isEmpty {
            results.append(HealthCheckResult(id: "float", title: "Creatures floating in the air", icon: "arrow.up.to.line",
                                             explanation: "More than 8 yards above the terrain, outside buildings, and not flying creatures. Check them — some stand on bridges or rocks on purpose.",
                                             fixLabel: "Put on Ground", issues: floating))
        }
    }

    /// Applies the fixes of the given issues in one transaction, recorded in the change log.
    func fix(_ result: HealthCheckResult, _ issues: [HealthIssue]) async -> Bool {
        guard let db = app.db else { return false }
        let sql = issues.flatMap(\.fix)
        guard !sql.isEmpty else { return false }
        do {
            try await db.transaction(sql)
            app.journal.add(ChangeEntry(title: "World Check: \(result.fixLabel ?? "Fix") — \(result.title) (\(issues.count))", sql: sql.joined(separator: "\n"), database: db.worldName))
            app.listRevision += 1
            app.show(.success, "Fixed \(issues.count) issue\(issues.count == 1 ? "" : "s")")
            if let i = results.firstIndex(where: { $0.id == result.id }) {
                let fixed = Set(issues.map(\.id))
                results[i].issues.removeAll { fixed.contains($0.id) }
                if results[i].issues.isEmpty { results.remove(at: i) }
            }
            return true
        } catch {
            app.show(.error, error.localizedDescription)
            return false
        }
    }
}

// MARK: - Links between tables (loot, quest chains, spells, conditions)

extension HealthChecker {

    func checkLinks(db: WorldDatabase, rows: (String) async -> [[SQLValue]], add: (HealthCheckResult) -> Void) async {
        // Shared loot tables that are empty or missing
        status = "Checking shared loot…"
        let lootTables = ["creature_loot_template", "gameobject_loot_template", "item_loot_template", "pickpocketing_loot_template",
                          "skinning_loot_template", "reference_loot_template", "disenchant_loot_template", "fishing_loot_template"]
        var emptyRefs: [HealthIssue] = [], overfull: [HealthIssue] = []
        for t in lootTables {
            guard (try? await db.schema(t)) != nil else { continue }
            for r in await rows("SELECT l.`Entry`, l.`Reference` FROM `\(t)` l WHERE l.`Reference` <> 0 AND NOT EXISTS (SELECT 1 FROM `reference_loot_template` r WHERE r.`Entry` = ABS(l.`Reference`))") {
                emptyRefs.append(HealthIssue(title: "\(t) \(r[0].string) → shared loot \(r[1].string)", detail: "The shared table has no rows",
                                             fix: ["DELETE FROM `\(t)` WHERE `Entry` = \(r[0].string) AND `Reference` = \(r[1].string);"]))
            }
            for r in await rows("SELECT `Entry`, `GroupId`, SUM(`Chance`) FROM `\(t)` WHERE `GroupId` > 0 AND `Chance` > 0 GROUP BY `Entry`, `GroupId` HAVING SUM(`Chance`) > 100.01") {
                overfull.append(HealthIssue(title: "\(t) \(r[0].string), group \(r[1].string)", detail: String(format: "Chances add up to %.1f %%", r[2].double ?? 0),
                                            open: t == "creature_loot_template" ? nil : (t == "item_loot_template" ? (.item, r[0].int ?? 0) : nil)))
            }
        }
        add(HealthCheckResult(id: "emptyRef", title: "Loot pointing to empty shared loot tables", icon: "square.stack.3d.down.right",
                              explanation: "These loot rows use a shared loot table (reference_loot_template) that has no rows, so they never give anything. Fix deletes the rows.",
                              fixLabel: "Delete Rows", issues: emptyRefs))
        add(HealthCheckResult(id: "overfull", title: "Loot groups over 100 %", icon: "percent",
                              explanation: "A loot group gives at most one item. When its chances add up to more than 100 %, the items listed last can never drop. Lower the chances (the loot simulator shows the real rates).",
                              fixLabel: nil, issues: overfull))

        // Quest chains
        status = "Checking quest chains…"
        let qScope = Prefs.customCondition(.quest, column: "q.`ID`")
        let scope = customOnly ? qScope : "1=1"
        var chains: [HealthIssue] = []
        if (try? await db.schema("quest_template_addon")) != nil {
            for col in ["PrevQuestID", "NextQuestID"] {
                for r in await rows("""
                    SELECT q.`ID`, q.`LogTitle`, a.`\(col)` FROM `quest_template_addon` a JOIN `quest_template` q ON q.`ID` = a.`ID`
                    WHERE a.`\(col)` <> 0 AND \(scope) AND NOT EXISTS (SELECT 1 FROM `quest_template` p WHERE p.`ID` = ABS(a.`\(col)`))
                    """) {
                    chains.append(HealthIssue(title: r[1].string.isEmpty ? "Quest \(r[0].string)" : r[1].string, detail: "\(col) → quest \(r[2].string) doesn't exist",
                                              open: (.quest, r[0].int ?? 0),
                                              fix: ["UPDATE `quest_template_addon` SET `\(col)` = 0 WHERE `ID` = \(r[0].string);"]))
                }
            }
        }
        for r in await rows("SELECT q.`ID`, q.`LogTitle`, q.`RewardNextQuest` FROM `quest_template` q WHERE q.`RewardNextQuest` <> 0 AND \(scope) AND NOT EXISTS (SELECT 1 FROM `quest_template` p WHERE p.`ID` = q.`RewardNextQuest`)") {
            chains.append(HealthIssue(title: r[1].string.isEmpty ? "Quest \(r[0].string)" : r[1].string, detail: "Follow-up quest \(r[2].string) doesn't exist",
                                      open: (.quest, r[0].int ?? 0), fix: ["UPDATE `quest_template` SET `RewardNextQuest` = 0 WHERE `ID` = \(r[0].string);"]))
        }
        add(HealthCheckResult(id: "chains", title: "Broken quest chains", icon: "link.badge.plus",
                              explanation: "Previous, next or follow-up quests that don't exist. The chain stops there (or the quest is never offered). Fix clears the link.",
                              fixLabel: "Clear Link", issues: chains))

        // Quest givers / enders that don't exist
        var givers: [HealthIssue] = []
        for (t, what) in [("creature_queststarter", "starts"), ("creature_questender", "ends")] {
            for r in await rows("SELECT s.`id`, s.`quest` FROM `\(t)` s LEFT JOIN `creature_template` c ON c.`entry` = s.`id` WHERE c.`entry` IS NULL") {
                givers.append(HealthIssue(title: "Creature \(r[0].string) \(what) quest \(r[1].string)", detail: "\(t): the creature doesn't exist",
                                          open: (.quest, r[1].int ?? 0), fix: ["DELETE FROM `\(t)` WHERE `id` = \(r[0].string) AND `quest` = \(r[1].string);"]))
            }
            for r in await rows("SELECT s.`id`, s.`quest` FROM `\(t)` s LEFT JOIN `quest_template` q ON q.`ID` = s.`quest` WHERE q.`ID` IS NULL") {
                givers.append(HealthIssue(title: "Creature \(r[0].string) \(what) quest \(r[1].string)", detail: "\(t): the quest doesn't exist",
                                          open: (.creature, r[0].int ?? 0), fix: ["DELETE FROM `\(t)` WHERE `id` = \(r[0].string) AND `quest` = \(r[1].string);"]))
            }
        }
        add(HealthCheckResult(id: "givers", title: "Quest givers that don't exist", icon: "person.crop.circle.badge.xmark",
                              explanation: "Quest giver / ender rows whose creature or quest is missing. Fix deletes the rows.", fixLabel: "Delete Rows", issues: givers))

        // Spells that aren't in the client
        await app.ensureSpellBook()
        if let book = app.spellBook {
            status = "Checking spells…"
            func known(_ v: SQLValue) -> Bool { book.spell(Int(abs(v.int ?? 0))) != nil || (v.int ?? 0) == 0 }
            var spells: [HealthIssue] = []
            for r in await rows("SELECT `TrainerId`, `SpellId` FROM `trainer_spell`") where !known(r[1]) {
                spells.append(HealthIssue(title: "Trainer \(r[0].string) teaches spell \(r[1].string)", detail: "trainer_spell",
                                          fix: ["DELETE FROM `trainer_spell` WHERE `TrainerId` = \(r[0].string) AND `SpellId` = \(r[1].string);"]))
            }
            for r in await rows("SELECT `ID`, `SpellID` FROM `npc_trainer` WHERE `SpellID` > 0") where !known(r[1]) {
                spells.append(HealthIssue(title: "Trainer \(r[0].string) teaches spell \(r[1].string)", detail: "npc_trainer", open: (.creature, r[0].int ?? 0),
                                          fix: ["DELETE FROM `npc_trainer` WHERE `ID` = \(r[0].string) AND `SpellID` = \(r[1].string);"]))
            }
            let cScope = customOnly ? Prefs.customCondition(.creature, column: "`CreatureID`") : "1=1"
            for r in await rows("SELECT `CreatureID`, `Index`, `Spell` FROM `creature_template_spell` WHERE `Spell` > 0 AND \(cScope)") where !known(r[2]) {
                spells.append(HealthIssue(title: "Creature \(r[0].string) has spell \(r[2].string)", detail: "creature_template_spell", open: (.creature, r[0].int ?? 0),
                                          fix: ["DELETE FROM `creature_template_spell` WHERE `CreatureID` = \(r[0].string) AND `Index` = \(r[1].string);"]))
            }
            let sScope = customOnly ? "(`source_type` <> 0 OR `entryorguid` < 0 OR \(Prefs.customCondition(.creature, column: "`entryorguid`")))" : "1=1"
            for r in await rows("SELECT `source_type`, `entryorguid`, `id`, `action_param1` FROM `smart_scripts` WHERE `action_type` IN (11, 85, 86) AND \(sScope)") where !known(r[3]) {
                let entry = r[1].int ?? 0
                spells.append(HealthIssue(title: "SmartAI \(entry) line \(r[2].string) casts spell \(r[3].string)", detail: "smart_scripts",
                                          open: r[0].int == 0 && entry > 0 ? (.creature, entry) : (r[0].int == 1 && entry > 0 ? (.gameObject, entry) : nil)))
            }
            let iScope = customOnly ? Prefs.customCondition(.item, column: "`entry`") : "1=1"
            for r in await rows("SELECT `entry`, `name`, `spellid_1`, `spellid_2`, `spellid_3`, `spellid_4`, `spellid_5` FROM `item_template` WHERE (`spellid_1` > 0 OR `spellid_2` > 0) AND \(iScope)") {
                for k in 2...6 where !known(r[k]) {
                    spells.append(HealthIssue(title: "\(r[1].string) uses spell \(r[k].string)", detail: "item_template spellid_\(k - 1)", open: (.item, r[0].int ?? 0)))
                }
            }
            add(HealthCheckResult(id: "spells", title: "Spells that aren't in the client", icon: "wand.and.stars.inverse",
                                  explanation: "Trainers, creatures, SmartAI lines and items using spell IDs your client doesn't know. They fail or do nothing (unless the spell is added with spell_dbc). Fix deletes trainer and creature spell rows; SmartAI and items need a manual look.",
                                  fixLabel: "Delete Rows", issues: spells))
        }

        // Conditions about things that don't exist
        status = "Checking conditions…"
        var conds: [HealthIssue] = []
        for r in await rows("""
            SELECT c.`SourceTypeOrReferenceId`, c.`SourceGroup`, c.`SourceEntry`, c.`ConditionTypeOrReference`, c.`ConditionValue1` FROM `conditions` c
            WHERE c.`ConditionTypeOrReference` IN (8, 9, 14, 28, 43, 47, 48) AND NOT EXISTS (SELECT 1 FROM `quest_template` q WHERE q.`ID` = c.`ConditionValue1`)
            """) {
            conds.append(HealthIssue(title: "\(ConditionMeta.source(r[0].int ?? 0)?.name ?? "Source \(r[0].string)") \(r[1].string)/\(r[2].string)",
                                     detail: "\(ConditionMeta.type(r[3].int ?? 0)?.name ?? "Condition") → quest \(r[4].string) doesn't exist"))
        }
        for r in await rows("""
            SELECT c.`SourceTypeOrReferenceId`, c.`SourceGroup`, c.`SourceEntry`, c.`ConditionTypeOrReference`, c.`ConditionValue1` FROM `conditions` c
            WHERE c.`ConditionTypeOrReference` IN (2, 3) AND NOT EXISTS (SELECT 1 FROM `item_template` i WHERE i.`entry` = c.`ConditionValue1`)
            """) {
            conds.append(HealthIssue(title: "\(ConditionMeta.source(r[0].int ?? 0)?.name ?? "Source \(r[0].string)") \(r[1].string)/\(r[2].string)",
                                     detail: "\(ConditionMeta.type(r[3].int ?? 0)?.name ?? "Condition") → item \(r[4].string) doesn't exist"))
        }
        add(HealthCheckResult(id: "conds", title: "Conditions about quests or items that don't exist", icon: "checklist",
                              explanation: "These conditions can never be true (or are always true when negated). Open Conditions in the sidebar to fix them.",
                              fixLabel: nil, issues: conds))
    }
}
