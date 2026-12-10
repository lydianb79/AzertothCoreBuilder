import Foundation
import AppKit
import CoreImage

/// A custom icon (Interface\Icons\<name>.blp) made from an image.
struct CustomIcon: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var file: String
}

/// A new item look: a copy of an existing ItemDisplayInfo entry with its own icon and textures.
struct CustomLook: Codable, Identifiable, Hashable {
    var id = UUID()
    var displayID: Int
    var baseDisplayID: Int
    var label: String
    /// Icon name (custom or from the game); empty = the base look's icon
    var icon: String = ""
    /// ItemDisplayInfo field index (3, 4 model textures; 15–22 body textures) → image file in the project
    var textures: [String: String] = [:]
}

struct ClientPatchProject: Codable {
    var patchName = "patch-A.MPQ"
    var icons: [CustomIcon] = []
    var looks: [CustomLook] = []
    /// Race / class combinations the character screen should offer (optional: older projects lack it)
    var combos: [RaceClass.Combo]? = nil
    /// Changed start outfits (race, class, gender → items)
    var outfits: [OutfitOverride]? = nil
    /// New or changed item sets (ItemSet.dbc)
    var itemSets: [CustomItemSet]? = nil
    /// Custom spells (Spell.dbc)
    var spells: [CustomSpell]? = nil
    /// Moved or new area triggers (AreaTrigger.dbc)
    var areaTriggers: [AreaTriggerDef]? = nil
    /// New creature looks (CreatureDisplayInfo.dbc) and wizard-made mounts and pets
    var creatureLooks: [CreatureLook]? = nil
    var mounts: [CustomMount]? = nil
    /// New achievements and titles
    var achievements: [CustomAchievement]? = nil
    var titles: [CustomTitle]? = nil
    /// New flight points and routes
    var taxiNodes: [TaxiNodeDef]? = nil
    var taxiPaths: [TaxiPathDef]? = nil
    /// New factions
    var factions: [CustomFaction]? = nil
    /// Released versions of the patch (newest last), and what the last build contained
    var history: [PatchVersion]? = nil
    var builtFingerprint: String? = nil
    /// Notes for the next version, written before building
    var draftNotes: String? = nil

    var isEmpty: Bool {
        icons.isEmpty && looks.isEmpty && (combos ?? []).isEmpty && (outfits ?? []).isEmpty && (itemSets ?? []).isEmpty && (spells ?? []).isEmpty
            && (areaTriggers ?? []).isEmpty && (creatureLooks ?? []).isEmpty
            && (achievements ?? []).isEmpty && (titles ?? []).isEmpty && (taxiNodes ?? []).isEmpty && (taxiPaths ?? []).isEmpty
            && (factions ?? []).isEmpty
    }
}

/// The client patch: custom icons and item looks, built into an MPQ that players put in their Data folder.
@MainActor
@Observable
final class ClientPatch {
    var project = ClientPatchProject()
    var lastBuild: String?

