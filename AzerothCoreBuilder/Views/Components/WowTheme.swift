import SwiftUI
import AppKit
import CoreText

/// Fonts and UI textures taken from the user's own WoW client (never bundled).
/// Everything falls back to built-in drawing when no client folder is set.
@MainActor
@Observable
final class WowAssets {
    static let shared = WowAssets()

    private(set) var bodyFont: String?      // Friz Quadrata
    private(set) var displayFont: String?   // Morpheus
    private(set) var panelTexture: NSImage?
    private(set) var parchment: NSImage?
    private(set) var logo: NSImage?
    private(set) var banner: NSImage?
    /// Client icon cache (set when the client loads) — lets every IconTile show real WoW icons.
    var icons: IconCache?
    private var loaded = false

    /// Copies of the client's fonts and art from the last run, so the first frame already has them.
    nonisolated static let cacheFolder: URL = {
        let f = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("AzerothCore Builder/UI", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }()
    nonisolated static let files: [(key: String, path: String)] = [
        ("body.ttf", "Fonts\\FRIZQT__.TTF"), ("display.ttf", "Fonts\\MORPHEUS.TTF"),
        ("panel.png", "Interface\\DialogFrame\\UI-DialogBox-Background-Dark.blp"),
        ("parchment.png", "Interface\\AchievementFrame\\UI-Achievement-Parchment-Horizontal.blp"),
        ("logo.png", "Interface\\Glues\\Common\\Glues-WoW-WotLKLogo.blp"),
        ("banner.png", "Interface\\Glues\\LoadingScreens\\LoadScreenNorthrendWide.blp"),
    ]

    init() {
        let dir = Self.cacheFolder
        func data(_ k: String) -> Data? { try? Data(contentsOf: dir.appendingPathComponent(k)) }
        func image(_ k: String) -> NSImage? { data(k).flatMap { NSImage(data: $0) } }
        bodyFont = data("body.ttf").flatMap(Self.register)
        displayFont = data("display.ttf").flatMap(Self.register)
        panelTexture = image("panel.png"); parchment = image("parchment.png"); logo = image("logo.png"); banner = image("banner.png")
    }

    nonisolated static func register(_ d: Data) -> String? {
        guard let p = CGDataProvider(data: d as CFData), let f = CGFont(p) else { return nil }
        var err: Unmanaged<CFError>?
        CTFontManagerRegisterGraphicsFont(f, &err)   // fails harmlessly if already registered
        return f.postScriptName as String?
    }

    /// Reads the fonts and art from the client (fast) and refreshes the cached copies.
    func load(_ chain: MPQChain) {
        guard !loaded else { return }
        loaded = true
        Task.detached(priority: .userInitiated) {
            let dir = Self.cacheFolder
            var out: [String: Data] = [:]
            for (key, path) in Self.files {
                guard let d = chain.read(path) else { continue }
                if key.hasSuffix(".ttf") { out[key] = d; continue }
                guard let cg = BLPImage.decode(d) else { continue }
                let rep = NSBitmapImageRep(cgImage: cg)
                if let png = rep.representation(using: .png, properties: [:]) { out[key] = png }
            }
            for (k, d) in out where (try? Data(contentsOf: dir.appendingPathComponent(k))) != d {
                try? d.write(to: dir.appendingPathComponent(k), options: .atomic)
            }
            let fonts = (out["body.ttf"].flatMap(Self.register), out["display.ttf"].flatMap(Self.register))
            await MainActor.run {
                func img(_ k: String) -> NSImage? { out[k].flatMap { NSImage(data: $0) } }
                if self.bodyFont == nil { self.bodyFont = fonts.0 }
                if self.displayFont == nil { self.displayFont = fonts.1 }
                if self.panelTexture == nil { self.panelTexture = img("panel.png") }
                if self.parchment == nil { self.parchment = img("parchment.png") }
                if self.logo == nil { self.logo = img("logo.png") }
                if self.banner == nil { self.banner = img("banner.png") }
            }
        }
    }
}

@MainActor
enum Wow {
    // Palette — warm blacks, tarnished gold, parchment cream (the in-game frame colors)
    static let gold = Color(red: 1.0, green: 0.82, blue: 0.0)
    static let goldSoft = Color(red: 0.93, green: 0.78, blue: 0.42)
    static let goldDim = Color(red: 0.55, green: 0.43, blue: 0.22)
    static let goldDark = Color(red: 0.32, green: 0.24, blue: 0.11)
    static let cream = Color(red: 0.95, green: 0.91, blue: 0.82)
    static let muted = Color(red: 0.66, green: 0.61, blue: 0.53)
    static let bg = Color(red: 0.055, green: 0.047, blue: 0.04)
    static let panelTop = Color(red: 0.11, green: 0.095, blue: 0.08)
    static let panelBottom = Color(red: 0.075, green: 0.064, blue: 0.054)
    static let red = Color(red: 0.56, green: 0.09, blue: 0.04)
    static let redDark = Color(red: 0.30, green: 0.04, blue: 0.02)

