import Foundation

/// Spells, skills and talents from the client's DBC files (3.3.5a, build 12340). Read-only.
final class SpellBook: @unchecked Sendable {
    struct Effect: Sendable {
        var type: Int, aura: Int
        var basePoints: Int, dieSides: Int
        var targetA: Int, targetB: Int, radiusIndex: Int
        var amplitude: Int, chainTargets: Int
        var itemType: Int, misc: Int, miscB: Int, triggerSpell: Int
        var pointsPerCombo: Float, multipleValue: Float

        /// What $s shows: "bp+1" or "min to max"
        var valueText: String {
            let lo = basePoints + 1, hi = basePoints + max(dieSides, 1)
            return hi > lo ? "\(abs(lo)) to \(abs(hi))" : "\(abs(lo))"
        }
        var value: Int { basePoints + 1 }
    }

    struct Spell: Sendable, Identifiable {
        let id: Int
        var name = "", rank = "", description = "", tooltip = ""
        var iconID = 0, schoolMask = 0, family = 0
        var castTimeIndex = 0, durationIndex = 0, rangeIndex = 0
        var recovery = 0, categoryRecovery = 0
        var powerType = 0, manaCost = 0, manaCostPct = 0
        var spellLevel = 0, baseLevel = 0, maxLevel = 0
        var procChance = 0, procCharges = 0, stackAmount = 0, maxTargets = 0
        var attributes = 0, mechanic = 0, dispel = 0, dmgClass = 0
        var effects: [Effect] = []
        var reagents: [(item: Int, count: Int)] = []
        var totems: [Int] = []

        var fullName: String { rank.isEmpty ? name : "\(name) (\(rank))" }
        /// Items this spell creates (Create Item effects)
        var createdItems: [Int] { effects.filter { ($0.type == 24 || $0.type == 157) && $0.itemType > 0 }.map(\.itemType) }
    }

    struct Skill: Sendable, Identifiable {
        let id: Int
        var category: Int, name: String, description: String, iconID: Int
    }

    struct SkillAbility: Sendable {
        var skill: Int, spell: Int, raceMask: Int, classMask: Int
        var reqSkill: Int, trivialHigh: Int, trivialLow: Int, learnOnGetSkill: Int, supersededBy: Int
    }

    struct TalentTab: Sendable, Identifiable {
        let id: Int
        var name: String, iconID: Int, classMask: Int, petMask: Int, order: Int, background: String
    }

    struct Talent: Sendable, Identifiable {
        let id: Int
        var tab: Int, row: Int, col: Int, ranks: [Int], dependsOn: Int, dependsRank: Int
    }

    private(set) var spells: [Int: Spell] = [:]
    /// Spell IDs sorted by name, for lists
    private(set) var sortedIDs: [Int] = []
    private(set) var castTimes: [Int: Int] = [:]      // ms
    private(set) var durations: [Int: Int] = [:]      // ms (-1 = until cancelled)
    private(set) var ranges: [Int: (min: Float, max: Float, name: String)] = [:]
    private(set) var radii: [Int: Float] = [:]
    private(set) var iconPaths: [Int: String] = [:]
    private(set) var skills: [Int: Skill] = [:]
    private(set) var abilities: [SkillAbility] = []
    private(set) var abilitiesBySkill: [Int: [SkillAbility]] = [:]
    private(set) var skillsBySpell: [Int: [Int]] = [:]
    private(set) var talentTabs: [TalentTab] = []
    private(set) var talents: [Talent] = []
    private(set) var talentBySpell: [Int: Talent] = [:]

    /// Vendor prices beyond gold (ItemExtendedCost.dbc): honor, arena points, items
    struct ExtendedCost: Sendable, Identifiable {
        let id: Int
        var honor: Int, arena: Int, rating: Int
        var items: [(item: Int, count: Int)]
    }
    private(set) var extendedCosts: [Int: ExtendedCost] = [:]