    /// ~/Library/Application Support/…/ClientPatch
    let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let f = base.appendingPathComponent("AzerothCore Builder", isDirectory: true).appendingPathComponent("ClientPatch", isDirectory: true)
        try? FileManager.default.createDirectory(at: f.appendingPathComponent("assets"), withIntermediateDirectories: true)
        return f
    }()
    var assets: URL { folder.appendingPathComponent("assets") }
    private var projectFile: URL { folder.appendingPathComponent("project.json") }

    init() {
        if let d = try? Data(contentsOf: projectFile), let p = try? JSONDecoder().decode(ClientPatchProject.self, from: d) { project = p }
    }

    func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(project).write(to: projectFile, options: .atomic)
    }

    // MARK: Assets

    func image(_ file: String) -> NSImage? { NSImage(contentsOf: assets.appendingPathComponent(file)) }

    /// Stores an image as PNG in the project; returns its file name.
    func store(_ image: CGImage, name: String) -> String? {
        let file = "\(name)-\(UUID().uuidString.prefix(6)).png"
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        do { try png.write(to: assets.appendingPathComponent(file)); return file } catch { return nil }
    }

    static func cgImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Imports an image file as a new icon ("ACB_<name>").
    @discardableResult
    func importIcon(_ url: URL) -> CustomIcon? {
        guard let img = Self.cgImage(url) else { return nil }
        var base = url.deletingPathExtension().lastPathComponent.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        if base.isEmpty { base = "Icon" }
        var name = "ACB_" + base, n = 2
        while project.icons.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { name = "ACB_\(base)\(n)"; n += 1 }
        guard let file = store(img, name: name) else { return nil }
        let icon = CustomIcon(name: name, file: file)
        project.icons.append(icon)
        save()
        return icon
    }

    /// A recoloured copy of an image (hue in degrees, saturation and brightness factors).
    static func recolor(_ img: CGImage, hue: Double, saturation: Double, brightness: Double) -> CGImage? {
        let ci = CIImage(cgImage: img)
        let h = CIFilter(name: "CIHueAdjust", parameters: [kCIInputImageKey: ci, kCIInputAngleKey: hue * .pi / 180])?.outputImage ?? ci
        let c = CIFilter(name: "CIColorControls", parameters: [kCIInputImageKey: h, kCIInputSaturationKey: saturation,
                                                               kCIInputBrightnessKey: (brightness - 1) * 0.5, kCIInputContrastKey: 1])?.outputImage ?? h
        return CIContext().createCGImage(c, from: ci.extent)
    }

    func nextDisplayID(existingMax: Int) -> Int {
        let used = project.looks.map(\.displayID).max() ?? 0
        return max(used + 1, max(100_000, existingMax + 1))
    }

    /// Highest look ID in the client without this patch (other custom patches included).
    func maxDisplayID(chain: MPQChain) -> Int {
        guard let raw = chain.read("DBFilesClient\\ItemDisplayInfo.dbc", excluding: project.patchName), let d = try? DBCFile(data: raw) else { return 0 }
        var m: UInt32 = 0
        for r in 0..<d.recordCount { m = max(m, d.uint(r, 0)) }
        return Int(m)
    }

    /// Other custom patches (patch-4…9, patch-A…Z) that change ItemDisplayInfo: this patch carries a copy of their looks.
    func otherPatches(chain: MPQChain) -> [String] {
        chain.archives.map(\.url.lastPathComponent).filter { name in
            let l = name.lowercased()
            guard l != project.patchName.lowercased(), l.hasPrefix("patch-"), l.hasSuffix(".mpq") else { return false }
            let mid = l.dropFirst(6).dropLast(4)
            guard mid.count == 1, let c = mid.first, ("4"..."9").contains(c) || ("a"..."z").contains(c) else { return false }
            return chain.archives.first { $0.url.lastPathComponent == name }?.contains("DBFilesClient\\ItemDisplayInfo.dbc") == true
        }
    }

    // MARK: Building

    /// ItemDisplayInfo texture fields and where their files live.
    static let bodyRegions: [Int: String] = [15: "ArmUpperTexture", 16: "ArmLowerTexture", 17: "HandTexture", 18: "TorsoUpperTexture",
                                             19: "TorsoLowerTexture", 20: "LegUpperTexture", 21: "LegLowerTexture", 22: "FootTexture"]
    static let modelFolders = ["Weapon", "Shield", "Head", "Shoulder", "Cape", "Quiver", "Ammo"]

    /// Full client path of a texture field's file, given the texture name in the DBC.
    static func texturePath(field: Int, name: String, chain: MPQChain, gender: String = "U") -> String? {
        if let region = bodyRegions[field] {
            let base = "Item\\TextureComponents\\\(region)\\\(name)"
            for g in ["_U", "_M", "_F"] where chain.contains(base + g + ".blp") { return base + g + ".blp" }
            return base + "_\(gender).blp"
        }
        guard field == 3 || field == 4 else { return nil }
        for f in modelFolders where chain.contains("Item\\ObjectComponents\\\(f)\\\(name).blp") { return "Item\\ObjectComponents\\\(f)\\\(name).blp" }
        return nil
    }

    struct Built {
        var files: [(name: String, data: Data)]
        var dbc: Data
        var notes: [String]
    }

    /// Builds the patch's files from the original client data (ignoring an installed copy of this patch).
    func build(chain: MPQChain) throws -> Built {
        let dbcPath = "DBFilesClient\\ItemDisplayInfo.dbc"
        guard let raw = chain.read(dbcPath, excluding: project.patchName), let dbc = try? DBCFile(data: raw) else {
            throw MPQArchive.Failure(message: "ItemDisplayInfo.dbc not found in the client")
        }
        var w = DBCWriter(dbc)
        var files: [(name: String, data: Data)] = []
        var notes: [String] = []
        for icon in project.icons {
            guard let img = Self.cgImage(assets.appendingPathComponent(icon.file)), let blp = BLPWriter.encode(img, maxSize: 64, size: (64, 64)) else {
                notes.append("Icon \(icon.name): image missing"); continue
            }
            files.append(("Interface\\Icons\\\(icon.name).blp", blp))
        }
        for look in project.looks {
            guard var rec = w.record(id: UInt32(look.baseDisplayID)) else { notes.append("\(look.label): base look \(look.baseDisplayID) not found"); continue }
            DBCWriter.set(&rec, 0, UInt32(look.displayID))
            if !look.icon.isEmpty { DBCWriter.set(&rec, 5, w.string(look.icon)) }
            for (key, file) in look.textures {
                guard let field = Int(key), let img = Self.cgImage(assets.appendingPathComponent(file)) else { continue }
                let original = dbc.string(dbc.row(id: UInt32(look.baseDisplayID)) ?? 0, field)
                let newName = "ACB_\(look.displayID)_\(field)"
                // Same size as the texture it replaces (the model's texture layout expects it)
                var size: (Int, Int)?
                if !original.isEmpty, let p = Self.texturePath(field: field, name: original, chain: chain), let d = chain.read(p), let o = BLPImage.decode(d) {
                    size = (o.width, o.height)
                }
                guard let path = Self.texturePath(field: field, name: original.isEmpty ? newName : original, chain: chain)?
                        .replacingOccurrences(of: original.isEmpty ? newName : original, with: newName) else {
                    notes.append("\(look.label): couldn't tell where texture \(field) belongs"); continue
                }
                let finalPath = Self.bodyRegions[field] != nil
                    ? "Item\\TextureComponents\\\(Self.bodyRegions[field]!)\\\(newName)_U.blp" : path
                guard let blp = BLPWriter.encode(img, maxSize: 1024, size: size) else { continue }
                files.append((finalPath, blp))
                DBCWriter.set(&rec, field, w.string(newName))
            }
            w.put(rec)
        }
        let table = w.data()
        if !project.looks.isEmpty { files.insert((dbcPath, table), at: 0) }
        buildCombos(chain: chain, into: &files, notes: &notes)
        if let (_, data) = itemSetTable(chain: chain) { files.append(("DBFilesClient\\ItemSet.dbc", data)) }
        if let c = creatureDisplayTable(chain: chain) {
            files.append(("DBFilesClient\\CreatureDisplayInfo.dbc", c.table.data()))
            files.append(contentsOf: c.files)
        }
        let at = achievementTables(chain: chain)
        if let a = at.achievements { files.append(("DBFilesClient\\Achievement.dbc", a.data())) }
        if let c = at.criteria { files.append(("DBFilesClient\\Achievement_Criteria.dbc", c.data())) }
        if let t = at.titles { files.append(("DBFilesClient\\CharTitles.dbc", t.data())) }
        let ft = factionTables(chain: chain)
        if let f = ft.factions { files.append(("DBFilesClient\\Faction.dbc", f.data())) }
        if let t = ft.templates { files.append(("DBFilesClient\\FactionTemplate.dbc", t.data())) }
        let tx = taxiTables(chain: chain)
        if let n = tx.nodes { files.append(("DBFilesClient\\TaxiNodes.dbc", n.data())) }
        if let p = tx.paths { files.append(("DBFilesClient\\TaxiPath.dbc", p.data())) }
        if let p = tx.pathNodes { files.append(("DBFilesClient\\TaxiPathNode.dbc", p.data())) }
        if let s = skillAbilityTable(chain: chain) { files.append(("DBFilesClient\\SkillLineAbility.dbc", s.data())) }
        if let at = areaTriggerTable(chain: chain) { files.append(("DBFilesClient\\AreaTrigger.dbc", at)) }
        if let t = spellTables(chain: chain) {
            files.append(("DBFilesClient\\Spell.dbc", t.spell.data()))
            if let i = t.icons { files.append(("DBFilesClient\\SpellIcon.dbc", i.data())) }
        }
        return Built(files: files, dbc: table, notes: notes)
    }
}

