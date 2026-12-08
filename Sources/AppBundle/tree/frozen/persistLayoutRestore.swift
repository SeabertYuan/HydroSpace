import AppKit
import Common

// HydroSpace: persist-layout, restoring. See dev-docs/hydrospace-persist-layout.md
//
// 1. ``restorePersistedVisibleWorkspaces()`` - before the startup window detection
// 2. ``PendingLayoutRestore/placement(pid:nativeWindowId:)`` + ``PendingLayoutRestore/didPlace(_:_:)`` - when a window is
//    registered (MacWindow.getOrRegister). Restored windows skip on-window-detected
// 3. ``finishStartupLayoutRestore()`` - once the startup refresh has registered all windows

/// The layout that is being restored. Dropped 30 seconds after the startup
@MainActor var pendingLayoutRestore: PendingLayoutRestore? = nil

struct PersistedWindowKey: Hashable {
    // periphery:ignore - Hashable
    let pid: Int32
    // periphery:ignore - Hashable
    let windowId: UInt32
}

enum PersistedPlacementKind: Equatable {
    case tiling, floating, macosHiddenApp, macosFullscreen, macosMinimized, scratchpad
}

struct PersistedPlacement {
    /// nil for windows that don't belong to a workspace (minimized windows, windows hidden in the scratchpad)
    let workspace: String?
    let kind: PersistedPlacementKind
    let window: FrozenWindow
}

/// Reads and consumes the layout file
@MainActor func loadPersistedLayoutForRestore() -> PendingLayoutRestore? {
    guard config.persistLayout, !serverArgs.isReadOnly, let url = persistedLayoutUrl else { return nil }
    guard let data = try? Data(contentsOf: url) else { return nil } // No file
    // Consume the file: if the restored layout crashes HydroSpace, the next start is clean (no crash loop)
    let restoringUrl = restoringLayoutUrl(url)
    try? FileManager.default.removeItem(at: restoringUrl)
    try? FileManager.default.moveItem(at: url, to: restoringUrl)
    switch parsePersistedLayoutForRestore(data, isAppAlive: isPersistedAppAlive) {
        case .success(let restore):
            return restore
        case .failure(let message):
            eprint("HydroSpace: the layout in \(url.path) isn't restored: \(message)")
            return nil
    }
}

@MainActor func parsePersistedLayoutForRestore(
    _ data: Data,
    bootTime: Int? = systemBootTime(),
    isAppAlive: (PersistedApp) -> Bool,
) -> Result<PendingLayoutRestore, String> {
    let layout: PersistedLayout
    switch decodePersistedLayout(data) {
        case .success(let it): layout = it
        case .failure(let error): return .failure(error.description)
    }
    guard let bootTime, layout.bootTime == bootTime else {
        return .failure("it was saved before the last reboot")
    }
    guard let restore = PendingLayoutRestore(layout, isAppAlive: isAppAlive) else {
        return .failure("none of its windows are open")
    }
    return .success(restore)
}

/// The app must be the same process: pid, bundle id and launch date (a pid can be reused by another process)
@MainActor private func isPersistedAppAlive(_ app: PersistedApp) -> Bool {
    guard let nsApp = NSRunningApplication(processIdentifier: app.pid), !nsApp.isTerminated else { return false }
    return app.isSameProcess(bundleId: nsApp.bundleIdentifier, launchDate: nsApp.launchDate)
}

extension PersistedApp {
    func isSameProcess(bundleId: String?, launchDate: Date?) -> Bool {
        guard self.bundleId == bundleId else { return false }
        return switch (launchDate?.timeIntervalSince1970, self.launchDate) {
            case (let actual?, let saved?): abs(actual - saved) < 0.01
            case (nil, nil): true
            default: false
        }
    }
}

@MainActor final class PendingLayoutRestore {
    let layout: PersistedLayout
    private let keyToSavedId: [PersistedWindowKey: OpaqueWindowId]
    private let placements: [OpaqueWindowId: PersistedPlacement]
    /// Window id in the file -> the window in this session
    private(set) var savedToLive: [OpaqueWindowId: Window] = [:]
    private(set) var isStartupRestoreDone = false

