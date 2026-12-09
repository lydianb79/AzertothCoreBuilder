import Foundation
import CoreGraphics
import simd

/// A renderable static mesh (bind pose) built from a WotLK M2 model + skin.
struct ModelMesh: @unchecked Sendable {
    struct Batch {
        var indices: [UInt32]
        var texture: CGImage?
        /// 0 opaque, 1 alpha-key, 2 alpha blend, 3+ additive / modulate
        var blend: Int
        var twoSided: Bool
        var priority: Int
    }
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var uvs: [SIMD2<Float>] = []
    var batches: [Batch] = []
    var boundsMin = SIMD3<Float>(repeating: 0)
    var boundsMax = SIMD3<Float>(repeating: 0)
    var scale: Float = 1
    /// Items (weapons) are modelled lying along their forward axis; stand them upright for previews.
    var upright = false
    var name = ""
    var notes: [String] = []
    /// Attachment points by ID (scene coordinates, before `scale`).
    var attachments: [Int: SIMD3<Float>] = [:]
    /// Bones and animations (creatures and characters only).
    var skeleton: Skeleton?

    /// Appends another mesh, translated by `offset` (scene coordinates).
    mutating func append(_ other: ModelMesh, offset: SIMD3<Float>) {
        let base = UInt32(positions.count)
        positions += other.positions.map { $0 + offset }
        normals += other.normals
        uvs += other.uvs
        for var b in other.batches {
            b.indices = b.indices.map { $0 + base }
            batches.append(b)
        }
        boundsMin = simd_min(boundsMin, other.boundsMin + offset)
        boundsMax = simd_max(boundsMax, other.boundsMax + offset)
    }
}

/// An item an NPC holds or wears.
struct EquipItem: Sendable, Hashable {
    enum Slot: Sendable, Hashable { case mainHand, offHand, ranged }
    let displayID: Int64
    let inventoryType: Int64
    let slot: Slot
}

/// Parses WoW 3.3.5a (M2 version 264) models.
enum M2Parser {
    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    struct TextureDef { let type: UInt32; let flags: UInt32; let file: String }
    struct Section { let id: Int; let vertexStart: Int; let vertexCount: Int; let indexStart: Int; let indexCount: Int }
    struct BatchDef { let flags: Int; let priority: Int; let section: Int; let material: Int; let textureCombo: Int; let textureCount: Int }

    struct Raw {
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var textures: [TextureDef] = []
        var textureLookup: [Int] = []
        var materials: [(flags: Int, blend: Int)] = []
        var attachments: [Int: SIMD3<Float>] = [:]
        var boundsMin = SIMD3<Float>(repeating: 0), boundsMax = SIMD3<Float>(repeating: 0)
        // skin
        var skinVertices: [Int] = []
        var skinIndices: [Int] = []
        var sections: [Section] = []
        var batches: [BatchDef] = []
    }

    private static func array(_ d: Data, _ o: Int) -> (count: Int, offset: Int) { (Int(d.u32(o)), Int(d.u32(o + 4))) }

