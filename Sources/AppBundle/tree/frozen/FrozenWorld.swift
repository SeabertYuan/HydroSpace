import Common

struct FrozenWorld: Sendable, Equatable {
    let monitors: [FrozenMonitor]
    let windowIds: Set<OpaqueWindowId>
    var scratchpadWindows: [FrozenScratchpadWindow] = []
    /// Window.stickyOverride of windows that have it
    var stickyOverrides: [OpaqueWindowId: Bool] = [:]
    // HydroSpace: the rest is only used by persist-layout. See dev-docs/hydrospace-persist-layout.md
    /// Windows hidden in the scratchpad, in `scratchpad-show` order
    var hiddenScratchpadWindows: [FrozenWindow] = []
    var macosMinimizedWindows: [FrozenWindow] = []
    var focusedWorkspace: String? = nil
    var focusedWindow: OpaqueWindowId? = nil
    var prevFocusedWorkspace: String? = nil
}

struct FrozenScratchpadWindow: Sendable, Equatable {
    let id: OpaqueWindowId
    let state: ScratchpadState
    let isHidden: Bool
}

func collectAllWindowIdsRecursive(_ node: TreeNode) -> [OpaqueWindowId] {
    if let window = node as? Window { return [window.windowId] }
    var result = [OpaqueWindowId]()
    for child in node.children {
        result += collectAllWindowIdsRecursive(child)
    }
    return result
}

/// All windows of the node, the most recently used first: the windows of the most recently used child first (recursively).
/// Marking them as most recent in the reverse order restores the MRU order of every node on the way (see ``TreeNode/markAsMostRecentChild()``)
@MainActor func mruOrderedWindowIds(_ node: TreeNode) -> [OpaqueWindowId] {
    if let window = node as? Window { return [window.windowId] }
    let mru = node._mruChildren.filter { child in node.children.contains(where: { $0 === child }) }
    // Children that were never marked come after the marked ones. The last child is the most recent of them (see mostRecentChild)
    let children = mru + node.children.reversed().filter { child in !mru.contains(where: { $0 === child }) }
    return children.flatMap { mruOrderedWindowIds($0) }
}
