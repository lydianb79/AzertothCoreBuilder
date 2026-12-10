import SwiftUI
import AVFoundation

/// The client's sounds (SoundEntries.dbc).
@MainActor
final class SoundBook {
    struct Entry: Identifiable, Hashable { let id: Int; let name: String; let type: Int; let files: [String] }
    let entries: [Entry]
    private let byID: [Int: Entry]

    init(chain: MPQChain) {
        var out: [Entry] = []
        if let d = chain.read("DBFilesClient\\SoundEntries.dbc"), let f = try? DBCFile(data: d) {
            for r in 0..<f.recordCount {
                let dir = f.string(r, 23)
                let files = (3...12).map { f.string(r, $0) }.filter { !$0.isEmpty }.map { dir.isEmpty ? $0 : dir + "\\" + $0 }
                out.append(Entry(id: Int(f.uint(r, 0)), name: f.string(r, 2).trimmingCharacters(in: .whitespaces), type: Int(f.uint(r, 1)), files: files))
            }
        }
        entries = out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        byID = Dictionary(out.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func entry(_ id: Int) -> Entry? { byID[id] }

    static let types: [Int: String] = [1: "Spells", 2: "Interface", 3: "Footsteps", 4: "Weapon impacts", 6: "Weapon misses", 9: "Pick up / put down",
                                       10: "NPC combat", 12: "Errors", 14: "Objects", 16: "Deaths", 17: "NPC greetings", 19: "Armor",
                                       20: "Footstep splashes", 21: "Water (character)", 22: "Water", 23: "Professions", 25: "Ambience",
                                       26: "Ambience", 27: "Emotes", 28: "Music", 29: "NPC loops", 30: "Zone ambience", 31: "Emitters", 50: "Zone music"]
    static func typeName(_ t: Int) -> String { types[t] ?? "Type \(t)" }

    private static var cache: (ObjectIdentifier, SoundBook)?
    static func shared(_ chain: MPQChain) -> SoundBook {
        if let c = cache, c.0 == ObjectIdentifier(chain) { return c.1 }
        let b = SoundBook(chain: chain)
        cache = (ObjectIdentifier(chain), b)
        return b
    }
}

/// Plays a sound entry from the client.
@MainActor
@Observable
final class SoundPlayer {
    static let shared = SoundPlayer()
    private var player: AVAudioPlayer?
    private(set) var playing: Int?

    func play(_ entry: SoundBook.Entry, chain: MPQChain) {
        player?.stop()
        if playing == entry.id { playing = nil; return }
        guard let file = entry.files.randomElement() ?? entry.files.first else { return }
        let path = file.lowercased().hasSuffix(".wav") || file.lowercased().hasSuffix(".mp3") || file.lowercased().hasSuffix(".ogg") ? file : file + ".wav"
        guard let data = chain.read(path) ?? chain.read(path.replacingOccurrences(of: ".wav", with: ".mp3")), let p = try? AVAudioPlayer(data: data) else { playing = nil; return }
        player = p
        playing = entry.id
        p.play()
        let id = entry.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(p.duration + 0.2))
            if self.playing == id { self.playing = nil }
        }
    }

    func stop() { player?.stop(); playing = nil }
}

struct PlaySoundButton: View {
    @Environment(AppModel.self) private var app
    let id: Int
    var body: some View {
        let playing = SoundPlayer.shared.playing == id
        Button {
            guard let chain = app.client, let e = SoundBook.shared(chain).entry(id) else { return }
            SoundPlayer.shared.play(e, chain: chain)
        } label: { Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill").font(.title3).foregroundStyle(playing ? .orange : Wow.goldSoft) }
        .buttonStyle(.borderless)
        .disabled(app.client == nil || id <= 0)
        .help(playing ? "Stop" : "Play")
    }
}

/// A sound ID field: name, play button and a picker.
struct SoundField: View {
    @Environment(AppModel.self) private var app
    @Binding var value: SQLValue
    var compact = false
    @State private var show = false
    var body: some View {
        let id = Int(value.int ?? 0)
        HStack(spacing: 6) {
            IntegerField(value: $value, width: compact ? 70 : 90)
            if id > 0 {
                PlaySoundButton(id: id)
                if !compact, let chain = app.client { Text(SoundBook.shared(chain).entry(id)?.name ?? "unknown sound").font(.caption).foregroundStyle(Wow.muted).lineLimit(1) }
            }
            Button { show = true } label: { if compact { Image(systemName: "music.note.list") } else { Label("Browse…", systemImage: "music.note.list") } }
                .controlSize(.small).disabled(app.client == nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $show) { SoundPickerSheet { value = .integer(Int64($0)) } }
    }
}

struct SoundPickerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let pick: (Int) -> Void
    var body: some View {
        VStack(spacing: 0) {
            SoundBrowser(pick: { pick($0); dismiss() })
            HStack { Spacer(); Button("Cancel") { SoundPlayer.shared.stop(); dismiss() }.keyboardShortcut(.cancelAction) }.padding(12)
        }
        .frame(width: 720, height: 600)
        .background(WowBackground())
    }
}

/// Searchable list of the client's sounds.
struct SoundBrowser: View {
    @Environment(AppModel.self) private var app
    var pick: ((Int) -> Void)? = nil
    @Binding var selected: Int?
    @State private var query = ""
    @State private var type = -1