    static func parse(model d: Data, skin s: Data) throws -> Raw {
        guard d.count > 0x100, d.prefix(4) == Data("MD20".utf8) else { throw Failure(message: "Not an M2 model") }
        let version = d.u32(4)
        guard (260...264).contains(version) else { throw Failure(message: "Unsupported M2 version \(version)") }
        var r = Raw()
        // Vertices (48 bytes): pos, weights[4], bones[4], normal, uv0, uv1
        let verts = array(d, 0x3C)
        guard verts.offset + verts.count * 48 <= d.count else { throw Failure(message: "Bad vertex table") }
        r.positions.reserveCapacity(verts.count)
        for i in 0..<verts.count {
            let o = verts.offset + i * 48
            r.positions.append(SIMD3(d.f32(o), d.f32(o + 4), d.f32(o + 8)))
            r.normals.append(SIMD3(d.f32(o + 20), d.f32(o + 24), d.f32(o + 28)))
            r.uvs.append(SIMD2(d.f32(o + 32), d.f32(o + 36)))
        }
        // Textures (16 bytes): type, flags, filename M2Array<char>
        let tex = array(d, 0x50)
        for i in 0..<tex.count {
            let o = tex.offset + i * 16
            let name = array(d, o + 8)
            var file = ""
            if name.count > 1, name.offset + name.count <= d.count {
                file = String(decoding: d[(name.offset)..<(name.offset + name.count - 1)], as: UTF8.self)
            }
            r.textures.append(TextureDef(type: d.u32(o), flags: d.u32(o + 4), file: file))
        }
        let mats = array(d, 0x70)
        for i in 0..<mats.count { r.materials.append((Int(d.u16(mats.offset + i * 4)), Int(d.u16(mats.offset + i * 4 + 2)))) }
        let tl = array(d, 0x80)
        for i in 0..<tl.count { r.textureLookup.append(Int(d.u16(tl.offset + i * 2))) }
        // Attachments (40 bytes): id, bone, unknown, position, animate track
        let att = array(d, 0xF0)
        if att.count < 256, att.offset + att.count * 40 <= d.count {
            for i in 0..<att.count {
                let o = att.offset + i * 40
                r.attachments[Int(d.u32(o))] = SIMD3(d.f32(o + 8), d.f32(o + 12), d.f32(o + 16))
            }
        }
        r.boundsMin = SIMD3(d.f32(0xA0), d.f32(0xA4), d.f32(0xA8))
        r.boundsMax = SIMD3(d.f32(0xAC), d.f32(0xB0), d.f32(0xB4))

        // Skin
        guard s.count > 44, s.prefix(4) == Data("SKIN".utf8) else { throw Failure(message: "Bad skin file") }
        let sv = array(s, 4), si = array(s, 12), ss = array(s, 28), sb = array(s, 36)
        r.skinVertices = (0..<sv.count).map { Int(s.u16(sv.offset + $0 * 2)) }
        r.skinIndices = (0..<si.count).map { Int(s.u16(si.offset + $0 * 2)) }
        for i in 0..<ss.count {
            let o = ss.offset + i * 48
            let level = Int(s.u16(o + 2))
            r.sections.append(Section(id: Int(s.u16(o)), vertexStart: Int(s.u16(o + 4)) + (level << 16), vertexCount: Int(s.u16(o + 6)),
                                      indexStart: Int(s.u16(o + 8)) + (level << 16), indexCount: Int(s.u16(o + 10))))
        }
        for i in 0..<sb.count {
            let o = sb.offset + i * 24
            r.batches.append(BatchDef(flags: Int(s[o]), priority: Int(Int8(bitPattern: s[o + 1])), section: Int(s.u16(o + 4)),
                                      material: Int(s.u16(o + 10)), textureCombo: Int(s.u16(o + 16)), textureCount: Int(s.u16(o + 14))))
        }
        return r
    }
}

/// Resolves display IDs to meshes using the client's DBCs and assets.
final class ModelLibrary: @unchecked Sendable {
    let chain: MPQChain
    private let lock = NSLock()
    private var dbcs: [String: DBCFile] = [:]
    private var rowIndex: [String: [UInt32: Int]] = [:]
    private var textureCache: [String: CGImage] = [:]

    init(chain: MPQChain) { self.chain = chain }

    enum Kind: Sendable { case creature, gameObject, item(inventoryType: Int64), armor(inventoryType: Int64, race: UInt32, sex: UInt32) }

    // MARK: DBC helpers

    private func dbc(_ name: String) -> DBCFile? {
        lock.lock(); defer { lock.unlock() }
        if let f = dbcs[name] { return f }
        guard let d = chain.read("DBFilesClient\\\(name).dbc"), let f = try? DBCFile(data: d) else { return nil }
        dbcs[name] = f
        var idx: [UInt32: Int] = [:]
        for r in 0..<f.recordCount { idx[f.uint(r, 0)] = r }
        rowIndex[name] = idx
        return f
    }

    private func row(_ name: String, _ id: UInt32) -> (DBCFile, Int)? {
        guard let f = dbc(name) else { return nil }
        lock.lock(); defer { lock.unlock() }
        return rowIndex[name]?[id].map { (f, $0) }
    }

    private func texture(_ path: String) -> CGImage? {
        guard !path.isEmpty else { return nil }
        var p = path.replacingOccurrences(of: "/", with: "\\")
        if !p.lowercased().hasSuffix(".blp") { p += ".blp" }
        lock.lock()
        if let t = textureCache[p.lowercased()] { lock.unlock(); return t }
        lock.unlock()
        guard let d = chain.read(p), let img = BLPImage.decode(d) else { return nil }
        lock.lock(); textureCache[p.lowercased()] = img; lock.unlock()
        return img
    }