extension DBCFile {
    /// Record index of an ID (field 0), linear search.
    func row(id: UInt32) -> Int? { (0..<recordCount).first { uint($0, 0) == id } }
}


struct OutfitItem: Codable, Hashable { var item: Int64; var display: Int64; var invType: Int64 }

struct OutfitOverride: Codable, Hashable {
    var race: Int, cls: Int, gender: Int
    var items: [OutfitItem]

    /// Writes the items into a CharStartOutfit record (unused slots -1).
    func apply(to rec: inout Data) {
        for i in 0..<24 {
            let it = i < items.count ? items[i] : nil
            DBCWriter.set(&rec, 2 + i, UInt32(bitPattern: Int32(it?.item ?? -1)))
            DBCWriter.set(&rec, 26 + i, UInt32(bitPattern: Int32(it?.display ?? -1)))
            DBCWriter.set(&rec, 50 + i, UInt32(bitPattern: Int32(it?.invType ?? -1)))
        }
    }

    func matches(_ rec: Data) -> Bool {
        let p = DBCWriter.u32(rec, 1)
        return Int(p & 0xFF) == race && Int((p >> 8) & 0xFF) == cls && Int((p >> 16) & 0xFF) == gender
    }
}


/// An item set: name, up to 17 pieces and up to 8 bonuses (spell at a number of pieces).
struct CustomItemSet: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    var items: [Int]
    var bonuses: [Bonus]
    var requiredSkill = 0, requiredSkillRank = 0
    struct Bonus: Codable, Hashable { var spell: Int; var pieces: Int }

    /// ItemSet.dbc record (fields: 0 ID, 1–16 name, 17 name flags, 18–34 items, 35–42 spells, 43–50 pieces, 51–52 skill).
    func record(in w: inout DBCWriter) -> Data {
        var rec = w.record(id: UInt32(id)) ?? {
            var r = Data(count: w.recordSize)
            if let any = w.allRecords.first { DBCWriter.set(&r, 17, DBCWriter.u32(any, 17)) }
            return r
        }()
        DBCWriter.set(&rec, 0, UInt32(id))
        let name = w.string(self.name)
        for i in 1...16 { DBCWriter.set(&rec, i, name) }
        for i in 0..<17 { DBCWriter.set(&rec, 18 + i, i < items.count ? UInt32(items[i]) : 0) }
        for i in 0..<8 {
            DBCWriter.set(&rec, 35 + i, i < bonuses.count ? UInt32(bonuses[i].spell) : 0)
            DBCWriter.set(&rec, 43 + i, i < bonuses.count ? UInt32(bonuses[i].pieces) : 0)
        }
        DBCWriter.set(&rec, 51, UInt32(requiredSkill)); DBCWriter.set(&rec, 52, UInt32(requiredSkillRank))
        return rec
    }
}

