import SwiftUI
import AppKit

// MARK: - Caches (main actor, decode in background)

/// Minimap tiles for canvases. Reading `revision` makes a view redraw when new tiles arrive.
@MainActor
@Observable
final class TileCache {
    private(set) var revision = 0
    @ObservationIgnored private var store: MinimapStore?
    @ObservationIgnored private var inFlight: Set<String> = []

    var isAvailable: Bool { store != nil }

    func reset(_ s: MinimapStore?) { store = s; inFlight = []; revision += 1 }

    func hasTiles(map: Int64) -> Bool { store?.hasTiles(map: map) ?? false }

    func image(map: Int64, col: Int, row: Int) -> CGImage? {
        guard let store else { return nil }
        if let c = store.cached(map: map, col: col, row: row) { return c }
        if store.isMissing(map: map, col: col, row: row) { return nil }
        let key = "\(map):\(col)_\(row)"
        guard !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        Task.detached(priority: .userInitiated) {
            _ = store.load(map: map, col: col, row: row)
            await MainActor.run {
                self.inFlight.remove(key)
                self.revision += 1
            }
        }
        return nil
    }
}

/// Item / spell icons from Interface\Icons in the client.
@MainActor
@Observable
final class IconCache {
    private var images: [String: NSImage] = [:]
    @ObservationIgnored private var chain: MPQChain?
    @ObservationIgnored private var requested: Set<String> = []

    /// Icons of the client patch being made (by lowercased name), shown before it's installed
    var overrides: [String: NSImage] = [:]

    var isAvailable: Bool { chain != nil }

    func reset(_ c: MPQChain?) { chain = c; images = [:]; requested = [] }

    /// `name` is either "INV_Sword_39" or a full path like "Interface\Icons\Spell_Fire_FlameBolt".
    func icon(_ name: String) -> NSImage? {
        if !overrides.isEmpty, let o = overrides[name.lowercased()] { return o }
        guard !name.isEmpty, let chain else { return nil }
        var path = name.contains("\\") ? name : "Interface\\Icons\\" + name
        if !path.lowercased().hasSuffix(".blp") { path += ".blp" }
        let key = path.lowercased()
        if let i = images[key] { return i }
        guard !requested.contains(key) else { return nil }
        requested.insert(key)
        Task.detached(priority: .utility) {
            guard let d = chain.read(path), let cg = BLPImage.decode(d) else { return }
            let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            await MainActor.run { self.images[key] = img }
        }
        return nil
    }
}

// MARK: - Viewport

/// Maps world coordinates (+X north, +Y west) to screen (north up, east right).
struct MapViewport: Equatable {
    var centerX: Double
    var centerY: Double
    /// Yards visible across the shorter screen side.
    var span: Double

    func scale(_ size: CGSize) -> Double { min(size.width, size.height) / max(1, span) }

    func toScreen(_ x: Double, _ y: Double, in size: CGSize) -> CGPoint {
        let s = scale(size)
        return CGPoint(x: size.width / 2 - (y - centerY) * s, y: size.height / 2 - (x - centerX) * s)
    }

    func toWorld(_ p: CGPoint, in size: CGSize) -> (x: Double, y: Double) {
        let s = scale(size)
        return (centerX - (p.y - size.height / 2) / s, centerY - (p.x - size.width / 2) / s)
    }

    /// Fits a set of points (with padding and a minimum span).
    static func fit(_ pts: [(Double, Double)], minSpan: Double = 40) -> MapViewport {
        guard !pts.isEmpty else { return MapViewport(centerX: 0, centerY: 0, span: 200) }
        let xs = pts.map(\.0), ys = pts.map(\.1)
        let span = max(minSpan, max(xs.max()! - xs.min()!, ys.max()! - ys.min()!) * 1.35)
        return MapViewport(centerX: (xs.min()! + xs.max()!) / 2, centerY: (ys.min()! + ys.max()!) / 2, span: span)
    }

    func zoomed(_ f: Double) -> MapViewport { var v = self; v.span = min(20000, max(10, span * f)); return v }
}

// MARK: - Drawing