    private static func m2Path(_ p: String) -> String {
        var s = p
        for ext in [".mdx", ".mdl", ".MDX", ".MDL"] where s.hasSuffix(ext) { s = String(s.dropLast(4)) + ".m2" }
        return s
    }

    private static func dir(_ p: String) -> String {
        guard let i = p.lastIndex(where: { $0 == "\\" || $0 == "/" }) else { return "" }
        return String(p[...i])
    }

    // MARK: Public

    /// Every display of a kind, for visual pickers: ID, a short name and details.
    func catalog(_ kind: DisplayCatalog) -> [(id: Int64, name: String, detail: String)] {
        func file(_ p: String) -> String {
            let last = p.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? p
            return last.split(separator: ".").first.map(String.init) ?? last
        }
        switch kind {
        case .creature:
            guard let f = dbc("CreatureDisplayInfo") else { return [] }
            return (0..<f.recordCount).compactMap { r in
                let id = Int64(f.uint(r, 0))
                guard let (m, mr) = row("CreatureModelData", f.uint(r, 1)) else { return nil }
                // some display entries point to models that aren't in the 3.3.5 client (e.g. CrystalSpider)
                guard chain.contains(Self.m2Path(m.string(mr, 2))) else { return nil }
                let skins = (6...8).map { f.string(r, $0) }.filter { !$0.isEmpty }
                let npc = f.uint(r, 3) > 0
                return (id, file(m.string(mr, 2)), npc ? "Character NPC" : skins.joined(separator: " · "))
            }
        case .gameObject:
            guard let f = dbc("GameObjectDisplayInfo") else { return [] }
            return (0..<f.recordCount).compactMap { r in
                let p = f.string(r, 1)
                guard !p.isEmpty, chain.contains(p.lowercased().hasSuffix(".wmo") ? p : Self.m2Path(p)) else { return nil }
                return (Int64(f.uint(r, 0)), file(p), p.lowercased().hasSuffix(".wmo") ? "Building" : "")
            }
        case .item:
            guard let f = dbc("ItemDisplayInfo") else { return [] }
            return (0..<f.recordCount).compactMap { r in
                let icon = f.string(r, 5)
                return icon.isEmpty ? nil : (Int64(f.uint(r, 0)), icon, [f.string(r, 1), f.string(r, 2)].filter { !$0.isEmpty }.map(file).joined(separator: " · "))
            }
        }
    }

    /// A texture by path (ground textures), cached.
    func textureImage(_ path: String) -> CGImage? { texture(path) }

    /// A static model by file path — the buildings (.wmo) and doodads (.m2) placed on the map.
    func worldModel(path: String, maxGroups: Int = 400) throws -> ModelMesh {
        if path.lowercased().hasSuffix(".wmo") {
            return try WMOParser.build(path: path, chain: chain, texture: { self.texture($0) },
                                       doodad: { try? self.build(path: Self.m2Path($0), textures: [:], enabled: { _ in true }, geosetData: 0) },
                                       maxGroups: maxGroups)
        }
        return try build(path: Self.m2Path(path), textures: [:], enabled: { _ in true }, geosetData: 0)
    }

    func mesh(kind: Kind, displayID: Int64, equipment: [EquipItem] = []) throws -> ModelMesh {
        switch kind {
        case .creature: return try creature(UInt32(displayID), equipment: equipment)
        case .gameObject: return try gameObject(UInt32(displayID))
        case .item(let inv): return try item(UInt32(displayID), inventoryType: inv)
        case .armor(let inv, let race, let sex):
            guard let slot = Self.armorSlot(inv) else { throw M2Parser.Failure(message: "Not an armor slot") }
            var items = [UInt32](repeating: 0, count: 11)
            items[slot] = UInt32(displayID)
            return try mannequin(race: race, sex: sex, items: items)
        }
    }

    private static let raceSuffix: [UInt32: String] = [1: "Hu", 2: "Or", 3: "Dw", 4: "Ni", 5: "Sc", 6: "Ta", 7: "Gn", 8: "Tr", 9: "Go", 10: "Be", 11: "Dr"]

