import AppKit
import Common

/// First line of defence against lock screen
///
/// When you lock the screen, all accessibility API becomes unobservable (all attributes become empty, window id
/// becomes nil, etc.) which tricks HydroSpace into thinking that all windows were closed.
/// That's why every time a window dies HydroSpace caches the "entire world" (unless window is already presented in the cache)
/// so that once the screen is unlocked, HydroSpace could restore windows to where they were
@MainActor private var closedWindowsCache = FrozenWorld(monitors: [], windowIds: [])

struct FrozenMonitor: Sendable, Equatable {
    let visibleWorkspace: String
    let topLeftCorner: Point
    let workspaces: [FrozenWorkspace]
    // HydroSpace: persist-layout matches monitors by the display id first
    var displayId: UInt32? = nil
    var name: String? = nil

    @MainActor init(_ monitor: Monitor, floatingRects: [OpaqueWindowId: Rect] = [:]) {
        self.topLeftCorner = monitor.info.rect.topLeftCorner
        self.workspaces = monitor.getWorkspacesContainerOrCreate().children.map { FrozenWorkspace($0 as! Workspace, floatingRects: floatingRects) }
        self.visibleWorkspace = monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor).name
        self.displayId = monitor.info.displayId
        self.name = monitor.info.name
    }

    init(visibleWorkspace: String, topLeftCorner: Point, workspaces: [FrozenWorkspace], displayId: UInt32?, name: String?) {
        self.visibleWorkspace = visibleWorkspace
        self.topLeftCorner = topLeftCorner
        self.workspaces = workspaces
        self.displayId = displayId
        self.name = name
    }
}

struct FrozenWorkspace: Sendable, Equatable {
    let name: String
    let rootTilingNode: FrozenContainer
    let floatingWindows: [FrozenWindow]
    let macosHiddenAppWindows: [FrozenWindow]
    let macosFullscreenWindows: [FrozenWindow]
    /// HydroSpace: all windows of the workspace, the most recently used first. See ``mruOrderedWindowIds(_:)``
    var mru: [OpaqueWindowId] = []

    var macosUnconventionalWindows: [FrozenWindow] { macosHiddenAppWindows + macosFullscreenWindows }

    @MainActor init(_ workspace: Workspace, floatingRects: [OpaqueWindowId: Rect] = [:]) {
        name = workspace.name
        rootTilingNode = FrozenContainer(workspace.rootTilingContainer, floatingRects: floatingRects)
        floatingWindows = workspace.floatingWindows.map { FrozenWindow($0, floatingRects: floatingRects) }
        macosHiddenAppWindows = workspace.macOsNativeHiddenAppsWindowsContainer.children.map { FrozenWindow($0 as! Window) }
        macosFullscreenWindows = workspace.macOsNativeFullscreenWindowsContainer.children.map { FrozenWindow($0 as! Window) }
        mru = mruOrderedWindowIds(workspace)
    }

    init(
        name: String,
        rootTilingNode: FrozenContainer,
        floatingWindows: [FrozenWindow],
        macosHiddenAppWindows: [FrozenWindow],
        macosFullscreenWindows: [FrozenWindow],
        mru: [OpaqueWindowId],
    ) {
        self.name = name
        self.rootTilingNode = rootTilingNode
        self.floatingWindows = floatingWindows
        self.macosHiddenAppWindows = macosHiddenAppWindows
        self.macosFullscreenWindows = macosFullscreenWindows
        self.mru = mru
    }
}

@MainActor func cacheClosedWindowIfNeeded() {
    let allWs = Workspace.all
    let allWindowIds = (allWs.flatMap { collectAllWindowIdsRecursive($0) } + collectAllWindowIdsRecursive(scratchpadWindowsContainer)).toSet()
    if allWindowIds.isSubset(of: closedWindowsCache.windowIds) {
        return // already cached
    }
    closedWindowsCache = FrozenWorld(
        monitors: Monitor.all.map { FrozenMonitor($0) },
        windowIds: allWindowIds,
        scratchpadWindows: allScratchpadWindows.compactMap { window in
            window.scratchpadState.map { FrozenScratchpadWindow(id: window.windowId, state: $0, isHidden: window.isHiddenInScratchpad) }
        },
        stickyOverrides: (allWs.flatMap(\.allLeafWindowsRecursive) + hiddenScratchpadWindows)
            .reduce(into: [:]) { result, window in result[window.windowId] = window.stickyOverride },
    )
}