enum MapLayer {
    /// Draws minimap tiles (or a plain background) covering the viewport.
    @MainActor
    static func drawTiles(_ ctx: GraphicsContext, _ size: CGSize, _ vp: MapViewport, map: Int64, cache: TileCache) -> Bool {
        _ = cache.revision
        guard cache.hasTiles(map: map) else { return false }
        let tl = vp.toWorld(.zero, in: size), br = vp.toWorld(CGPoint(x: size.width, y: size.height), in: size)
        let a = WorldGrid.tile(x: tl.x, y: tl.y), b = WorldGrid.tile(x: br.x, y: br.y)
        guard abs(b.col - a.col) < 12, abs(b.row - a.row) < 12 else { return true } // too far out to draw tiles
        var c = ctx
        c.addFilter(.saturation(0.9))
        for col in min(a.col, b.col)...max(a.col, b.col) {
            for row in min(a.row, b.row)...max(a.row, b.row) {
                guard (0..<64).contains(col), (0..<64).contains(row) else { continue }
                let o = WorldGrid.tileOrigin(col: col, row: row)
                let p0 = vp.toScreen(o.x, o.y, in: size)
                let p1 = vp.toScreen(o.x - WorldGrid.tileSize, o.y - WorldGrid.tileSize, in: size)
                let rect = CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y).insetBy(dx: -0.5, dy: -0.5)
                if let img = cache.image(map: map, col: col, row: row) {
                    c.draw(Image(decorative: img, scale: 1), in: rect)
                }
            }
        }
        // Slight darkening so overlays stay readable
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.18)))
        return true
    }

    static func drawGrid(_ ctx: GraphicsContext, _ size: CGSize, _ vp: MapViewport, faint: Bool) {
        let span = vp.span
        var step = 2500.0
        for s in [5.0, 10, 25, 50, 100, 250, 500, 1000] where span / s <= 12 { step = s; break }
        let tl = vp.toWorld(.zero, in: size), br = vp.toWorld(CGPoint(x: size.width, y: size.height), in: size)
        var grid = Path()
        var x = (min(tl.x, br.x) / step).rounded(.down) * step
        while x <= max(tl.x, br.x) {
            let p = vp.toScreen(x, vp.centerY, in: size)
            grid.move(to: CGPoint(x: 0, y: p.y)); grid.addLine(to: CGPoint(x: size.width, y: p.y))
            x += step
        }
        var y = (min(tl.y, br.y) / step).rounded(.down) * step
        while y <= max(tl.y, br.y) {
            let p = vp.toScreen(vp.centerX, y, in: size)
            grid.move(to: CGPoint(x: p.x, y: 0)); grid.addLine(to: CGPoint(x: p.x, y: size.height))
            y += step
        }
        ctx.stroke(grid, with: .color(.white.opacity(faint ? 0.05 : 0.07)), lineWidth: 1)
        // Scale bar
        let len = step * vp.scale(size)
        var bar = Path()
        bar.move(to: CGPoint(x: size.width - 20 - len, y: size.height - 22))
        bar.addLine(to: CGPoint(x: size.width - 20, y: size.height - 22))
        ctx.stroke(bar, with: .color(.white.opacity(0.85)), lineWidth: 2.5)
        ctx.draw(Text("\(Int(step)) yd").font(.caption2.weight(.semibold)).foregroundStyle(.white),
                 at: CGPoint(x: size.width - 20 - len / 2, y: size.height - 34))
    }
}

/// Zoom buttons + map name overlay shared by map canvases.
struct MapControls: View {
    @Environment(AppModel.self) private var app
    let map: Int64
    let onZoom: (Double) -> Void
    let onFit: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 4) {
                Button { onZoom(0.6) } label: { Image(systemName: "plus.magnifyingglass") }.help("Zoom in")
                Button { onZoom(1 / 0.6) } label: { Image(systemName: "minus.magnifyingglass") }.help("Zoom out")
                Button { onFit() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.help("Fit")
            }
            .buttonStyle(.borderless)
            .padding(6)
            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
            if !app.tiles.isAvailable {
                Text("Add your WoW client in Settings → Client Data to see the real map")
                    .font(.caption2).foregroundStyle(.white.opacity(0.8))
                    .padding(6).background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
            } else if !app.tiles.hasTiles(map: map) {
                Text("No minimap for \(app.dbcName(.map, map) ?? "map \(map)")")
                    .font(.caption2).foregroundStyle(.white.opacity(0.8))
                    .padding(6).background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .foregroundStyle(.white)
        .padding(10)
    }
}

// MARK: - Spawn map

/// Top-down map of spawns: click to select, drag to move.
struct SpawnMapView: View {
    @Environment(AppModel.self) private var app
    struct Marker: Identifiable, Equatable { let id: UUID; var x: Double; var y: Double; var label: String }
    let map: Int64
    let markers: [Marker]
    @Binding var selection: UUID?
    let onMove: (UUID, Double, Double) -> Void
    /// A click on the map away from any marker (world X, Y)
    var onEmptyClick: ((Double, Double) -> Void)? = nil
    /// Where to look when there are no markers yet
    var home: (x: Double, y: Double)? = nil
    /// Yards across when the map first opens
    var span: Double = 160

    @State private var viewport: MapViewport?
    @State private var dragging: UUID?
    @State private var panStart: MapViewport?