    private func creature(_ id: UInt32, equipment: [EquipItem]) throws -> ModelMesh {
        guard let (cdi, r) = row("CreatureDisplayInfo", id) else { throw M2Parser.Failure(message: "Display \(id) not in CreatureDisplayInfo") }
        let modelID = cdi.uint(r, 1), extraID = cdi.uint(r, 3)
        let scale = Float(bitPattern: cdi.uint(r, 4))
        let geosetData = cdi.uint(r, 14)
        guard let (cmd, mr) = row("CreatureModelData", modelID) else { throw M2Parser.Failure(message: "Model \(modelID) not found") }
        let path = Self.m2Path(cmd.string(mr, 2))
        let skins = (6...8).map { cdi.string(r, $0) }
        let folder = Self.dir(path)

        var notes: [String] = []
        var textures: [UInt32: CGImage] = [:]   // by texture type
        var enabled: (Int) -> Bool = { _ in true }
        var worn: [(attachment: Int, mesh: ModelMesh, tilt: Bool)] = []

        if extraID > 0, let (ext, er) = row("CreatureDisplayInfoExtra", extraID) {
            // Humanoid NPC on a character model with a pre-baked skin texture.
            let race = ext.uint(er, 1), sex = ext.uint(er, 2)
            if let t = texture("Textures\\BakedNpcTextures\\" + ext.string(er, 20)) { textures[1] = t } else { notes.append("Baked texture missing") }
            let items = (8...18).map { ext.uint(er, $0) }   // head, shoulder, shirt, chest, belt, legs, feet, wrist, hands, tabard, cape
            enabled = dress(race: race, sex: sex, hairStyle: ext.uint(er, 5), hairColor: ext.uint(er, 6), items: items, textures: &textures, worn: &worn)
        } else {
            for (i, s) in skins.enumerated() where !s.isEmpty {
                if let t = texture(folder + s) { textures[UInt32(11 + i)] = t }
            }
        }
        var mesh = try build(path: path, textures: textures, enabled: enabled, geosetData: extraID > 0 ? 0 : geosetData, animated: true)
        mesh.scale = scale > 0 ? scale : 1
        // Held items from creature_equip_template
        for e in equipment where e.displayID > 0 {
            guard let (f, r) = row("ItemDisplayInfo", UInt32(e.displayID)) else { continue }
            let model = f.string(r, 1)
            guard !model.isEmpty else { continue }
            let isShield = e.inventoryType == 14
            let folder = isShield ? "Item\\ObjectComponents\\Shield\\" : "Item\\ObjectComponents\\Weapon\\"
            let att: Int
            switch e.slot {
            case .mainHand: att = 1
            case .offHand: att = isShield ? 0 : 2
            case .ranged:
                // Bows/guns are only shown when nothing is held in the hands
                guard !equipment.contains(where: { $0.slot != .ranged && $0.displayID > 0 }) else { continue }
                att = [15, 26].contains(e.inventoryType) ? 2 : 1
            }
            if let part = try? itemPart(folder: folder, model: Self.m2Path(model), texture: f.string(r, 3)) {
                worn.append((att, part, !isShield))
            }
        }
        let attachedCount = attach(worn, to: &mesh)
        if attachedCount < worn.count { notes.append("\(worn.count - attachedCount) item(s) couldn't be attached to this model") }
        mesh.notes += notes
        return mesh
    }

    // MARK: Characters (NPCs and the armor mannequin)