    static func font(_ size: CGFloat) -> Font {
        if let n = WowAssets.shared.bodyFont { return .custom(n, size: size) }
        return .system(size: size, weight: .semibold, design: .serif)
    }
    static func display(_ size: CGFloat) -> Font {
        if let n = WowAssets.shared.displayFont { return .custom(n, size: size) }
        return font(size)
    }

    /// WoW icon used in place of an SF Symbol (when the client is available).
    static let iconForSymbol: [String: String] = [
        "pawprint.fill": "INV_Misc_Head_Dragon_01",
        "shield.lefthalf.filled": "INV_Sword_39",
        "exclamationmark.bubble.fill": "INV_Misc_Note_06",
        "cube.fill": "INV_Box_02",
        "square.grid.2x2.fill": "INV_Misc_Map_01",
        "mappin.and.ellipse": "Spell_Arcane_TeleportStormwind",
        "point.topleft.down.to.point.bottomright.curvepath.fill": "Ability_Tracking",
        "terminal.fill": "INV_Misc_PunchCards_Blue",
        "server.rack": "INV_Misc_Gear_01",
        "clock.arrow.circlepath": "INV_Misc_Book_09",
        "shippingbox.fill": "INV_Crate_04",
        "arrow.triangle.branch": "INV_Misc_Spyglass_02",
        "book.closed.fill": "INV_Misc_Book_11",
        "bubble.left.and.bubble.right.fill": "INV_Letter_15",
        "cube.transparent.fill": "Spell_Nature_Polymorph",
        "mappin.circle.fill": "Ability_Hunter_Pet_Wolf",
        "mappin.circle": "INV_Box_01",
        "hammer.fill": "INV_Hammer_20",
        "stethoscope": "Spell_Holy_Restoration",
        "wand.and.stars": "Spell_Holy_MagicalSentry",
        "point.3.connected.trianglepath.dotted": "Ability_Marksmanship",
        "hammer.circle.fill": "Trade_BlackSmithing",
        "checklist": "INV_Misc_Note_06",
        "paintbrush.pointed.fill": "INV_Inscription_Pigment_Bug07",
        "person.3.fill": "Achievement_Character_Human_Male",
        "square.stack.3d.up.fill": "INV_Chest_Plate16",
        "text.magnifyingglass": "INV_Misc_Spyglass_03",
        "dot.radiowaves.left.and.right": "Spell_Holy_PrayerOfSpirit",
        "person.crop.circle.fill": "Achievement_Character_Orc_Male",
        "calendar": "Calendar_ChildrensWeekStart",
        "circle.dashed.inset.filled": "Spell_Arcane_PortalDalaran",
        "building.columns.fill": "Achievement_Dungeon_UlduarRaid_Misc_01",
        "hare.fill": "Ability_Mount_RidingHorse",
        "trophy.fill": "Achievement_Quests_Completed_08",
        "folder.fill.badge.gearshape": "INV_Misc_Book_09",
        "externaldrive.fill": "INV_Misc_Bag_10",
        "rectangle.and.pencil.and.ellipsis": "INV_Inscription_Scroll",
        "arrow.triangle.2.circlepath": "Spell_Holy_BorrowedTime",
        "doc.text.fill": "INV_Misc_Book_04",
    ]
}

extension View {
    /// Gold Friz Quadrata heading.
    func wowHeadline(_ size: CGFloat = 15) -> some View {
        self.font(Wow.font(size)).foregroundStyle(Wow.goldSoft)
    }
}

// MARK: - Backgrounds & frames

/// Dark tiled stone background used behind all content.
struct WowBackground: View {
    var body: some View {
        ZStack {
            Wow.bg
            if let t = WowAssets.shared.panelTexture {
                Image(nsImage: t).resizable(resizingMode: .tile).opacity(0.55)
            }
            RadialGradient(colors: [.clear, .black.opacity(0.45)], center: .center, startRadius: 200, endRadius: 1100)
        }
        .ignoresSafeArea()
    }
}

/// The gold-trimmed in-game panel frame.
struct WowFrame: ViewModifier {
    var padding: CGFloat = 14
    var radius: CGFloat = 7
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background {
                ZStack {
                    LinearGradient(colors: [Wow.panelTop, Wow.panelBottom], startPoint: .top, endPoint: .bottom)
                    if let t = WowAssets.shared.panelTexture {
                        Image(nsImage: t).resizable(resizingMode: .tile).opacity(0.5)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [Wow.goldSoft.opacity(0.75), Wow.goldDim, Wow.goldDark], startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius - 2, style: .continuous)
                    .inset(by: 2.5)
                    .strokeBorder(.black.opacity(0.55), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.55), radius: 5, y: 2)
    }
}

/// Red in-game button with gold trim (UIPanelButton).
struct WowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Wow.font(13))
            .foregroundStyle(enabled ? Wow.gold : Wow.muted)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(LinearGradient(colors: enabled ? (configuration.isPressed ? [Wow.redDark, Wow.red] : [Wow.red, Wow.redDark]) : [Color(white: 0.2), Color(white: 0.12)],
                                         startPoint: .top, endPoint: .bottom))
            )
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Wow.goldDim.opacity(enabled ? 1 : 0.4), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 3).inset(by: 1.5).strokeBorder(.white.opacity(configuration.isPressed ? 0 : 0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
            .contentShape(Rectangle())
    }
}