    var body: some View {
        GeometryReader { geo in
            let vp = viewport ?? fit()
            let _ = app.tiles.revision
            ZStack(alignment: .topTrailing) {
                Canvas { ctx, size in
                    let hasTiles = MapLayer.drawTiles(ctx, size, vp, map: map, cache: app.tiles)
                    MapLayer.drawGrid(ctx, size, vp, faint: hasTiles)
                    for m in markers {
                        let p = vp.toScreen(m.x, m.y, in: size)
                        let sel = m.id == selection
                        let r: CGFloat = sel ? 9 : 6
                        let diamond = Path { d in
                            d.move(to: CGPoint(x: p.x, y: p.y - r)); d.addLine(to: CGPoint(x: p.x + r, y: p.y))
                            d.addLine(to: CGPoint(x: p.x, y: p.y + r)); d.addLine(to: CGPoint(x: p.x - r, y: p.y)); d.closeSubpath()
                        }
                        ctx.fill(diamond, with: .color(sel ? .orange : .yellow.opacity(0.9)))
                        ctx.stroke(diamond, with: .color(.black.opacity(0.6)), lineWidth: 1)
                        if sel || markers.count <= 12 {
                            ctx.draw(Text(m.label).font(.caption2.weight(.semibold)).foregroundStyle(.white), at: CGPoint(x: p.x, y: p.y + r + 9))
                        }
                    }
                }
                .background(Color(red: 0.1, green: 0.13, blue: 0.11))
                .gesture(drag(geo.size, vp))
                .gesture(MagnifyGesture().onChanged { v in viewport = (panStart ?? vp).zoomed(1 / v.magnification) }
                    .onEnded { _ in panStart = nil })
                MapControls(map: map, onZoom: { viewport = vp.zoomed($0) }, onFit: { viewport = nil })
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onChange(of: selection) {
            // Keep the selected spawn in view
            guard let s = markers.first(where: { $0.id == selection }), let vp = viewport else { return }
            viewport = MapViewport(centerX: s.x, centerY: s.y, span: vp.span)
        }
    }

    private func fit() -> MapViewport {
        if let s = markers.first(where: { $0.id == selection }) {
            return MapViewport(centerX: s.x, centerY: s.y, span: span)
        }
        if markers.isEmpty, let home { return MapViewport(centerX: home.x, centerY: home.y, span: span) }
        return MapViewport.fit(markers.map { ($0.x, $0.y) }, minSpan: span)
    }

    private func nearest(_ p: CGPoint, _ size: CGSize, _ vp: MapViewport) -> UUID? {
        markers.map { ($0.id, hypot(vp.toScreen($0.x, $0.y, in: size).x - p.x, vp.toScreen($0.x, $0.y, in: size).y - p.y)) }
            .filter { $0.1 < 14 }.min { $0.1 < $1.1 }?.0
    }

    private func drag(_ size: CGSize, _ vp: MapViewport) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragging == nil && panStart == nil {
                    if let hit = nearest(v.startLocation, size, vp) { dragging = hit; selection = hit } else { panStart = vp }
                }
                if let id = dragging, hypot(v.translation.width, v.translation.height) > 3 {
                    let w = vp.toWorld(v.location, in: size)
                    onMove(id, w.x, w.y)
                } else if let start = panStart {
                    let s = start.scale(size)
                    viewport = MapViewport(centerX: start.centerX + v.translation.height / s, centerY: start.centerY + v.translation.width / s, span: start.span)
                }
            }
            .onEnded { v in
                if dragging == nil, hypot(v.translation.width, v.translation.height) < 3 {
                    if let hit = nearest(v.location, size, vp) { selection = hit }
                    else if let onEmptyClick { let w = vp.toWorld(v.location, in: size); onEmptyClick(w.x, w.y) }
                }
                dragging = nil
                panStart = nil
            }
    }
}

// MARK: - Icons

/// Item icon from the client (falls back to a colored SF Symbol tile).
struct ItemIconView: View {
    @Environment(AppModel.self) private var envApp: AppModel?
    let displayID: Int64
    var quality: Int64 = 1
    var size: CGFloat = 36

    var body: some View {
        let app = envApp ?? AppModel.current
        let name = app?.dbc.itemIcons[displayID] ?? ""
        Group {
            if let img = app?.icons.icon(name) {
                Image(nsImage: img).resizable().interpolation(.high)
            } else {
                Image(systemName: EntityKind.item.icon)
                    .font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(EntityKind.item.tint.gradient)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
            .strokeBorder(Theme.qualityColor(quality).opacity(quality <= 1 ? 0.35 : 0.9), lineWidth: max(1, size / 22)))
        .help(name)
    }
}

struct SpellIconView: View {
    @Environment(AppModel.self) private var envApp: AppModel?
    private var app: AppModel { envApp ?? AppModel.current! }
    let spellID: Int64
    var size: CGFloat = 18

    var body: some View {
        let path = app.dbc.spellIconPaths[app.dbc.spellIconIDs[spellID] ?? 0] ?? ""
        if let img = app.icons.icon(path) {
            Image(nsImage: img).resizable().interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
    }
}