    /// Hair, armor geosets, helmet and shoulders for a character model. `items` are ItemDisplayInfo IDs in
    /// NPC slot order: head, shoulder, shirt, chest, belt, legs, feet, wrist, hands, tabard, cape.
    private func dress(race: UInt32, sex: UInt32, hairStyle: UInt32, hairColor: UInt32, items: [UInt32],
                       textures: inout [UInt32: CGImage], worn: inout [(attachment: Int, mesh: ModelMesh, tilt: Bool)]) -> (Int) -> Bool {
        var hairGeoset = 1
        if let hg = dbc("CharHairGeosets") {
            for i in 0..<hg.recordCount where hg.uint(i, 1) == race && hg.uint(i, 2) == sex && hg.uint(i, 3) == hairStyle {
                hairGeoset = Int(hg.uint(i, 4)); break
            }
        }
        if let t = charSection(race: race, sex: sex, section: 3, variation: hairStyle, color: hairColor).first { textures[6] = t }
        // Geoset group → chosen id. Defaults = "nothing worn" variants.
        var groups: [Int: Int] = [0: hairGeoset, 1: 101, 2: 201, 3: 301, 4: 401, 5: 501, 7: 702, 8: 801, 9: 901, 10: 1001, 11: 1101, 12: 1201, 13: 1301]
        var hidden = Set<Int>()   // groups hidden by the helmet
        func gg(_ display: UInt32, _ i: Int) -> Int {
            guard display > 0, let (f, r) = row("ItemDisplayInfo", display) else { return 0 }
            return Int(f.uint(r, 7 + i))
        }
        // The order matters (later wins), as in the client.
        if gg(items[2], 0) > 0 { groups[8] = 801 + gg(items[2], 0) }            // shirt sleeves
        if gg(items[3], 0) > 0 { groups[8] = 801 + gg(items[3], 0) }            // chest sleeves
        if gg(items[3], 2) > 0 { groups[13] = 1301 + gg(items[3], 2) }          // chest robe
        if gg(items[5], 0) > 0 { groups[9] = 901 + gg(items[5], 0) }            // leg kneepads
        if gg(items[5], 2) > 0 { groups[13] = 1301 + gg(items[5], 2) }          // leg robe
        if gg(items[6], 0) > 0 { groups[5] = 501 + gg(items[6], 0) }            // boots
        if gg(items[8], 0) > 0 { groups[4] = 401 + gg(items[8], 0) }            // gloves
        if items[9] > 0 { groups[12] = 1201 + max(1, gg(items[9], 0)) }         // tabard
        if items[10] > 0, let (f, r) = row("ItemDisplayInfo", items[10]) {      // cape
            groups[15] = 1501 + Int(f.uint(r, 7))
            if let t = texture("Item\\ObjectComponents\\Cape\\" + f.string(r, 3)) { textures[2] = t }
        }
        // Helmet model (race/gender specific) and the geosets it hides
        let suffix = (Self.raceSuffix[race] ?? "Hu") + (sex == 0 ? "M" : "F")
        if items[0] > 0, let (f, r) = row("ItemDisplayInfo", items[0]) {
            let base = (f.string(r, 1) as NSString).deletingPathExtension
            if !base.isEmpty, let helm = try? itemPart(folder: "Item\\ObjectComponents\\Head\\", model: base + "_" + suffix + ".m2", texture: f.string(r, 3)) {
                worn.append((11, helm, false))
            }
            let vis = f.uint(r, sex == 0 ? 13 : 14)
            if vis > 0, let (hv, hr) = row("HelmetGeosetVisData", vis) {
                for (i, g) in [0, 1, 2, 3, 7].enumerated() where i + 1 < hv.fieldCount && hv.uint(hr, i + 1) != 0 { hidden.insert(g) }
            }
        }
        // Shoulders: model[0] = left (attachment 6), model[1] = right (attachment 5)
        if items[1] > 0, let (f, r) = row("ItemDisplayInfo", items[1]) {
            for (i, att) in [(0, 6), (1, 5)] {
                let m = f.string(r, 1 + i)
                if !m.isEmpty, let part = try? itemPart(folder: "Item\\ObjectComponents\\Shoulder\\", model: Self.m2Path(m), texture: f.string(r, 3 + i)) {
                    worn.append((att, part, false))
                }
            }
        }
        let chosen = Set(groups.filter { !hidden.contains($0.key) }.map(\.value))
        return { id in chosen.contains(id) || id == 0 }
    }

    /// CharSections textures (TextureName[0…2]) for a race/sex/section/variation/color.
    private func charSection(race: UInt32, sex: UInt32, section: UInt32, variation: UInt32, color: UInt32) -> [CGImage] {
        guard let cs = dbc("CharSections") else { return [] }
        for i in 0..<cs.recordCount where cs.uint(i, 1) == race && cs.uint(i, 2) == sex && cs.uint(i, 3) == section
            && cs.uint(i, 8) == variation && cs.uint(i, 9) == color {
            return (4...6).compactMap { texture(cs.string(i, $0)) }
        }
        return []
    }

    static let races: [(id: UInt32, name: String, folder: String)] = [
        (1, "Human", "Human"), (2, "Orc", "Orc"), (3, "Dwarf", "Dwarf"), (4, "Night Elf", "NightElf"), (5, "Undead", "Scourge"),
        (6, "Tauren", "Tauren"), (7, "Gnome", "Gnome"), (8, "Troll", "Troll"), (10, "Blood Elf", "BloodElf"), (11, "Draenei", "Draenei"),
    ]