/// Dark stone button with a gold rim — for secondary actions next to a WowButtonStyle.
struct WowSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    func makeBody(configuration: Configuration) -> some View {
        let small = size == .small || size == .mini
        configuration.label
            .font(small ? .callout : Wow.font(13))
            .foregroundStyle(enabled ? Wow.cream : Wow.muted)
            .padding(.horizontal, small ? 9 : 13).padding(.vertical, small ? 4 : 6)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(LinearGradient(colors: configuration.isPressed ? [Color(white: 0.10), Color(white: 0.18)] : [Color(white: 0.24), Color(white: 0.13)],
                                         startPoint: .top, endPoint: .bottom))
            )
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Wow.goldDim.opacity(enabled ? 0.8 : 0.3), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 3).inset(by: 1.5).strokeBorder(.white.opacity(configuration.isPressed ? 0 : 0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.6)
    }
}

/// Square icon in a dark bevelled slot, like an action-bar button.
struct WowIconSlot: View {
    let image: NSImage?
    let symbol: String
    let tint: Color
    var size: CGFloat
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
                    .scaleEffect(1.14)   // trims the icon's baked border
                    .frame(width: size, height: size).clipped()
            } else {
                LinearGradient(colors: [Color(white: 0.16), Color(white: 0.07)], startPoint: .top, endPoint: .bottom)
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(tint.gradient)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: max(2, size * 0.12), style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: max(2, size * 0.12), style: .continuous)
            .strokeBorder(LinearGradient(colors: [Wow.goldSoft.opacity(0.8), Wow.goldDark], startPoint: .top, endPoint: .bottom), lineWidth: size > 26 ? 1.5 : 1))
        .shadow(color: .black.opacity(0.6), radius: 1.5, y: 1)
    }
}

/// Framed tab (character-frame style).
struct WowTab: View {
    let title: String
    let icon: String
    var count: Int? = nil
    var dirty = false
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                Text(title).font(Wow.font(12.5))
                if let count, count > 0 {
                    Text("\(count)").font(.system(size: 10, weight: .bold)).monospacedDigit()
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(.black.opacity(0.35)))
                }
                if dirty { Circle().fill(.orange).frame(width: 6, height: 6) }
            }
            .foregroundStyle(selected ? Wow.gold : Wow.cream.opacity(0.85))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(LinearGradient(colors: selected ? [Wow.red, Wow.redDark] : [Color(white: 0.13), Color(white: 0.07)], startPoint: .top, endPoint: .bottom))
            )
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(selected ? Wow.goldSoft : Wow.goldDark, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Lays children out in rows, wrapping when the width runs out (so no tab is ever hidden).
struct FlowLayout: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > width { x = 0; y += line + lineSpacing; line = 0 }
            x += sz.width + spacing; line = max(line, sz.height); maxX = max(maxX, x - spacing)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += line + lineSpacing; line = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; line = max(line, sz.height)
        }
    }
}
