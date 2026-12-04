import AppKit
import Common

// i3-like scratchpad. See dev-docs/hydrospace-scratchpad.md for the design

/// The container for hidden scratchpad windows. Similar to ``MacosMinimizedWindowsContainer``, it doesn't belong to
/// any workspace or monitor, so its windows are never visible (they are hidden in the corner of the main monitor).
///
/// The order of children is the order in which `scratchpad-show` brings windows back:
/// the first child is shown first, hidden windows are appended to the end (FIFO, same as i3)
@MainActor let scratchpadWindowsContainer = ScratchpadWindowsContainer()
final class ScratchpadWindowsContainer: TreeNode, NonLeafTreeNodeObject {
    @MainActor fileprivate init() { super.init(parent: NilTreeNode.instance, adaptiveWeight: 1, index: INDEX_BIND_LAST) }
}

/// Window.scratchpadState is nil for windows that are not part of the scratchpad
enum ScratchpadState: Equatable, Sendable {
    /// The window was moved to the scratchpad, but it was never shown since then (i3: SCRATCHPAD_FRESH).
    /// The next `scratchpad-show` resizes it according to the 'scratchpad' config and centers it on the monitor
    case fresh
    /// The window was already shown from the scratchpad (i3: SCRATCHPAD_CHANGED).
    /// The window keeps its last size and position (relative to the monitor)
    case changed
}

extension Window {
    /// The window is hidden in the scratchpad
    var isHiddenInScratchpad: Bool { parent is ScratchpadWindowsContainer }

    /// The scratchpad window is shown on some workspace. It's floating. Can be hidden back with `scratchpad-show`
    var isShownScratchpadWindow: Bool { scratchpadState != nil && parent is FloatingWindowsContainer }

    /// Either hidden in the scratchpad or shown from the scratchpad
    var isScratchpadWindow: Bool { isHiddenInScratchpad || isShownScratchpadWindow }
}

@MainActor var hiddenScratchpadWindows: [Window] { scratchpadWindowsContainer.children.filterIsInstance(of: Window.self) }

/// Hidden and shown scratchpad windows
@MainActor var allScratchpadWindows: [Window] {
    hiddenScratchpadWindows + Workspace.all.flatMap { $0.floatingWindows.filter(\.isShownScratchpadWindow) }
}

/// i3: `move scratchpad`
@MainActor
func moveWindowToScratchpad(_ window: Window, _ io: CmdIo) async -> BinaryExitCode {
    switch window.windowParentCases {
        case .tilingContainer, .floatingWindowsContainer: break
        case .scratchpadWindowsContainer: return .succ // Already hidden in the scratchpad
        case .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer, .macosMinimizedWindowsContainer:
            return .fail(io.err("Can't move macOS fullscreen, minimized windows or windows of hidden apps to the scratchpad"))
        case .macosPopupWindowsContainer, nil:
            return .fail(io.err(bugPrompt()))
    }
    // Scratchpad windows are floating windows, remember the size before the window is hidden
    window.lastFloatingSize = (try? await window.getAxSize(.nonCancellable)) ?? window.lastFloatingSize
    if !window.isBound { return .fail(io.err("Window \(window.windowId) was closed")) } // The window may die during the suspension point
    window.isFullscreen = false
    if window.scratchpadState == nil { window.scratchpadState = .fresh }
    window.bind(to: scratchpadWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
    return .succ
}

/// Shows the scratchpad window (either hidden or shown on another workspace) as a floating window on the `workspace`
/// and focuses it
@MainActor
func showScratchpadWindow(_ window: Window, on workspace: Workspace) -> Bool {
    let isFresh = window.scratchpadState != .changed
    window.bindAsFloatingWindow(to: workspace)
    window.scratchpadState = .changed
    if isFresh {
        let rect = workspace.workspaceMonitorInfo.visibleRect
        let size = freshScratchpadWindowSize(monitorRect: rect, windowSize: window.lastFloatingSize)
        window.lastFloatingSize = size
        // Otherwise, the window would be returned to its previous position in the next layout
        (window as? MacWindow)?.forgetPositionBeforeHidingInCorner()
        window.setAxFrame(
            Point(x: rect.topLeftX + (rect.width - size.width) / 2, y: rect.topLeftY + (rect.height - size.height) / 2),
            size,
        )
    }
    return window.focusWindow()
}

@MainActor
func freshScratchpadWindowSize(monitorRect rect: Rect, windowSize: CGSize?) -> CGSize {
    func dimension(_ percent: Int, _ monitorDimension: CGFloat, _ windowDimension: CGFloat?) -> CGFloat {
        let result = percent == 0 ? (windowDimension ?? monitorDimension / 2) : monitorDimension * CGFloat(percent) / 100
        return min(result, monitorDimension).rounded()
    }
    return CGSize(
        width: dimension(config.scratchpad.windowWidthPercent, rect.width, windowSize?.width),
        height: dimension(config.scratchpad.windowHeightPercent, rect.height, windowSize?.height),
    )
}
