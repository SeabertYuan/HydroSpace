import Common

struct FrozenWorld {
    let monitors: [FrozenMonitor]
    let windowIds: Set<OpaqueWindowId>
    var scratchpadWindows: [FrozenScratchpadWindow] = []
    /// Window.stickyOverride of windows that have it
    var stickyOverrides: [OpaqueWindowId: Bool] = [:]
}

struct FrozenScratchpadWindow: Sendable {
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
