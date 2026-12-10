import SwiftUI

/// What a creature does in a fight, read from its SmartAI and spell list: casts grouped by when they happen,
/// and a timeline of the first minute of combat.
struct AbilitiesView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    @State private var templateSpells: [Int64] = []
    @State private var seconds: Double = 60

    struct Ability: Identifiable {
        let id = UUID()
        var when: String
        var group: Int          // sort order of `when`
        var action: Int64, value: Int64
        var target: String
        var chance: Int64, phase: Int64
        var first: ClosedRange<Double>?, repeatEvery: ClosedRange<Double>?
        var comment: String
    }

    private var abilities: [Ability] {
        guard let smart = model.smart else { return [] }
        return smart.rows(for: smart.mainKey).compactMap { r in
            func i(_ c: String) -> Int64 { r.values[c]?.int ?? 0 }
            let ev = i("event_type"), act = i("action_type")
            guard [11, 85, 86, 75, 1, 12, 22].contains(act) else { return nil }
            let p = (1...4).map { Double(i("event_param\($0)")) / 1000 }
            let (when, group): (String, Int) = {
                switch ev {
                case 0: return ("In combat", 1)
                case 1: return ("Out of combat", 0)
                case 2: return ("At \(i("event_param1"))–\(i("event_param2")) % health", 2)
                case 4: return ("On pull", 0)
                case 6: return ("On death", 4)
                case 7: return ("On evade (reset)", 4)
                case 9: return ("When the target is \(i("event_param1"))–\(i("event_param2")) yd away", 2)
                case 13: return ("When the target casts", 3)
                case 14: return ("When an ally is hurt", 3)
                case 16: return ("When an ally lacks the buff", 3)
                case 25: return ("On reset", 4)
                case 8: return ("When hit by a spell", 3)
                case 5: return ("On killing a player", 4)
                default: return ("Event \(ev)", 5)
                }
            }()
            var first: ClosedRange<Double>?, rep: ClosedRange<Double>?
            if ev == 0 || ev == 1 { first = min(p[0], p[1])...max(p[0], p[1]); if p[2] > 0 || p[3] > 0 { rep = min(p[2], p[3])...max(p[2], p[3]) } }
            if ev == 2 || ev == 9 || ev == 13 || ev == 14 { if p[2] > 0 || p[3] > 0 { rep = min(p[2], p[3])...max(p[2], p[3]) } }
            return Ability(when: when, group: group, action: act, value: i("action_param1"), target: Self.target(i("target_type")),
                           chance: i("event_chance"), phase: i("event_phase_mask"), first: first, repeatEvery: rep,
                           comment: r.values["comment"]?.string ?? "")
        }
        .sorted { ($0.group, $0.when) < ($1.group, $1.when) }
    }

    static func target(_ t: Int64) -> String {
        [1: "self", 2: "current target", 3: "second on threat", 4: "last on threat", 5: "a random enemy", 6: "a random enemy (not the tank)",
         7: "the invoker", 9: "nearby creatures", 11: "nearby creatures", 12: "stored targets", 17: "players in range", 18: "players in range",
         19: "the closest creature", 21: "the closest player", 24: "everyone on the threat list", 25: "the closest enemy", 26: "the closest ally"][t] ?? "target type \(t)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                let list = abilities
                if !model.value("ScriptName").string.isEmpty {
                    Label("Also has a C++ script (\(model.value("ScriptName").string)): what it does isn't shown here.", systemImage: "curlybraces")
                        .font(.callout).foregroundStyle(.orange)
                }
                if list.isEmpty && templateSpells.isEmpty {
                    EmptyStateView(symbol: "bolt.slash", title: "No abilities",
                                   message: "This creature only melees. Give it spells with SmartAI (\"Cast Spell\" in combat) on the SmartAI tab.")
                }
                if let book = app.spellBook {
                    let timed = list.filter { $0.group == 1 && $0.first != nil && [11, 85, 86, 75].contains($0.action) }
                    if !timed.isEmpty { timeline(timed, book) }
                    ForEach(Array(Dictionary(grouping: list, by: \.when).sorted { ($0.value[0].group, $0.key) < ($1.value[0].group, $1.key) }), id: \.key) { when, items in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(when.uppercased()).font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                            ForEach(items) { a in abilityRow(a, book) }
                        }
                    }
                    if !templateSpells.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("SPELL LIST (creature_template_spell)").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                            Text("Used when players control it (vehicles, mind control) and by some scripts.").font(.caption).foregroundStyle(Wow.muted)
                            FlowLayout(spacing: 12) { ForEach(templateSpells, id: \.self) { SpellLink(book: book, id: Int($0), iconSize: 22) } }
                        }
                    }
                } else {
                    ProgressView("Reading spells from the client…")
                }
            }
            .padding(18)
        }
        .task(id: model.saveCount) {
            await app.ensureSpellBook()
            guard let db = app.db else { return }
            templateSpells = ((try? await db.query("SELECT `Spell` FROM `creature_template_spell` WHERE `CreatureID` = \(model.recordID) AND `Spell` > 0 ORDER BY `Index`"))?.rows ?? []).compactMap { $0[0].int }
        }
    }

    private func abilityRow(_ a: Ability, _ book: SpellBook) -> some View {
        HStack(spacing: 10) {
            switch a.action {
            case 11, 85, 86: Text(a.action == 85 ? "Casts on itself" : "Casts").foregroundStyle(Wow.muted); SpellLink(book: book, id: Int(a.value), iconSize: 22)
            case 75: Text("Applies").foregroundStyle(Wow.muted); SpellLink(book: book, id: Int(a.value), iconSize: 22)
            case 1:
                Text("Says").foregroundStyle(Wow.muted)
                Text("“\(text(group: a.value))”").foregroundStyle(Wow.cream).lineLimit(1)
            case 12: Text("Summons").foregroundStyle(Wow.muted); EntityLink(kind: .creature, id: a.value)
            case 22: Text("Switches to phase \(a.value)").foregroundStyle(Wow.cream)
            default: Text("Action \(a.action)").foregroundStyle(Wow.cream)
            }
            if [11, 86, 75].contains(a.action) { Text("on \(a.target)").foregroundStyle(Wow.muted) }
            Spacer(minLength: 8)
            if let f = a.first, a.group <= 1 { Text("first after \(range(f))").font(.caption).foregroundStyle(Wow.muted) }
            if let r = a.repeatEvery { Text("every \(range(r))").font(.caption).foregroundStyle(Wow.goldSoft) }
            if a.chance > 0 && a.chance < 100 { Text("\(a.chance) %").font(.caption).foregroundStyle(Wow.muted) }
            if a.phase > 0 { Badge(text: "PHASE \(a.phase)", color: .purple) }
        }
        .padding(.vertical, 4).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.22)))
        .help(a.comment)
    }

    private func text(group: Int64) -> String {
        let rows = model.related["texts"]?.rows ?? []
        return rows.first { ($0.values.first { $0.key.caseInsensitiveCompare("GroupID") == .orderedSame }?.value.int ?? -1) == group }?
            .values.first { $0.key.caseInsensitiveCompare("Text") == .orderedSame }?.value.string ?? "text group \(group)"
    }

    private func range(_ r: ClosedRange<Double>) -> String {
        func f(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v) }
        return r.lowerBound == r.upperBound ? "\(f(r.lowerBound)) s" : "\(f(r.lowerBound))–\(f(r.upperBound)) s"
    }

    /// The first `seconds` of combat: when each repeating cast happens (average timings, ranges shaded).
    private func timeline(_ list: [Ability], _ book: SpellBook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("FIRST \(Int(seconds)) SECONDS OF COMBAT").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                Spacer()
                Picker("", selection: $seconds) { Text("30 s").tag(30.0); Text("60 s").tag(60.0); Text("2 min").tag(120.0); Text("5 min").tag(300.0) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 220)
            }
            ForEach(list) { a in
                HStack(spacing: 8) {
                    SpellLink(book: book, id: Int(a.value), iconSize: 20).frame(width: 210, alignment: .leading)
                    GeometryReader { g in
                        let w = g.size.width
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.05))
                            ForEach(casts(a), id: \.self) { t in
                                if t.upperBound <= seconds {
                                    let x0 = w * t.lowerBound / seconds, x1 = max(x0 + 3, w * t.upperBound / seconds)
                                    RoundedRectangle(cornerRadius: 2).fill(Wow.goldSoft.opacity(0.35)).frame(width: x1 - x0, height: 16).offset(x: x0)
                                    Rectangle().fill(Wow.gold).frame(width: 2, height: 18).offset(x: w * (t.lowerBound + t.upperBound) / 2 / seconds)
                                }
                            }
                        }
                    }
                    .frame(height: 20)
                }
            }
            HStack {
                Text("").frame(width: 210)
                GeometryReader { g in
                    ForEach(Array(stride(from: 0.0, through: seconds, by: seconds / 6)), id: \.self) { t in
                        Text(t >= 60 ? "\(Int(t / 60))m\(Int(t) % 60 > 0 ? "\(Int(t) % 60)" : "")" : "\(Int(t))s").font(.caption2).foregroundStyle(Wow.muted)
                            .offset(x: g.size.width * t / seconds - 8)
                    }
                }
                .frame(height: 14)
            }
            Text("Gold lines: average time of each cast; shaded: the possible range. Casting time and the creature's other actions shift these a little.")
                .font(.caption).foregroundStyle(Wow.muted)
        }
    }

    /// Time windows of the casts within the shown span.
    private func casts(_ a: Ability) -> [ClosedRange<Double>] {
        guard let f = a.first else { return [] }
        var out = [f], lo = f.lowerBound, hi = f.upperBound
        if let r = a.repeatEvery, r.upperBound > 0.5 {
            while lo < seconds && out.count < 200 { lo += r.lowerBound; hi += r.upperBound; if lo <= seconds { out.append(lo...min(hi, seconds)) } }
        }
        return out
    }
}
