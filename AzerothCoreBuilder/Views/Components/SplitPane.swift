import SwiftUI

/// A main area with a resizable side pane. Unlike HSplitView it opens at the width given here (sized
/// to fit its content), never squeezes the side pane below its minimum, and remembers the user's width.
struct SplitPane<Main: View, Side: View>: View {
    enum Placement { case leading, trailing }
    let placement: Placement
    let key: String
    let defaultWidth: CGFloat
    var minWidth: CGFloat = 220
    var maxWidth: CGFloat = 640
    /// Room the main area always keeps
    var mainMinWidth: CGFloat = 420
    var showSide = true
    @ViewBuilder let main: () -> Main
    @ViewBuilder let side: () -> Side

    @AppStorage private var stored: Double
    @State private var dragStart: CGFloat?

    init(_ placement: Placement, key: String, defaultWidth: CGFloat, minWidth: CGFloat = 220, maxWidth: CGFloat = 640,
         mainMinWidth: CGFloat = 420, showSide: Bool = true,
         @ViewBuilder main: @escaping () -> Main, @ViewBuilder side: @escaping () -> Side) {
        self.placement = placement
        self.key = key
        self.defaultWidth = defaultWidth
        self.minWidth = minWidth
        self.maxWidth = maxWidth
        self.mainMinWidth = mainMinWidth
        self.showSide = showSide
        self.main = main
        self.side = side
        _stored = AppStorage(wrappedValue: 0, "pane.\(key)")
    }

    var body: some View {
        GeometryReader { geo in
            let wanted = stored > 0 ? CGFloat(stored) : defaultWidth
            // Never wider than leaves the main area its minimum, never narrower than the side's minimum
            let width = max(minWidth, min(maxWidth, wanted, geo.size.width - mainMinWidth))
            HStack(spacing: 0) {
                if placement == .trailing {
                    main().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if showSide {
                    if placement == .trailing { handle(width) }
                    side().frame(width: width).frame(maxHeight: .infinity, alignment: .top)
                    if placement == .leading { handle(width) }
                }
                if placement == .leading {
                    main().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func handle(_ width: CGFloat) -> some View {
        Rectangle()
            .fill(Wow.goldDark.opacity(0.9))
            .frame(width: 1)
            .overlay(Color.clear.frame(width: 9).contentShape(Rectangle())
                .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { g in
                        let start = dragStart ?? width
                        if dragStart == nil { dragStart = width }
                        let delta = placement == .leading ? g.translation.width : -g.translation.width
                        stored = Double(max(minWidth, min(maxWidth, start + delta)))
                    }
                    .onEnded { _ in dragStart = nil })
                .onTapGesture(count: 2) { stored = 0 }   // double-click: back to the default width
                .help("Drag to resize · double-click for the default width"))
    }
}