    init?(_ layout: PersistedLayout, isAppAlive: (PersistedApp) -> Bool) {
        self.layout = layout
        var placements: [OpaqueWindowId: PersistedPlacement] = [:]
        func put(_ windows: [FrozenWindow], _ workspace: String?, _ kind: PersistedPlacementKind) {
            for window in windows where placements[window.id] == nil {
                placements[window.id] = PersistedPlacement(workspace: workspace, kind: kind, window: window)
            }
        }
        for workspace in layout.world.monitors.flatMap(\.workspaces) {
            put(workspace.rootTilingNode.allWindows, workspace.name, .tiling)
            put(workspace.floatingWindows, workspace.name, .floating)
            put(workspace.macosHiddenAppWindows, workspace.name, .macosHiddenApp)
            put(workspace.macosFullscreenWindows, workspace.name, .macosFullscreen)
        }
        put(layout.world.hiddenScratchpadWindows, nil, .scratchpad)
        put(layout.world.macosMinimizedWindows, nil, .macosMinimized)
        self.placements = placements

        let aliveApps = layout.apps.filter(isAppAlive).map(\.pid).toSet()
        var keyToSavedId: [PersistedWindowKey: OpaqueWindowId] = [:]
        for ref in layout.windows where aliveApps.contains(ref.pid) && placements[ref.id] != nil {
            let key = PersistedWindowKey(pid: ref.pid, windowId: ref.windowId)
            if keyToSavedId[key] == nil { keyToSavedId[key] = ref.id }
        }
        self.keyToSavedId = keyToSavedId
        if keyToSavedId.isEmpty { return nil }
    }

    /// The saved placement of the window, if it's in the file and wasn't restored yet
    func placement(pid: Int32, nativeWindowId: UInt32?) -> PersistedPlacement? {
        guard let nativeWindowId, let savedId = keyToSavedId[PersistedWindowKey(pid: pid, windowId: nativeWindowId)] else { return nil }
        if savedToLive[savedId] != nil { return nil }
        return placements[savedId]
    }