    static func load(chain: MPQChain) -> SpellBook? {
        func open(_ n: String) -> DBCFile? { chain.read("DBFilesClient\\" + n).flatMap { try? DBCFile(data: $0) } }
        guard let f = open("Spell.dbc") else { return nil }
        let b = SpellBook()
        func i(_ r: Int, _ c: Int) -> Int { Int(Int32(bitPattern: f.uint(r, c))) }
        func fl(_ r: Int, _ c: Int) -> Float { Float(bitPattern: f.uint(r, c)) }
        var all: [Int: Spell] = [:]
        all.reserveCapacity(f.recordCount)
        for r in 0..<f.recordCount {
            let s = makeSpell(int: { i(r, $0) }, float: { fl(r, $0) }, string: { f.localized(r, $0) })
            all[s.id] = s
        }
        b.spells = all
        b.sortedIDs = all.values.filter { !$0.name.isEmpty }
            .sorted { $0.name == $1.name ? $0.id < $1.id : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map(\.id)

        if let d = open("SpellCastTimes.dbc") { for r in 0..<d.recordCount { b.castTimes[Int(d.uint(r, 0))] = Int(Int32(bitPattern: d.uint(r, 1))) } }
        if let d = open("SpellDuration.dbc") { for r in 0..<d.recordCount { b.durations[Int(d.uint(r, 0))] = Int(Int32(bitPattern: d.uint(r, 1))) } }
        if let d = open("SpellRange.dbc") {
            for r in 0..<d.recordCount {
                b.ranges[Int(d.uint(r, 0))] = (Float(bitPattern: d.uint(r, 1)), Float(bitPattern: d.uint(r, 3)), d.localized(r, 6))
            }
        }
        if let d = open("SpellRadius.dbc") { for r in 0..<d.recordCount { b.radii[Int(d.uint(r, 0))] = Float(bitPattern: d.uint(r, 1)) } }
        if let d = open("SpellIcon.dbc") { for r in 0..<d.recordCount { b.iconPaths[Int(d.uint(r, 0))] = d.string(r, 1) } }
        if let d = open("SkillLine.dbc") {
            for r in 0..<d.recordCount {
                let id = Int(d.uint(r, 0))
                b.skills[id] = Skill(id: id, category: Int(d.uint(r, 1)), name: d.localized(r, 3), description: d.localized(r, 20), iconID: Int(d.uint(r, 37)))
            }
        }
        if let d = open("SkillLineAbility.dbc") {
            for r in 0..<d.recordCount {
                let a = SkillAbility(skill: Int(d.uint(r, 1)), spell: Int(d.uint(r, 2)), raceMask: Int(d.uint(r, 3)), classMask: Int(d.uint(r, 4)),
                                     reqSkill: Int(d.uint(r, 7)), trivialHigh: Int(d.uint(r, 10)), trivialLow: Int(d.uint(r, 11)),
                                     learnOnGetSkill: Int(d.uint(r, 9)), supersededBy: Int(d.uint(r, 8)))
                b.abilities.append(a)
                b.abilitiesBySkill[a.skill, default: []].append(a)
                b.skillsBySpell[a.spell, default: []].append(a.skill)
            }
        }
        if let d = open("ItemExtendedCost.dbc") {
            for r in 0..<d.recordCount {
                let id = Int(d.uint(r, 0))
                var items: [(Int, Int)] = []
                for k in 0..<5 where d.uint(r, 4 + k) > 0 { items.append((Int(d.uint(r, 4 + k)), Int(d.uint(r, 9 + k)))) }
                b.extendedCosts[id] = ExtendedCost(id: id, honor: Int(d.uint(r, 1)), arena: Int(d.uint(r, 2)), rating: Int(d.uint(r, 14)), items: items)
            }
        }
        if let d = open("TalentTab.dbc") {
            for r in 0..<d.recordCount {
                b.talentTabs.append(TalentTab(id: Int(d.uint(r, 0)), name: d.localized(r, 1), iconID: Int(d.uint(r, 18)),
                                              classMask: Int(d.uint(r, 20)), petMask: Int(d.uint(r, 21)), order: Int(d.uint(r, 22)),
                                              background: d.string(r, 23)))
            }
        }
        if let d = open("Talent.dbc") {
            for r in 0..<d.recordCount {
                let t = Talent(id: Int(d.uint(r, 0)), tab: Int(d.uint(r, 1)), row: Int(d.uint(r, 2)), col: Int(d.uint(r, 3)),
                               ranks: (4...8).map { Int(d.uint(r, $0)) }.filter { $0 > 0 },
                               dependsOn: Int(d.uint(r, 13)), dependsRank: Int(d.uint(r, 16)))
                b.talents.append(t)
                for s in t.ranks { b.talentBySpell[s] = t }
            }
        }
        return b
    }

    /// A spell from its Spell.dbc fields (the client file, or an edited copy of a record).
    static func makeSpell(int i: (Int) -> Int, float fl: (Int) -> Float, string str: (Int) -> String) -> Spell {
        var s = Spell(id: i(0))
        s.name = str(136); s.rank = str(153)
        s.description = str(170); s.tooltip = str(187)
        s.attributes = i(4); s.dispel = i(2); s.mechanic = i(3)
        s.castTimeIndex = i(28); s.recovery = i(29); s.categoryRecovery = i(30)
        s.procChance = i(35); s.procCharges = i(36)
        s.maxLevel = i(37); s.baseLevel = i(38); s.spellLevel = i(39)
        s.durationIndex = i(40); s.powerType = i(41); s.manaCost = i(42)
        s.rangeIndex = i(46); s.stackAmount = i(49)
        s.totems = [i(50), i(51)].filter { $0 > 0 }
        for k in 0..<8 where i(52 + k) > 0 { s.reagents.append((i(52 + k), max(1, i(60 + k)))) }
        for e in 0..<3 where i(71 + e) != 0 {
            s.effects.append(Effect(type: i(71 + e), aura: i(95 + e), basePoints: i(80 + e), dieSides: i(74 + e),
                                    targetA: i(86 + e), targetB: i(89 + e), radiusIndex: i(92 + e),
                                    amplitude: i(98 + e), chainTargets: i(104 + e), itemType: i(107 + e),
                                    misc: i(110 + e), miscB: i(113 + e), triggerSpell: i(116 + e),
                                    pointsPerCombo: fl(119 + e), multipleValue: fl(101 + e)))
        }
        s.iconID = i(133); s.manaCostPct = i(204); s.family = i(208)
        s.maxTargets = i(212); s.dmgClass = i(213); s.schoolMask = i(225)
        return s
    }

    func spell(_ id: Int) -> Spell? { spells[id] }
    func iconPath(spell id: Int) -> String { iconPaths[spells[id]?.iconID ?? 0] ?? "" }
    func iconPath(icon id: Int) -> String { iconPaths[id] ?? "" }

    // MARK: Text

    static func timeText(ms: Int) -> String {
        if ms <= 0 { return "" }
        let s = Double(ms) / 1000
        if s >= 3600 { return String(format: s.truncatingRemainder(dividingBy: 3600) == 0 ? "%.0f hr" : "%.1f hr", s / 3600) }
        if s >= 60 { return String(format: s.truncatingRemainder(dividingBy: 60) == 0 ? "%.0f min" : "%.1f min", s / 60) }
        return s == s.rounded() ? "\(Int(s)) sec" : String(format: "%.1f sec", s)
    }

    func castText(_ s: Spell) -> String {
        let ms = castTimes[s.castTimeIndex] ?? 0
        return ms <= 0 ? "Instant" : "\(Self.timeText(ms: ms)) cast"
    }

    func durationMS(_ s: Spell) -> Int { durations[s.durationIndex] ?? 0 }

    func rangeText(_ s: Spell) -> String? {
        guard let r = ranges[s.rangeIndex], r.max > 0 else { return nil }
        if r.max >= 50000 { return "Unlimited range" }
        if r.min > 0 { return "\(Int(r.min))-\(Int(r.max)) yd range" }
        return r.max <= 5 ? "Melee Range" : "\(Int(r.max)) yd range"
    }

    func costText(_ s: Spell) -> String? {
        let names = [0: "Mana", 1: "Rage", 2: "Focus", 3: "Energy", 5: "Runes", 6: "Runic Power"]
        if s.manaCostPct > 0 { return "\(s.manaCostPct)% of base \(names[s.powerType] ?? "power")" }
        guard s.manaCost > 0 else { return nil }
        let v = (s.powerType == 1 || s.powerType == 6) ? s.manaCost / 10 : s.manaCost
        return "\(v) \(names[s.powerType] ?? "Power")"
    }

    static let schools: [(Int, String)] = [(1, "Physical"), (2, "Holy"), (4, "Fire"), (8, "Nature"), (16, "Frost"), (32, "Shadow"), (64, "Arcane")]
    static func schoolText(_ mask: Int) -> String {
        let n = schools.filter { mask & $0.0 != 0 }.map(\.1)
        return n.isEmpty ? "—" : n.joined(separator: ", ")
    }

    static let families: [Int: String] = [3: "Mage", 4: "Warrior", 5: "Warlock", 6: "Priest", 7: "Druid", 8: "Rogue", 9: "Hunter",
                                          10: "Paladin", 11: "Shaman", 15: "Death Knight", 17: "Pet", 13: "Potion"]

    /// The spell's description with $-variables filled in ($s1, $d, $o1, $t1, $a1, $h, $n, $u, $x1, $m1 …,
    /// also from other spells: $12345s1), plus $l / $g choices.
    func describe(_ s: Spell, tooltip: Bool = false) -> String { describe(s, base: s, tooltip: tooltip) }

    /// `s` gives the text, `base` the numbers (for formulas, whose text is a fragment of `base`'s description).
    private func describe(_ textSpell: Spell, base s: Spell, tooltip: Bool = false) -> String {
        let text = tooltip && !textSpell.tooltip.isEmpty ? textSpell.tooltip : textSpell.description
        guard text.contains("$") else { return text }
        var out = ""
        let c = Array(text)
        var i = 0
        func readInt() -> Int? {
            var j = i, v = 0, any = false
            while j < c.count, let d = c[j].wholeNumberValue { v = v * 10 + d; j += 1; any = true }
            if any { i = j; return v }
            return nil
        }
        while i < c.count {
            guard c[i] == "$", i + 1 < c.count else { out.append(c[i]); i += 1; continue }
            i += 1
            // $<name>: a description variable (SpellDescriptionVariables.dbc), not resolved
            if c[i] == "<" {
                while i < c.count && c[i] != ">" { i += 1 }
                i += 1
                out += "X"
                continue
            }
            // ${ formula }: fill in the variables, then calculate ($<name> description variables count as 1)
            if c[i] == "{" {
                var j = i + 1, depth = 1, inner = ""
                while j < c.count {
                    if c[j] == "{" { depth += 1 } else if c[j] == "}" { depth -= 1; if depth == 0 { break } }
                    inner.append(c[j]); j += 1
                }
                i = min(c.count, j + 1)
                var expr = inner
                while let r = expr.range(of: #"\$<[^>]*>"#, options: .regularExpression) { expr.replaceSubrange(r, with: "1") }
                expr = describe(Spell(id: s.id, description: expr, iconID: 0), base: s)
                if let v = Self.evaluate(expr) {
                    out += abs(v - v.rounded()) < 0.05 ? String(Int(v.rounded())) : String(format: "%.1f", v)
                } else {
                    out += "X"
                }
                continue
            }
            // $/1000;s1 or $*2;s1 → apply the factor
            var factor: Double = 1
            if c[i] == "/" || c[i] == "*" {
                let op = c[i]; i += 1
                if let n = readInt() { factor = op == "/" ? 1 / Double(n) : Double(n) }
                if i < c.count && c[i] == ";" { i += 1 }
            }
            let other = readInt()
            guard i < c.count else { break }
            let code = Character(c[i].lowercased()); i += 1
            let target = other.flatMap { spells[$0] } ?? s
            // $l singular:plural; and $g male:female;
            if code == "l" || code == "g" {
                var j = i, part = ""
                while j < c.count && c[j] != ";" { part.append(c[j]); j += 1 }
                i = min(c.count, j + 1)
                let opts = part.split(separator: ":", omittingEmptySubsequences: false)
                out += String(code == "l" ? (opts.last ?? "") : (opts.first ?? ""))
                continue
            }
            let idx = (i < c.count ? c[i].wholeNumberValue : nil)
            let eff: Effect? = {
                guard let n = idx, n >= 1, n <= 3 else { return target.effects.first }
                return n <= target.effects.count ? target.effects[n - 1] : nil
            }()
            if idx != nil && "smotaxbeqi".contains(code) { i += 1 }
            func num(_ v: Double) -> String {
                let x = abs(v * factor)
                return x == x.rounded() ? String(Int(x)) : String(format: "%.1f", x)
            }
            switch code {
            case "s": out += factor == 1 ? (eff?.valueText ?? "X") : num(Double(eff?.value ?? 0))
            case "m": out += num(Double(eff?.value ?? 0))
            case "d": out += Self.timeText(ms: durationMS(target)).isEmpty ? "until cancelled" : Self.timeText(ms: durationMS(target))
            case "t": out += eff.map { num(Double($0.amplitude) / 1000) } ?? "X"
            case "o":
                if let e = eff, e.amplitude > 0 { out += num(Double(e.value) * Double(durationMS(target)) / Double(e.amplitude)) } else { out += "X" }
            case "a": out += eff.map { num(Double(radii[$0.radiusIndex] ?? 0)) } ?? "X"
            case "x": out += eff.map { String($0.chainTargets) } ?? "X"
            case "b": out += eff.map { num(Double($0.pointsPerCombo)) } ?? "X"
            case "e": out += eff.map { String(format: "%.1f", $0.multipleValue) } ?? "X"
            case "h": out += String(target.procChance)
            case "n": out += String(target.procCharges)
            case "u": out += String(target.stackAmount)
            case "i": out += String(target.maxTargets)
            case "r": out += rangeText(target) ?? ""
            case "q": out += eff.map { String($0.misc) } ?? "X"
            default: out += "$" + String(code)
            }
        }
        return out
    }

    /// + - * / and parentheses; nil if it isn't a plain calculation.
    static func evaluate(_ text: String) -> Double? {
        let chars = Array(text.replacingOccurrences(of: " ", with: ""))
        var i = 0
        func number() -> Double? {
            var t = ""
            while i < chars.count, chars[i].isNumber || chars[i] == "." { t.append(chars[i]); i += 1 }
            return Double(t)
        }
        func factor() -> Double? {
            guard i < chars.count else { return nil }
            if chars[i] == "-" { i += 1; return factor().map { -$0 } }
            if chars[i] == "(" {
                i += 1
                let v = expression()
                if i < chars.count && chars[i] == ")" { i += 1 }
                return v
            }
            return number()
        }
        func term() -> Double? {
            guard var v = factor() else { return nil }
            while i < chars.count, chars[i] == "*" || chars[i] == "/" {
                let op = chars[i]; i += 1
                guard let r = factor() else { return nil }
                v = op == "*" ? v * r : (r == 0 ? 0 : v / r)
            }
            return v
        }
        func expression() -> Double? {
            guard var v = term() else { return nil }
            while i < chars.count, chars[i] == "+" || chars[i] == "-" {
                let op = chars[i]; i += 1
                guard let r = term() else { return nil }
                v = op == "+" ? v + r : v - r
            }
            return v
        }
        let v = expression()
        return i == chars.count ? v : nil
    }

    static let effectNames: [Int: String] = [
        1: "Instakill", 2: "School Damage", 3: "Dummy", 5: "Teleport", 6: "Apply Aura", 8: "Power Drain", 9: "Health Leech",
        10: "Heal", 11: "Bind", 16: "Quest Complete", 17: "Weapon Damage (no school)", 18: "Resurrect", 19: "Extra Attacks",
        24: "Create Item", 25: "Weapon", 27: "Persistent Area Aura", 28: "Summon", 30: "Energize", 31: "Weapon % Damage",
        33: "Open Lock", 35: "Area Aura (party)", 36: "Learn Spell", 38: "Dispel", 41: "Jump", 42: "Jump (destination)",
        44: "Skill Step", 47: "Trade Skill", 50: "Summon Object", 53: "Enchant Item", 54: "Enchant Item (temporary)",
        56: "Summon Pet", 57: "Learn Pet Spell", 58: "Weapon Damage", 59: "Create Random Item", 62: "Power Burn", 63: "Threat",
        64: "Trigger Spell", 67: "Heal Max Health", 68: "Interrupt Cast", 74: "Apply Glyph", 77: "Script Effect",
        80: "Add Combo Points", 85: "Summon Player", 86: "Activate Object", 94: "Self Resurrect", 95: "Skinning", 96: "Charge",
        98: "Knock Back", 99: "Disenchant", 101: "Feed Pet", 108: "Dispel Mechanic", 113: "Resurrect", 118: "Skill",
        119: "Area Aura (pet)", 121: "Normalized Weapon Damage", 123: "Send Taxi", 124: "Pull Towards", 127: "Prospecting",
        128: "Area Aura (friends)", 129: "Area Aura (enemies)", 136: "Heal %", 137: "Energize %", 140: "Force Cast",
        142: "Trigger Spell (with value)", 143: "Area Aura (owner)", 155: "Titan's Grip", 157: "Create Item", 158: "Milling",
    ]

    static let auraNames: [Int: String] = [
        3: "Periodic Damage", 4: "Dummy", 5: "Confuse", 6: "Charm", 7: "Fear", 8: "Periodic Heal", 10: "Threat",
        11: "Taunt", 12: "Stun", 13: "Damage Done", 14: "Damage Taken", 15: "Damage Shield", 16: "Stealth", 18: "Invisibility",
        20: "Periodic Heal %", 22: "Resistance", 23: "Periodic Trigger Spell", 24: "Periodic Energize", 25: "Pacify",
        26: "Root", 27: "Silence", 29: "Stat", 30: "Skill", 31: "Increase Speed", 32: "Increase Mounted Speed",
        33: "Decrease Speed", 34: "Increase Health", 35: "Increase Energy", 36: "Shapeshift", 42: "Proc Trigger Spell",
        43: "Proc Trigger Damage", 44: "Track Creatures", 47: "Parry %", 49: "Dodge %", 52: "Crit %", 53: "Periodic Leech",
        56: "Transform", 57: "Spell Crit %", 60: "Pacify Silence", 61: "Scale", 65: "Casting Speed", 69: "Absorb Damage",
        74: "Reflect Spells", 77: "Mechanic Immunity", 78: "Mounted", 79: "Damage Done %", 85: "Power Regen",
        87: "Damage Taken %", 89: "Periodic Damage %", 99: "Attack Power", 101: "Resistance %", 107: "Flat Spell Modifier",
        108: "% Spell Modifier", 118: "Healing Taken %", 129: "Speed (always)", 133: "Health %", 135: "Healing Done",
        137: "Total Stat %", 138: "Melee Haste", 142: "Base Resistance %", 189: "Rating", 201: "Fly", 206: "Flight Speed",
        226: "Periodic Dummy", 227: "Periodic Trigger Spell (value)", 231: "Proc Trigger Spell (value)",
    ]

    static let targetNames: [Int: String] = [
        1: "Self", 5: "Pet", 6: "Enemy target", 7: "Units in area", 8: "Area around target", 15: "Enemies around point",
        16: "Enemies around target", 18: "Destination", 20: "Party around caster", 21: "Friendly target", 22: "Around caster",
        24: "Enemies in cone", 25: "Any target", 27: "Pet's master", 28: "Enemies around destination", 30: "Allies around caster",
        31: "Allies around target", 33: "Party around target", 38: "Nearby creature", 45: "Chain of allies", 53: "At target",
        57: "Party / raid member", 87: "At caster",
    ]
}
