import AppKit
import Common

// HydroSpace: pure geometry of i3-style decorations. See dev-docs/hydrospace-borders.md

/// Space reserved around a window for its decorations (border and/or title bar)
struct DecorationInsets: Equatable, Sendable {
    var top: CGFloat
    var left: CGFloat
    var bottom: CGFloat
    var right: CGFloat

    static let zero = DecorationInsets(top: 0, left: 0, bottom: 0, right: 0)

    static func all(_ value: CGFloat) -> DecorationInsets { DecorationInsets(top: value, left: value, bottom: value, right: value) }

    var isZero: Bool { self == .zero }
}

extension Rect: Equatable {
    static func == (lhs: Rect, rhs: Rect) -> Bool {
        lhs.topLeftX == rhs.topLeftX && lhs.topLeftY == rhs.topLeftY && lhs.width == rhs.width && lhs.height == rhs.height
    }
}

extension Rect {
    func inset(by insets: DecorationInsets) -> Rect {
        Rect(
            topLeftX: topLeftX + insets.left,
            topLeftY: topLeftY + insets.top,
            width: width - insets.left - insets.right,
            height: height - insets.top - insets.bottom,
        )
    }

    func outset(by insets: DecorationInsets) -> Rect {
        Rect(
            topLeftX: topLeftX - insets.left,
            topLeftY: topLeftY - insets.top,
            width: width + insets.left + insets.right,
            height: height + insets.top + insets.bottom,
        )
    }
}

/// The edge of the window border that is painted with the i3 "indicator" color.
/// It's the edge where the next window will be placed
enum DecorationIndicatorEdge: Equatable, Sendable {
    case right, bottom

    init(_ orientation: Orientation) {
        self = orientation == .h ? .right : .bottom
    }
}

extension DecorationsConfig {
    /// Accordion containers are drawn as i3 tabbed (h_accordion) / stacking (v_accordion) containers
    var drawsAccordionBars: Bool { enabled && tabbedStackedBars }

    /// Height of the tab bar (tabbed) or of all the stacked title rows (stacking)
    func accordionBarHeight(_ orientation: Orientation, childCount: Int) -> CGFloat {
        switch orientation {
            case .h: CGFloat(titleBarHeight)
            case .v: CGFloat(titleBarHeight * childCount)
        }
    }

    /// Insets of a window that is a child of a tiling container
    func tiledWindowInsets(parentLayout: Layout, isSoleTilingWindow: Bool) -> DecorationInsets {
        guard enabled else { return .zero }
        if smartBorders && isSoleTilingWindow { return .zero }
        let bw = CGFloat(borderWidth)
        if parentLayout == .accordion && drawsAccordionBars {
            // The tab/stack bar is drawn right above the window. No top border (like in i3)
            return DecorationInsets(top: 0, left: bw, bottom: bw, right: bw)
        }
        return switch titleBar {
            case .normal: DecorationInsets(top: CGFloat(titleBarHeight), left: bw, bottom: bw, right: bw)
            case .none: .all(bw)
        }
    }
}

/// Splits the bar of an accordion container into per-child cells
/// - h (tabbed): the bar is split horizontally into `count` evenly sized tabs
/// - v (stacking): the bar is split into `count` rows of `rowHeight`
func accordionBarCellRects(_ bar: Rect, _ orientation: Orientation, count: Int, rowHeight: CGFloat) -> [Rect] {
    guard count > 0 else { return [] }
    switch orientation {
        case .h:
            return (0 ..< count).map { i in
                let minX = (bar.width * CGFloat(i) / CGFloat(count)).rounded(.down)
                let maxX = i == count - 1 ? bar.width : (bar.width * CGFloat(i + 1) / CGFloat(count)).rounded(.down)
                return Rect(topLeftX: bar.topLeftX + minX, topLeftY: bar.topLeftY, width: maxX - minX, height: bar.height)
            }
        case .v:
            return (0 ..< count).map { i in
                Rect(topLeftX: bar.topLeftX, topLeftY: bar.topLeftY + rowHeight * CGFloat(i), width: bar.width, height: rowHeight)
            }
    }
}

/// The ring between `outer` and `inner` split into (up to) 4 non-overlapping strips.
/// Top and bottom strips span the full width. Zero-sized strips are dropped
func decorationBorderStrips(outer: Rect, inner: Rect, indicator: DecorationIndicatorEdge?) -> [(rect: Rect, isIndicator: Bool)] {
    let top = Rect(topLeftX: outer.minX, topLeftY: outer.minY, width: outer.width, height: inner.minY - outer.minY)
    let bottom = Rect(topLeftX: outer.minX, topLeftY: inner.maxY, width: outer.width, height: outer.maxY - inner.maxY)
    let left = Rect(topLeftX: outer.minX, topLeftY: inner.minY, width: inner.minX - outer.minX, height: inner.height)
    let right = Rect(topLeftX: inner.maxX, topLeftY: inner.minY, width: outer.maxX - inner.maxX, height: inner.height)
    return [
        (top, false),
        (left, false),
        (right, indicator == .right),
        (bottom, indicator == .bottom),
    ].filter { $0.0.width > 0 && $0.0.height > 0 }
}

/// Converts global HydroSpace coordinates (top-left origin, y goes down) to the coordinates local to an AppKit
/// layer that covers `container` (bottom-left origin, y goes up)
func decorationLayerFrame(_ rect: Rect, in container: Rect) -> CGRect {
    CGRect(
        x: rect.minX - container.minX,
        y: container.maxY - rect.maxY,
        width: rect.width,
        height: rect.height,
    )
}

extension Window {
    /// Space reserved around the window for decorations. Floating windows don't reserve any space
    @MainActor
    func decorationInsets(_ d: DecorationsConfig) -> DecorationInsets {
        guard d.enabled, let parent = parent as? TilingContainer else { return .zero }
        let isSoleTilingWindow = d.smartBorders &&
            nodeWorkspace?.rootTilingContainer.allInhabitedLeafWindowsRecursive.count == 1
        return d.tiledWindowInsets(parentLayout: parent.layout, isSoleTilingWindow: isSoleTilingWindow)
    }
}
