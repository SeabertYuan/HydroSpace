import AppKit
import Common

enum FrozenTreeNode: Sendable, Equatable {
    case container(FrozenContainer)
    case window(FrozenWindow)
}

struct FrozenContainer: Sendable, Equatable {
    let children: [FrozenTreeNode]
    let layout: Layout
    let orientation: Orientation
    let weight: CGFloat

    @MainActor init(_ container: TilingContainer, floatingRects: [OpaqueWindowId: Rect] = [:]) {
        children = container.children.map {
            switch $0.nodeCases {
                case .window(let w): .window(FrozenWindow(w, floatingRects: floatingRects))
                case .tilingContainer(let c): .container(FrozenContainer(c, floatingRects: floatingRects))
                case .workspace,
                     .monitor,
                     .workspacesContainer,
                     .floatingWindowsContainer,
                     .macosMinimizedWindowsContainer,
                     .macosHiddenAppsWindowsContainer,
                     .macosFullscreenWindowsContainer,
                     .macosPopupWindowsContainer,
                     .scratchpadWindowsContainer:
                    illegalChildParentRelation(child: $0, parent: container)
            }
        }
        layout = container.layout
        orientation = container.orientation
        weight = getWeightOrNil(container) ?? 1
    }
}

struct FrozenWindow: Sendable, Equatable {
    let id: OpaqueWindowId
    let weight: CGFloat
    // HydroSpace: the rest is needed to restore the window after a restart. See dev-docs/hydrospace-persist-layout.md
    var lastFloatingSize: CGSize? = nil
    var floatingGeometry: FrozenFloatingGeometry? = nil
    var isFullscreen: Bool = false
    var noOuterGapsInFullscreen: Bool = false
    var scratchpadState: ScratchpadState? = nil
    var stickyOverride: Bool? = nil
    /// The parent kind before macOS native fullscreen/minimize/hide (``LayoutReason/macos(prevParentKind:)``)
    var macosPrevParentKind: WindowParentCases.Kind? = nil

    /// - Parameter floatingRects: actual rects of floating windows (if known). See ``FrozenFloatingGeometry``
    @MainActor init(_ window: Window, floatingRects: [OpaqueWindowId: Rect] = [:]) {
        id = window.windowId
        weight = getWeightOrNil(window) ?? 1
        lastFloatingSize = window.lastFloatingSize
        floatingGeometry = FrozenFloatingGeometry(window, floatingRects[window.windowId])
        isFullscreen = window.isFullscreen
        noOuterGapsInFullscreen = window.noOuterGapsInFullscreen
        scratchpadState = window.scratchpadState
        stickyOverride = window.stickyOverride
        if case .macos(let prevParentKind) = window.layoutReason {
            macosPrevParentKind = prevParentKind
        }
    }

    init(id: OpaqueWindowId, weight: CGFloat) {
        self.id = id
        self.weight = weight
    }
}

/// Where a floating window is (or will be once it's unhidden) relative to its monitor.
/// x and y are proportional (0...1) to the monitor rect, like the position that ``MacWindow/hideInCorner(_:on:)`` remembers.
/// The size is absolute
struct FrozenFloatingGeometry: Sendable, Equatable {
    let x: CGFloat
    let y: CGFloat
    let size: CGSize?

    init(x: CGFloat, y: CGFloat, size: CGSize?) {
        self.x = x
        self.y = y
        self.size = size
    }

    /// - Parameter rect: the actual rect of the window. Only needed if the window isn't hidden in the corner.
    ///   (Reading it is an AX call, so it's only done on termination)
    @MainActor init?(_ window: Window, _ rect: Rect?) {
        guard window.isFloating else { return nil }
        if let position = (window as? MacWindow)?.positionBeforeHidingInCorner {
            self.init(x: position.x, y: position.y, size: window.lastFloatingSize)
        } else if let rect {
            let monitorRect = rect.center.monitorApproximation.rect
            self.init(
                x: (rect.topLeftX - monitorRect.topLeftX) / monitorRect.width,
                y: (rect.topLeftY - monitorRect.topLeftY) / monitorRect.height,
                size: CGSize(width: rect.width, height: rect.height),
            )
        } else {
            return nil
        }
    }
}

@MainActor private func getWeightOrNil(_ node: TreeNode) -> CGFloat? {
    ((node.parent as? TilingContainer)?.orientation).map { node.getWeight($0) }
}