@MainActor func restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: Window) async throws -> Bool {
    if !closedWindowsCache.windowIds.contains(newlyDetectedWindow.windowId) {
        return false
    }
    let monitors = globalUnsortedMonitorInfos
    let topLeftCornerToMonitorInfo = monitors.grouped { $0.rect.topLeftCorner }

    for monitor in closedWindowsCache.monitors {
        for frozenWorkspace in monitor.workspaces {
            let workspace = Workspace.get(byName: frozenWorkspace.name)
            _ = topLeftCornerToMonitorInfo[monitor.topLeftCorner]?
                .singleOrNil()?
                .bindWorkspace(workspace)
            for frozenWindow in frozenWorkspace.floatingWindows {
                MacWindow.get(byId: frozenWindow.id)?.bindAsFloatingWindow(to: workspace)
            }
            for frozenWindow in frozenWorkspace.macosUnconventionalWindows { // Will get fixed by normalizations
                MacWindow.get(byId: frozenWindow.id)?.bindAsFloatingWindow(to: workspace)
            }
            let prevRoot = workspace.rootTilingContainer // Save prevRoot into a variable to avoid it being garbage collected earlier than needed
            let potentialOrphans = prevRoot.allLeafWindowsRecursive
            prevRoot.unbindFromParent()
            restoreTreeRecursive(frozenContainer: frozenWorkspace.rootTilingNode, parent: workspace, index: INDEX_BIND_LAST)
            for window in (potentialOrphans - workspace.rootTilingContainer.allLeafWindowsRecursive) {
                try await window.relayoutWindow(on: workspace, .cancellable, forceTile: true)
            }
        }

        _ = topLeftCornerToMonitorInfo[monitor.topLeftCorner]?
            .singleOrNil()?
            .setVisibleWorkspace(Workspace.get(byName: monitor.visibleWorkspace))
    }
    for frozenWindow in closedWindowsCache.scratchpadWindows {
        guard let window = MacWindow.get(byId: frozenWindow.id) else { continue }
        window.scratchpadState = frozenWindow.state
        if frozenWindow.isHidden {
            window.bind(to: scratchpadWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
        }
    }
    for (windowId, stickyOverride) in closedWindowsCache.stickyOverrides {
        MacWindow.get(byId: windowId)?.stickyOverride = stickyOverride
    }
    return true
}

@discardableResult
@MainActor
private func restoreTreeRecursive(frozenContainer: FrozenContainer, parent: NonLeafTreeNodeObject, index: Int) -> Bool {
    let container = TilingContainer(
        parent: parent,
        adaptiveWeight: frozenContainer.weight,
        frozenContainer.orientation,
        frozenContainer.layout,
        index: index,
    )

    for (index, child) in frozenContainer.children.enumerated() {
        switch child {
            case .window(let w):
                // Stop the loop if can't find the window, because otherwise all the subsequent windows will have incorrect index
                guard let window = MacWindow.get(byId: w.id) else { return false }
                window.bind(to: container, adaptiveWeight: w.weight, index: index)
            case .container(let c):
                // There is no reason to continue
                if !restoreTreeRecursive(frozenContainer: c, parent: container, index: index) { return false }
        }
    }
    return true
}

// Consider the following case:
// 1. Close window
// 2. The previous step lead to caching the whole world
// 3. Change something in the layout
// 4. Lock the screen
// 5. The cache won't be updated because all alive windows are already cached
// 6. Unlock the screen
// 7. The wrong cache is used
//
// That's why we have to reset the cache every time layout changes. The layout can only be changed by running commands
// and with mouse manipulations
@MainActor func resetClosedWindowsCache() {
    closedWindowsCache = FrozenWorld(monitors: [], windowIds: [])
}