    /// Where a restored window is bound initially. Tiling windows are moved to their place in the tree by
    /// ``finishStartupLayoutRestore()`` (or stay at the end of the root container if they are detected later)
    func bindingData(for placement: PersistedPlacement) -> BindingData {
        let workspace = placement.workspace.map { Workspace.get(byName: $0) }
        if isStartupRestoreDone, let workspace, !workspace.isVisible {
            // The workspace may have been garbage collected in the meantime and re-created on the main monitor
            savedMonitorInfo(ofWorkspace: workspace.name).map { _ = $0.bindWorkspace(workspace) }
        }
        return switch (placement.kind, workspace) {
            case (.tiling, let workspace?):
                BindingData(parent: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            case (.floating, let workspace?):
                BindingData(parent: workspace.floatingWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            case (.macosHiddenApp, let workspace?):
                BindingData(parent: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
            case (.macosFullscreen, let workspace?):
                BindingData(parent: workspace.macOsNativeFullscreenWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
            case (.macosMinimized, _):
                BindingData(parent: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            case (.scratchpad, _):
                BindingData(parent: scratchpadWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
            case (.tiling, nil), (.floating, nil), (.macosHiddenApp, nil), (.macosFullscreen, nil):
                dieT("Workspace windows must have a workspace")
        }
    }

    /// Restores the state of the window, which is already bound according to ``bindingData(for:)``
    func didPlace(_ window: Window, _ placement: PersistedPlacement) {
        savedToLive[placement.window.id] = window
        let frozen = placement.window
        if let lastFloatingSize = frozen.lastFloatingSize { window.lastFloatingSize = lastFloatingSize }
        window.isFullscreen = frozen.isFullscreen
        window.noOuterGapsInFullscreen = frozen.noOuterGapsInFullscreen
        window.scratchpadState = frozen.scratchpadState
        window.stickyOverride = frozen.stickyOverride
        switch placement.kind {
            case .macosHiddenApp, .macosFullscreen, .macosMinimized:
                window.layoutReason = .macos(prevParentKind: frozen.macosPrevParentKind ?? .tilingContainer)
            case .tiling, .floating, .scratchpad:
                window.layoutReason = .standard
        }
        if isStartupRestoreDone { // The window is detected late
            applyFloatingGeometry(window, frozen)
        }
    }

    /// For unit tests and for windows that are already registered. Returns false if the window isn't in the file
    @discardableResult
    func restore(_ window: Window) -> Bool {
        guard let placement = placement(pid: window.app.pid, nativeWindowId: persistedNativeWindowId(window)) else { return false }
        let data = bindingData(for: placement)
        window.bind(to: data.parent, adaptiveWeight: data.adaptiveWeight, index: data.index)
        didPlace(window, placement)
        return true
    }

    /// Not `Window.get(byId:)`: in unit tests, it only finds windows that are bound to workspaces
    func liveWindow(_ savedId: OpaqueWindowId) -> Window? {
        savedToLive[savedId]?.takeIf { $0.lifeStatus != .dead && $0.parent != nil }
    }

    private func savedMonitorInfo(ofWorkspace name: String) -> MonitorInfo? {
        matchFrozenMonitors(layout.world.monitors, globalUnsortedMonitorInfos)
            .first { frozen, _ in frozen.workspaces.contains { $0.name == name } }?.1
    }

    func markStartupRestoreDone() { isStartupRestoreDone = true }
}

/// Matches the saved monitors with the current ones one to one: by display id first, then by the top-left corner
@MainActor func matchFrozenMonitors(_ frozen: [FrozenMonitor], _ infos: [MonitorInfo]) -> [(FrozenMonitor, MonitorInfo)] {
    var result: [(FrozenMonitor, MonitorInfo)] = []
    var usedFrozen = Set<Int>()
    var usedInfos = Set<Int>()
    func match(_ isMatch: (FrozenMonitor, MonitorInfo) -> Bool) {
        for (i, frozenMonitor) in frozen.enumerated() where !usedFrozen.contains(i) {
            if let j = infos.indices.first(where: { !usedInfos.contains($0) && isMatch(frozenMonitor, infos[$0]) }) {
                usedFrozen.insert(i)
                usedInfos.insert(j)
                result.append((frozenMonitor, infos[j]))
            }
        }
    }
    match { frozen, info in frozen.displayId != nil && frozen.displayId == info.displayId }
    match { frozen, info in frozen.topLeftCorner == info.rect.topLeftCorner }
    return result
}

/// Step 1, before the startup window detection: windows that aren't in the file are detected into the restored
/// visible workspace of their monitor
@MainActor func restorePersistedVisibleWorkspaces() {
    guard let restore = pendingLayoutRestore else { return }
    let world = restore.layout.world
    for (frozen, info) in matchFrozenMonitors(world.monitors, globalUnsortedMonitorInfos) {
        _ = info.setVisibleWorkspace(Workspace.get(byName: frozen.visibleWorkspace))
    }
    if let name = world.focusedWorkspace {
        _ = Workspace.get(byName: name).focusWorkspace()
    }
}

/// Step 3, once the startup refresh has registered all windows.
/// - Returns: true if the focused workspace was restored (then `smartLayoutAtStartup` must be skipped, it would
///   override the layout of its root container)
@MainActor func finishStartupLayoutRestore() -> Bool {
    guard let restore = pendingLayoutRestore, !restore.isStartupRestoreDone else { return false }
    restore.markStartupRestoreDone()
    restore.restoreWorld()
    Task.startUnstructured { @MainActor in
        try await Task.sleep(for: .seconds(30))
        if pendingLayoutRestore === restore { pendingLayoutRestore = nil } // Windows detected later are new windows
    }
    let focused = globalFocus.workspace.name
    return restore.layout.world.monitors.flatMap(\.workspaces).contains { workspace in
        workspace.name == focused && workspace.allWindows.contains { restore.liveWindow($0.id) != nil }
    }
}

extension PendingLayoutRestore {
    func restoreWorld() {
        let world = layout.world
        let matches = matchFrozenMonitors(world.monitors, globalUnsortedMonitorInfos)
        // Workspaces of monitors that are gone stay where they are (on the main monitor), like on monitor hotplug
        for (frozen, info) in matches {
            for frozenWorkspace in frozen.workspaces {
                _ = info.bindWorkspace(Workspace.get(byName: frozenWorkspace.name))
            }
        }
        let frozenWorkspaces = world.monitors.flatMap(\.workspaces)
        for frozenWorkspace in frozenWorkspaces {
            restoreWorkspace(frozenWorkspace)
        }
        for frozenWindow in world.hiddenScratchpadWindows { // scratchpad-show order
            if let window = liveWindow(frozenWindow.id), window.isHiddenInScratchpad {
                window.bind(to: scratchpadWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
            }
        }
        for frozenWorkspace in frozenWorkspaces {
            for id in frozenWorkspace.mru.reversed() {
                liveWindow(id)?.markAsMostRecentChild()
            }
        }
        for (frozen, info) in matches {
            let workspace = Workspace.get(byName: frozen.visibleWorkspace)
            // The MRU replay above marks workspaces as recent too. The visible one must win (see getStubWorkspace)
            if info.setVisibleWorkspace(workspace) { workspace.markAsMostRecentChild() }
        }
        for frozenWindow in frozenWorkspaces.flatMap(\.floatingWindows) + world.hiddenScratchpadWindows {
            if let window = liveWindow(frozenWindow.id) {
                applyFloatingGeometry(window, frozenWindow)
            }
        }
        if let id = world.focusedWindow, let window = liveWindow(id), window.focusWindow() {
            // focused
        } else if let name = world.focusedWorkspace {
            _ = Workspace.get(byName: name).focusWorkspace()
        }
        if let prev = world.prevFocusedWorkspace, prev != globalFocus.workspace.name {
            _prevFocusedWorkspaceName = prev
        }
    }

    private func restoreWorkspace(_ frozenWorkspace: FrozenWorkspace) {
        let workspace = Workspace.get(byName: frozenWorkspace.name)
        for frozenWindow in frozenWorkspace.floatingWindows { // Keep the order
            if let window = liveWindow(frozenWindow.id), window.parent is FloatingWindowsContainer {
                window.bindAsFloatingWindow(to: workspace)
            }
        }
        let frozenRoot = frozenWorkspace.rootTilingNode
        let prevRoot = workspace.rootTilingContainer // Keep prevRoot in a variable, so that it's not garbage collected too early
        let rootIndex = prevRoot.unbindFromParent().index
        let root = TilingContainer(parent: workspace, adaptiveWeight: 1, frozenRoot.orientation, frozenRoot.layout, index: rootIndex)
        restoreTilingChildren(frozenRoot.children, into: root)
        // Windows that aren't in the file (new windows) go after the restored tree
        for window in prevRoot.allLeafWindowsRecursive {
            window.bind(to: root, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }
    }

    /// Windows that are gone are skipped. Containers without windows aren't created
    private func restoreTilingChildren(_ children: [FrozenTreeNode], into container: TilingContainer) {
        for child in children {
            switch child {
                case .window(let frozenWindow):
                    // Don't touch windows that macOS made fullscreen/minimized/hidden in the meantime
                    guard let window = liveWindow(frozenWindow.id), window.layoutReason == .standard, window.parent is TilingContainer else { continue }
                    window.bind(to: container, adaptiveWeight: frozenWindow.weight, index: INDEX_BIND_LAST)
                case .container(let frozenContainer):
                    if !frozenContainer.allWindows.contains(where: { liveWindow($0.id) != nil }) { continue }
                    let newContainer = TilingContainer(
                        parent: container,
                        adaptiveWeight: frozenContainer.weight,
                        frozenContainer.orientation,
                        frozenContainer.layout,
                        index: INDEX_BIND_LAST,
                    )
                    restoreTilingChildren(frozenContainer.children, into: newContainer)
            }
        }
    }
}

/// Floating windows on visible workspaces are moved to their saved position.
/// Hidden windows remember it, so that they return there once they're unhidden
@MainActor func applyFloatingGeometry(_ window: Window, _ frozen: FrozenWindow) {
    guard let geometry = frozen.floatingGeometry, window.isFloating else { return }
    let workspace = window.nodeWorkspace
    if window.isHiddenInScratchpad || workspace?.isVisible != true {
        (window as? MacWindow)?.restorePositionBeforeHidingInCorner(Point(x: geometry.x, y: geometry.y))
        if let size = geometry.size { window.lastFloatingSize = size }
    } else if let workspace {
        let monitorRect = workspace.workspaceMonitorInfo.rect
        let width = geometry.size?.width ?? 0
        let height = geometry.size?.height ?? 0
        let x = (monitorRect.topLeftX + monitorRect.width * geometry.x)
            .coerce(in: monitorRect.minX ... max(monitorRect.minX, monitorRect.maxX - width))
        let y = (monitorRect.topLeftY + monitorRect.height * geometry.y)
            .coerce(in: monitorRect.minY ... max(monitorRect.minY, monitorRect.maxY - height))
        window.setAxFrame(Point(x: x, y: y), geometry.size)
    }
}