    init(pick: ((Int) -> Void)? = nil, selected: Binding<Int?> = .constant(nil)) { self.pick = pick; self._selected = selected }

    var body: some View {
        let book = app.client.map { SoundBook.shared($0) }
        let q = query.lowercased()
        let list = (book?.entries ?? []).filter { (type < 0 || $0.type == type) && (q.isEmpty || $0.name.lowercased().contains(q) || String($0.id) == q || $0.files.contains { $0.lowercased().contains(q) }) }
        VStack(spacing: 8) {
            HStack {
                TextField("Search sounds (name, file or ID — e.g. \"aggro\", \"murloc\", \"bell\")", text: $query).textFieldStyle(.roundedBorder)
                Picker("", selection: $type) {
                    Text("All kinds").tag(-1)
                    ForEach(SoundBook.types.sorted { $0.value < $1.value }, id: \.key) { Text($0.value).tag($0.key) }
                }
                .labelsHidden().fixedSize()
            }
            .padding([.horizontal, .top], 12)
            Text("\(list.count.formatted()) sounds").font(.caption).foregroundStyle(Wow.muted).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12)
            List(list.prefix(1500), selection: $selected) { e in
                HStack {
                    PlaySoundButton(id: e.id)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(e.name).foregroundStyle(Wow.cream)
                        Text("\(e.id) · \(SoundBook.typeName(e.type)) · \(e.files.count) file\(e.files.count == 1 ? "" : "s")").font(.caption).foregroundStyle(Wow.muted)
                    }
                    Spacer()
                    if let pick { Button("Use") { SoundPlayer.shared.stop(); pick(e.id) }.buttonStyle(WowSecondaryButtonStyle()).controlSize(.small) }
                }
                .tag(e.id)
            }
            .scrollContentBackground(.hidden)
        }
    }
}

/// Sounds page: browse, listen, and see where a sound is used.
struct SoundsView: View {
    @Environment(AppModel.self) private var app
    @State private var selected: Int?

    var body: some View {
        SplitPane(.trailing, key: "sounds.detail", defaultWidth: 360, minWidth: 280, maxWidth: 500) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Sounds").font(Wow.font(22)).foregroundStyle(Wow.gold).padding([.horizontal, .top], 12)
                if app.client == nil { ContentUnavailableView("Needs your client", systemImage: "speaker.slash", description: Text("Add your WoW client in Settings → Client Data.")) }
                else { SoundBrowser(selected: $selected) }
            }
        } side: {
            if let id = selected, let chain = app.client, let e = SoundBook.shared(chain).entry(id) { SoundDetail(entry: e).id(id) }
            else { ContentUnavailableView("Choose a sound", systemImage: "speaker.wave.2", description: Text("Listen to any sound of the game and see which NPC texts and scripts use it. Sound fields in the editors have a ♪ picker.")) }
        }
        .onDisappear { SoundPlayer.shared.stop() }
    }
}

private struct SoundDetail: View {
    @Environment(AppModel.self) private var app
    let entry: SoundBook.Entry
    @State private var texts: [(creature: Int64, text: String)] = []
    @State private var scripts: [(entry: Int64, type: Int64)] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack { PlaySoundButton(id: entry.id); Text(entry.name).font(Wow.font(20)).foregroundStyle(Wow.gold) }
                Text("Sound \(entry.id) · \(SoundBook.typeName(entry.type))").foregroundStyle(Wow.muted)
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(entry.id), forType: .string) } label: { Label("Copy ID", systemImage: "doc.on.doc") }
                    .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                Text("FILES (one plays at random)").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                ForEach(entry.files, id: \.self) { Text($0).font(.caption.monospaced()).foregroundStyle(Wow.cream.opacity(0.8)).textSelection(.enabled) }
                Text("USED BY NPC TEXTS (\(texts.count))").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                ForEach(Array(texts.prefix(40).enumerated()), id: \.offset) { _, t in
                    VStack(alignment: .leading, spacing: 1) { EntityLink(kind: .creature, id: t.creature); Text("“\(t.text)”").font(.caption).foregroundStyle(Wow.cream.opacity(0.8)).lineLimit(2) }
                }
                Text("USED BY SCRIPTS (\(scripts.count))").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                ForEach(scripts.prefix(40), id: \.entry) { s in
                    if s.type == 0, s.entry > 0 { EntityLink(kind: .creature, id: s.entry) } else if s.type == 1, s.entry > 0 { EntityLink(kind: .gameObject, id: s.entry) } else { Text("Script \(s.entry) (type \(s.type))").font(.callout).foregroundStyle(Wow.muted) }
                }
            }
            .padding(14)
        }
        .task {
            guard let db = app.db else { return }
            texts = ((try? await db.query("SELECT `CreatureID`, `Text` FROM `creature_text` WHERE `Sound` = \(entry.id) LIMIT 100"))?.rows ?? []).map { ($0[0].int ?? 0, $0[1].string) }
            scripts = ((try? await db.query("SELECT DISTINCT `entryorguid`, `source_type` FROM `smart_scripts` WHERE `action_type` = 4 AND `action_param1` = \(entry.id) LIMIT 100"))?.rows ?? []).map { ($0[0].int ?? 0, $0[1].int ?? 0) }
        }
    }
}
