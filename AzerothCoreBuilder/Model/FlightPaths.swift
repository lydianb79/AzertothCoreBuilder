import Foundation

/// A flight point (TaxiNodes.dbc / taxinodes_dbc).
struct TaxiNodeDef: Codable, Hashable, Identifiable {
    var id: Int
    var map: Int
    var x: Double, y: Double, z: Double
    var name: String
    /// Creature the player rides: Horde / Alliance (0 = that side can't use this flight point)
    var mountHorde: Int = 0
    var mountAlliance: Int = 0
}

struct TaxiPointDef: Codable, Hashable {
    var x: Double, y: Double, z: Double
    var delay: Int = 0
}

/// A one-way flight route (TaxiPath.dbc + TaxiPathNode.dbc).
struct TaxiPathDef: Codable, Hashable, Identifiable {
    var id: Int
    var from: Int
    var to: Int
    /// In copper
    var cost: Int
    var points: [TaxiPointDef]
}

enum FlightMeta {
    /// Players know flight points as bits: 14 × 32
    static let maxNodeID = 448
    static let gryphon = 541, windRider = 2224
    /// Stock flight masters to copy for new ones (Alliance, Horde)
    static let masterTemplates: (alliance: Int64, horde: Int64) = (352, 3310)

    /// A route from a to b, `height` yards above the ground, a point every ~50 yards.
    static func route(from a: (Double, Double, Double), to b: (Double, Double, Double), height: Double, ground: (Double, Double) -> Double?) -> [TaxiPointDef] {
        let d = hypot(b.0 - a.0, b.1 - a.1)
        let n = max(2, Int(d / 50))
        var pts: [TaxiPointDef] = []
        for i in 0...n {
            let t = Double(i) / Double(n)
            let x = a.0 + (b.0 - a.0) * t, y = a.1 + (b.1 - a.1) * t
            let g = ground(x, y) ?? (a.2 + (b.2 - a.2) * t)
            // take off and land gently: full height in the middle
            let lift = min(1, min(t, 1 - t) * Double(n) / 3)
            let base = a.2 + (b.2 - a.2) * t
            pts.append(TaxiPointDef(x: (x * 10).rounded() / 10, y: (y * 10).rounded() / 10, z: ((max(g + height * lift, base + 3 * lift)) * 10).rounded() / 10))
        }
        pts[0].z = a.2 + 2; pts[pts.count - 1].z = b.2 + 2
        // smooth the heights a little
        if pts.count > 4 {
            let z = pts.map(\.z)
            for i in 2..<(pts.count - 2) { pts[i].z = max(z[i], (z[i - 1] + z[i] + z[i + 1]) / 3) }
        }
        return pts
    }

    /// Distance-based price like the game's (about 1 copper per 1.3 yards, at least 1 silver).
    static func price(_ pts: [TaxiPointDef]) -> Int {
        var d = 0.0
        for i in 1..<max(1, pts.count) { d += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y) }
        return max(100, Int(d / 1.3) / 10 * 10)
    }
}

extension ClientPatch {
    struct TaxiTables { var nodes: DBCWriter?; var paths: DBCWriter?; var pathNodes: DBCWriter? }