    /// Character skin regions in the standard 256×256 layout (scaled for HD skins).
    private enum Region: CaseIterable {
        case armUpper, armLower, hand, faceUpper, faceLower, torsoUpper, torsoLower, legUpper, legLower, foot
        var rect: CGRect {
            switch self {
            case .armUpper: return CGRect(x: 0, y: 0, width: 128, height: 64)
            case .armLower: return CGRect(x: 0, y: 64, width: 128, height: 64)
            case .hand: return CGRect(x: 0, y: 128, width: 128, height: 32)
            case .faceUpper: return CGRect(x: 0, y: 160, width: 128, height: 32)
            case .faceLower: return CGRect(x: 0, y: 192, width: 128, height: 64)
            case .torsoUpper: return CGRect(x: 128, y: 0, width: 128, height: 64)
            case .torsoLower: return CGRect(x: 128, y: 64, width: 128, height: 32)
            case .legUpper: return CGRect(x: 128, y: 96, width: 128, height: 64)
            case .legLower: return CGRect(x: 128, y: 160, width: 128, height: 64)
            case .foot: return CGRect(x: 128, y: 224, width: 128, height: 32)
            }
        }
        /// ItemDisplayInfo Texture[0…7] order and their component folders.
        static let itemOrder: [(Region, String)] = [
            (.armUpper, "ArmUpperTexture"), (.armLower, "ArmLowerTexture"), (.hand, "HandTexture"), (.torsoUpper, "TorsoUpperTexture"),
            (.torsoLower, "TorsoLowerTexture"), (.legUpper, "LegUpperTexture"), (.legLower, "LegLowerTexture"), (.foot, "FootTexture"),
        ]
    }