extension ClientPatch {
    /// ItemSet.dbc with the project's sets, and the writer (for server rows). nil when there are none.
    func itemSetTable(chain: MPQChain) -> (DBCWriter, Data)? {
        let sets = project.itemSets ?? []
        guard !sets.isEmpty, let d = chain.read("DBFilesClient\\ItemSet.dbc", excluding: project.patchName), let f = try? DBCFile(data: d) else { return nil }
        var w = DBCWriter(f)
        for s in sets { let r = s.record(in: &w); w.put(r) }
        return (w, w.data())
    }
}


struct PatchVersion: Codable, Hashable {
    var version: Int
    var date: Date
    var summary: String
    var notes: String
}

extension ClientPatch {
    var version: Int { project.history?.last?.version ?? 0 }

    /// Identifies the content (not the history), to tell whether a rebuild is needed.
    var fingerprint: String {
        var p = project
        p.history = nil; p.builtFingerprint = nil; p.draftNotes = nil
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        let data = (try? enc.encode(p)) ?? Data()
        var h: UInt64 = 0xcbf29ce484222325
        for b in data { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    var hasUnbuiltChanges: Bool { !project.isEmpty && project.builtFingerprint != fingerprint }

    /// What the patch contains, in a line.
    var contentSummary: String {
        let p = project
        let parts: [(Int, String)] = [(p.icons.count, "icon"), (p.looks.count, "item look"), ((p.spells ?? []).count, "spell"),
                                      ((p.itemSets ?? []).count, "item set"), ((p.combos ?? []).count, "race/class combination"),
                                      ((p.outfits ?? []).count, "start outfit"), ((p.areaTriggers ?? []).count, "area trigger"),
                                      ((p.creatureLooks ?? []).count, "creature look"), ((p.mounts ?? []).count, "mount or pet"),
                                      ((p.achievements ?? []).count, "achievement"), ((p.titles ?? []).count, "title"),
                                      ((p.taxiNodes ?? []).count, "flight point"), ((p.taxiPaths ?? []).count, "flight route"),
                                      ((p.factions ?? []).count, "faction")]
        return parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: ", ")
    }

    /// After a successful build: a new version when the content changed.
    func markBuilt(notes: String) {
        let fp = fingerprint
        guard project.builtFingerprint != fp else { return }
        var h = project.history ?? []
        h.append(PatchVersion(version: version + 1, date: Date(), summary: contentSummary, notes: notes))
        project.history = h
        project.builtFingerprint = fp
        project.draftNotes = nil
        save()
    }

    /// A small text file inside the patch: which version it is.
    func infoFile(nextVersion: Int, notes: String) -> (name: String, data: Data) {
        let text = "AzerothCore Builder client patch \(project.patchName)\nVersion \(nextVersion) · \(Date().formatted(date: .long, time: .omitted))\n\(contentSummary)\n\n\(notes)\n"
        return ("ACB_PatchInfo.txt", Data(text.utf8))
    }

    /// "What's new" for players, newest first (Markdown).
    var playerNotes: String {
        var out = "# \(project.patchName) — what's new\n\nCopy **\(project.patchName)** into your `World of Warcraft/Data` folder (replace the old one) and restart the game.\n"
        for v in (project.history ?? []).reversed() {
            out += "\n## Version \(v.version) — \(v.date.formatted(date: .long, time: .omitted))\n"
            if !v.notes.isEmpty { out += "\n\(v.notes)\n" }
            out += "\n_Contains: \(v.summary)_\n"
        }
        return out
    }
}