    /// TaxiNodes, TaxiPath and TaxiPathNode with the project's flight points and routes.
    func taxiTables(chain: MPQChain, nodes: [TaxiNodeDef]? = nil, paths: [TaxiPathDef]? = nil) -> TaxiTables {
        let nl = nodes ?? project.taxiNodes ?? [], pl = paths ?? project.taxiPaths ?? []
        var out = TaxiTables()
        func open(_ n: String) -> DBCWriter? { chain.read("DBFilesClient\\\(n).dbc", excluding: project.patchName).flatMap { try? DBCFile(data: $0) }.map { DBCWriter($0) } }
        if !nl.isEmpty, var w = open("TaxiNodes") {
            for n in nl {
                var r = Data(count: w.recordSize)
                DBCWriter.set(&r, 0, UInt32(n.id)); DBCWriter.set(&r, 1, UInt32(n.map))
                DBCWriter.set(&r, 2, Float(n.x).bitPattern); DBCWriter.set(&r, 3, Float(n.y).bitPattern); DBCWriter.set(&r, 4, Float(n.z).bitPattern)
                Self.put(n.name, at: 5, in: &r, &w)
                DBCWriter.set(&r, 22, UInt32(n.mountHorde)); DBCWriter.set(&r, 23, UInt32(n.mountAlliance))
                w.put(r)
            }
            out.nodes = w
        }
        if !pl.isEmpty, var p = open("TaxiPath"), var pn = open("TaxiPathNode") {
            var next = Int(pn.maxID) + 1
            let mapOf = Dictionary((nl.map { ($0.id, $0.map) }) + Self.stockNodeMaps(chain: chain, excluding: project.patchName).map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
            for path in pl.sorted(by: { $0.id < $1.id }) {
                var r = Data(count: p.recordSize)
                DBCWriter.set(&r, 0, UInt32(path.id)); DBCWriter.set(&r, 1, UInt32(path.from)); DBCWriter.set(&r, 2, UInt32(path.to)); DBCWriter.set(&r, 3, UInt32(path.cost))
                p.put(r)
                for (i, pt) in path.points.enumerated() {
                    var q = Data(count: pn.recordSize)
                    DBCWriter.set(&q, 0, UInt32(next)); DBCWriter.set(&q, 1, UInt32(path.id)); DBCWriter.set(&q, 2, UInt32(i)); DBCWriter.set(&q, 3, UInt32(mapOf[path.from] ?? 0))
                    DBCWriter.set(&q, 4, Float(pt.x).bitPattern); DBCWriter.set(&q, 5, Float(pt.y).bitPattern); DBCWriter.set(&q, 6, Float(pt.z).bitPattern)
                    DBCWriter.set(&q, 8, UInt32(pt.delay))
                    pn.put(q)
                    next += 1
                }
            }
            out.paths = p; out.pathNodes = pn
        }
        return out
    }

    static func stockNodeMaps(chain: MPQChain, excluding: String) -> [Int: Int] {
        guard let d = chain.read("DBFilesClient\\TaxiNodes.dbc", excluding: excluding), let f = try? DBCFile(data: d) else { return [:] }
        var m: [Int: Int] = [:]
        for r in 0..<f.recordCount { m[Int(f.uint(r, 0))] = Int(f.uint(r, 1)) }
        return m
    }

    /// Server rows for all custom flight data (replaces what's there for these IDs).
    func taxiServerSQL(chain: MPQChain, db: WorldDatabase) async -> [String] {
        let t = taxiTables(chain: chain)
        let nl = project.taxiNodes ?? [], pl = project.taxiPaths ?? []
        var sql: [String] = []
        if let w = t.nodes, let s = try? await db.schema("taxinodes_dbc") {
            if !nl.isEmpty { sql.append("DELETE FROM `taxinodes_dbc` WHERE `ID` IN (\(nl.map { String($0.id) }.joined(separator: ",")));") }
            let rows = nl.compactMap { n in w.record(id: UInt32(n.id)).map { w.serverRow($0, schema: s) } }
            if let i = SQLBuilder.insert("taxinodes_dbc", schema: s, rows: rows) { sql.append(i) }
        }
        let pathIDs = pl.map { String($0.id) }.joined(separator: ",")
        if let p = t.paths, let pn = t.pathNodes, let ps = try? await db.schema("taxipath_dbc"), let pns = try? await db.schema("taxipathnode_dbc") {
            sql.append("DELETE FROM `taxipath_dbc` WHERE `ID` IN (\(pathIDs));")
            sql.append("DELETE FROM `taxipathnode_dbc` WHERE `PathID` IN (\(pathIDs));")
            if let i = SQLBuilder.insert("taxipath_dbc", schema: ps, rows: pl.compactMap { x in p.record(id: UInt32(x.id)).map { p.serverRow($0, schema: ps) } }) { sql.append(i) }
            let ids = Set(pl.map { UInt32($0.id) })
            let rows = pn.records.filter { ids.contains(DBCWriter.u32($0, 1)) }.map { pn.serverRow($0, schema: pns) }
            for chunk in stride(from: 0, to: rows.count, by: 500) {
                if let i = SQLBuilder.insert("taxipathnode_dbc", schema: pns, rows: Array(rows[chunk..<min(rows.count, chunk + 500)])) { sql.append(i) }
            }
        }
        return sql
    }
}