    /// A character wearing the given items, with the skin composed the way the client does it.
    func mannequin(race: UInt32, sex: UInt32, items: [UInt32]) throws -> ModelMesh {
        guard let r = Self.races.first(where: { $0.id == race }) else { throw M2Parser.Failure(message: "Unknown race \(race)") }
        let gender = sex == 0 ? "Male" : "Female"
        let path = "Character\\\(r.folder)\\\(gender)\\\(r.folder)\(gender).m2"
        var textures: [UInt32: CGImage] = [:]
        var worn: [(attachment: Int, mesh: ModelMesh, tilt: Bool)] = []

        // Compose the skin: base, face, underwear, then each item's texture pieces.
        if let skin = charSection(race: race, sex: sex, section: 0, variation: 0, color: 0).first {
            let size = max(256, skin.width)
            let k = CGFloat(size) / 256
            if let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1)   // top-left origin like the texture layout
                func draw(_ img: CGImage, _ region: Region) {
                    let rr = region.rect
                    let dst = CGRect(x: rr.minX * k, y: rr.minY * k, width: rr.width * k, height: rr.height * k)
                    ctx.saveGState()
                    ctx.translateBy(x: dst.minX, y: dst.maxY); ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(img, in: CGRect(x: 0, y: 0, width: dst.width, height: dst.height))
                    ctx.restoreGState()
                }
                ctx.saveGState(); ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1)
                ctx.draw(skin, in: CGRect(x: 0, y: 0, width: size, height: size)); ctx.restoreGState()
                let face = charSection(race: race, sex: sex, section: 1, variation: 0, color: 0)
                if face.count > 0 { draw(face[0], .faceLower) }
                if face.count > 1 { draw(face[1], .faceUpper) }
                let under = charSection(race: race, sex: sex, section: 4, variation: 0, color: 0)
                if under.count > 0 { draw(under[0], .legUpper) }
                if under.count > 1 { draw(under[1], .torsoUpper) }
                // Slot order for texture layering: shirt, legs, feet, chest, belt, tabard, wrist, hands
                for slot in [2, 5, 6, 3, 4, 9, 7, 8] where slot < items.count && items[slot] > 0 {
                    guard let (f, rr) = row("ItemDisplayInfo", items[slot]) else { continue }
                    for (i, (region, folder)) in Region.itemOrder.enumerated() {
                        let name = f.string(rr, 15 + i)
                        guard !name.isEmpty else { continue }
                        let base = "Item\\TextureComponents\\\(folder)\\\(name)"
                        if let img = texture(base + "_U") ?? texture(base + (sex == 0 ? "_M" : "_F")) { draw(img, region) }
                    }
                }
                if let composed = ctx.makeImage() { textures[1] = composed }
            }
        }
        let enabled = dress(race: race, sex: sex, hairStyle: 1, hairColor: 0, items: items, textures: &textures, worn: &worn)
        var mesh = try build(path: path, textures: textures, enabled: enabled, geosetData: 0, animated: true)
        _ = attach(worn, to: &mesh)
        mesh.notes.append("Shown on a \(r.name) \(gender.lowercased()) mannequin.")
        return mesh
    }

    /// Maps an item's InventoryType to the NPC slot index used by `dress` (nil = not armor).
    static func armorSlot(_ inventoryType: Int64) -> Int? {
        switch inventoryType {
        case 1: return 0
        case 3: return 1
        case 4: return 2
        case 5, 20: return 3
        case 6: return 4
        case 7: return 5
        case 8: return 6
        case 9: return 7
        case 10: return 8
        case 19: return 9
        case 16: return 10
        default: return nil
        }
    }

    private func gameObject(_ id: UInt32) throws -> ModelMesh {
        guard let (g, r) = row("GameObjectDisplayInfo", id) else { throw M2Parser.Failure(message: "Display \(id) not in GameObjectDisplayInfo") }
        let path = g.string(r, 1)
        if path.lowercased().hasSuffix(".wmo") {
            return try WMOParser.build(path: path, chain: chain, texture: { self.texture($0) },
                                       doodad: { try? self.build(path: $0, textures: [:], enabled: { _ in true }, geosetData: 0) })
        }
        return try build(path: Self.m2Path(path), textures: [:], enabled: { _ in true }, geosetData: 0)
    }

    /// Merges worn/held items into the mesh at their attachment points and binds them to the attachment's bone.
    private func attach(_ worn: [(attachment: Int, mesh: ModelMesh, tilt: Bool)], to mesh: inout ModelMesh) -> Int {
        var count = 0
        func toM2(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.z, v.x, v.y) }   // inverse of the scene conversion
        for (att, part, tilt) in worn {
            guard let p = mesh.attachments[att] else { continue }
            var shown = part
            if tilt {
                // In the bind pose weapons point straight forward; tilt them down ~35° like the relaxed stand pose.
                let c: Float = 0.819, sn: Float = 0.574
                func fwd(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y * c - v.z * sn, v.y * sn + v.z * c) }
                shown.positions = part.positions.map(fwd)
                shown.normals = part.normals.map(fwd)
                let a = fwd(part.boundsMin), b = fwd(part.boundsMax)
                shown.boundsMin = simd_min(a, b); shown.boundsMax = simd_max(a, b)
            }
            mesh.append(shown, offset: p)
            // Animated: the untilted item follows the attachment's bone.
            if let sk = mesh.skeleton {
                sk.appendRigid(positions: part.positions.map { toM2($0 + p) }, normals: part.normals.map(toM2), bone: sk.attachmentBones[att] ?? 0)
            }
            count += 1
        }
        return count
    }

    /// An item model in its own coordinate system (for attaching to a creature).
    private func itemPart(folder: String, model: String, texture tex: String) throws -> ModelMesh {
        var textures: [UInt32: CGImage] = [:]
        if !tex.isEmpty, let t = texture(folder + tex) { textures[2] = t }
        return try build(path: folder + model, textures: textures, enabled: { _ in true }, geosetData: 0)
    }

    private func item(_ id: UInt32, inventoryType: Int64) throws -> ModelMesh {
        guard let (f, r) = row("ItemDisplayInfo", id) else { throw M2Parser.Failure(message: "Display \(id) not in ItemDisplayInfo") }
        let model = f.string(r, 1), tex = f.string(r, 3)
        guard !model.isEmpty else { throw M2Parser.Failure(message: "This item has no 3D model (only an icon).") }
        let folder: String
        switch inventoryType {
        case 14: folder = "Item\\ObjectComponents\\Shield\\"
        case 13, 15, 17, 21, 22, 23, 25, 26: folder = "Item\\ObjectComponents\\Weapon\\"
        default: throw M2Parser.Failure(message: "Armor models depend on race and gender — preview is available for weapons and shields.")
        }
        var textures: [UInt32: CGImage] = [:]
        if let t = texture(folder + tex) { textures[2] = t }
        var mesh = try build(path: folder + Self.m2Path(model), textures: textures, enabled: { _ in true }, geosetData: 0)
        // Rotate so the weapon's long axis (+Z here) points up (+Y)
        func up(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, v.z, -v.y) }
        mesh.positions = mesh.positions.map(up)
        mesh.normals = mesh.normals.map(up)
        let a = up(mesh.boundsMin), b = up(mesh.boundsMax)
        mesh.boundsMin = simd_min(a, b); mesh.boundsMax = simd_max(a, b)
        mesh.upright = true
        return mesh
    }

    // MARK: Mesh assembly

    private func build(path: String, textures: [UInt32: CGImage], enabled: (Int) -> Bool, geosetData: UInt32, animated: Bool = false) throws -> ModelMesh {
        guard let model = chain.read(path) else { throw M2Parser.Failure(message: "Model not found in client: \(path)") }
        let base = String(path.dropLast(3))
        guard let skin = chain.read(base + "00.skin") else { throw M2Parser.Failure(message: "Skin not found: \(base)00.skin") }
        let raw = try M2Parser.parse(model: model, skin: skin)
        let skeleton = animated ? Skeleton(model: model, path: path, readFile: { [chain] in chain.read($0) }) : nil
        let folder = Self.dir(path)

        // Geoset selection for creature models: group 0 always; for other groups the variant from
        // CreatureGeosetData (4 bits per group), else the lowest variant of the group.
        let ids = Set(raw.sections.map(\.id))
        var chosen = Set<Int>()
        for id in ids where id < 100 { chosen.insert(id) }
        for g in Set(ids.map { $0 / 100 }) where g > 0 {
            let nibble = g <= 8 ? Int((geosetData >> UInt32((g - 1) * 4)) & 0xF) : 0
            let want = g * 100 + nibble
            if nibble > 0, ids.contains(want) { chosen.insert(want) }
            else if let low = ids.filter({ $0 / 100 == g }).min() { chosen.insert(low) }
        }

        var mesh = ModelMesh()
        mesh.name = (path as NSString).lastPathComponent
        // WoW: X forward, Y left, Z up  →  SceneKit: X right, Y up, Z toward camera
        func conv(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.y, v.z, v.x) }
        mesh.positions = raw.positions.map(conv)
        mesh.attachments = raw.attachments.mapValues(conv)
        if let skeleton, skeleton.bindPositions.count == raw.positions.count { mesh.skeleton = skeleton }
        mesh.normals = raw.normals.map(conv)
        mesh.uvs = raw.uvs
        let lo = conv(raw.boundsMin), hi = conv(raw.boundsMax)
        mesh.boundsMin = simd_min(lo, hi); mesh.boundsMax = simd_max(lo, hi)

        var missingTextures = Set<String>()
        for b in raw.batches {
            guard b.section < raw.sections.count else { continue }
            let sec = raw.sections[b.section]
            let isCharacter = textures[1] != nil
            guard isCharacter ? enabled(sec.id) : chosen.contains(sec.id) else { continue }
            var idx: [UInt32] = []
            idx.reserveCapacity(sec.indexCount)
            for i in sec.indexStart..<(sec.indexStart + sec.indexCount) where i < raw.skinIndices.count {
                let local = raw.skinIndices[i]
                guard local < raw.skinVertices.count else { continue }
                idx.append(UInt32(raw.skinVertices[local]))
            }
            var image: CGImage?
            if b.textureCombo < raw.textureLookup.count {
                let ti = raw.textureLookup[b.textureCombo]
                if ti < raw.textures.count {
                    let t = raw.textures[ti]
                    if t.type == 0 {
                        image = texture(t.file)
                        if image == nil { missingTextures.insert(t.file) }
                    } else {
                        image = textures[t.type]
                        if image == nil, t.type >= 11 {
                            // Fall back to the model's own default skin naming
                            image = texture(folder + (mesh.name as NSString).deletingPathExtension + "Skin")
                        }
                    }
                }
            }
            let mat = b.material < raw.materials.count ? raw.materials[b.material] : (flags: 0, blend: 0)
            mesh.batches.append(.init(indices: idx, texture: image, blend: mat.blend, twoSided: mat.flags & 0x4 != 0, priority: b.priority))
        }
        if !missingTextures.isEmpty { mesh.notes.append("\(missingTextures.count) texture(s) not found") }
        // Tight bounds from the vertices actually drawn (the header box includes animation extents)
        var tightMin = SIMD3<Float>(repeating: .greatestFiniteMagnitude), tightMax = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for b in mesh.batches {
            for i in b.indices where Int(i) < mesh.positions.count {
                tightMin = simd_min(tightMin, mesh.positions[Int(i)]); tightMax = simd_max(tightMax, mesh.positions[Int(i)])
            }
        }
        if tightMin.x <= tightMax.x { mesh.boundsMin = tightMin; mesh.boundsMax = tightMax }
        return mesh
    }
}
