import AppKit
import Common

struct FocusCommand: Command {
    let args: FocusCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        if case .level(let level) = args.target {
            return focusLevel(level, target, io)
        }
        if let window = target.windowOrNil, await shouldFailBecauseFullscreen_nonCancellable(
            window: window,
            failIfFullscreen: args.failIfFullscreen,
            failIfMacosNativeFullscreen: args.failIfMacosNativeFullscreen,
        ) {
            return .fail
        }
        // todo bug: floating windows break mru
        let floatingWindows = args.floatingAsTiling ? await makeFloatingWindowsSeenAsTiling(workspace: target.workspace) : []
        defer {
            if args.floatingAsTiling {
                restoreFloatingWindows(floatingWindows: floatingWindows, workspace: target.workspace)
            }
        }
        return _run(target, io)
    }

    @MainActor private func _run(_ target: LiveFocus, _ io: CmdIo) -> BinaryExitCode {
        switch args.target {
            case .direction(let direction):
                // If a container is selected (`focus parent`), navigate from the container to its siblings
                let node = target.focusedNodeOrNil
                if let (parent, _, neighborIndex) = node?.closestParent(hasInhabitedChildrenInDirection: direction, withLayout: nil) {
                    guard let windowToFocus = parent.children[neighborIndex]
                        .findInhabitedLeafWindowRecursive(snappedTo: direction.opposite) else { return .fail(io.err(bugPrompt())) }
                    return .from(bool: windowToFocus.focusWindowAndResetSelection())
                } else {
                    return hitWorkspaceBoundaries(target, io, args, direction)
                }
            case .windowId(let windowId):
                if let windowToFocus = Window.get(byId: windowId) {
                    return .from(bool: windowToFocus.focusWindowAndResetSelection())
                } else {
                    return .fail(io.err("Can't find window with ID \(windowId)"))
                }
            case .dfsIndex(let dfsIndex):
                if let windowToFocus = target.workspace.rootTilingContainer.allInhabitedLeafWindowsRecursive.getOrNil(atIndex: Int(dfsIndex)) {
                    return .from(bool: windowToFocus.focusWindowAndResetSelection())
                } else {
                    return .fail(io.err("Can't find window with DFS index \(dfsIndex)"))
                }
            case .dfsRelative(let nextPrev):
                let windows = target.workspace.rootTilingContainer.allInhabitedLeafWindowsRecursive
                // If a container is selected (`focus parent`), dfs-next/dfs-prev jump over the whole container
                let anchor: Window? = switch target.selectedContainerOrNil {
                    case let container?:
                        nextPrev == .dfsNext
                            ? container.allInhabitedLeafWindowsRecursive.last
                            : container.allInhabitedLeafWindowsRecursive.first
                    case nil: target.windowOrNil
                }
                guard let currentIndex = windows.firstIndex(where: { $0 == anchor }) else {
                    return .fail
                }
                var targetIndex = switch nextPrev {
                    case .dfsNext: currentIndex + 1
                    case .dfsPrev: currentIndex - 1
                }
                if !(0 ..< windows.count).contains(targetIndex) {
                    switch args.boundariesAction {
                        case .stop: return .succ
                        case .fail: return .fail
                        case .wrapAroundTheWorkspace: targetIndex = (targetIndex + windows.count) % windows.count
                        case .wrapAroundAllMonitors: return .fail(io.err(bugPrompt("Must be discarded by args parser")))
                    }
                }
                return .from(bool: windows[targetIndex].focusWindowAndResetSelection())
            case .level:
                return .fail(io.err(bugPrompt("Must be handled by focusLevel")))
        }
    }
}

/// i3-like `focus parent` / `focus child`. See dev-docs/hydrospace-focus-parent.md
@MainActor private func focusLevel(_ level: FocusLevel, _ target: LiveFocus, _ io: CmdIo) -> BinaryExitCode {
    guard let window = target.windowOrNil else { return .fail(io.err(noWindowIsFocused)) }
    let current = target.selectedContainerOrNil
    let newSelection: TilingContainer?
    switch level {
        case .parent:
            let node: TreeNode = current ?? window
            guard node.parent is TilingContainer else {
                return .fail(io.err("Can't focus parent: only tiling windows have parent containers"))
            }
            guard let parent = node.parentContainerForFocusParent else {
                return .fail(io.err("Can't focus parent: the focused node is already a top-level node of the workspace"))
            }
            newSelection = parent
        case .child:
            guard let current else {
                return .fail(io.err("Can't focus child: a window is already focused"))
            }
            newSelection = window.childContainerForFocusChild(of: current)
    }
    // The target might come from HYDROSPACE_WINDOW_ID env. No-op if the window is already focused
    guard window.focusWindow() else { return .fail }
    return .from(bool: setSelectedContainer(newSelection))
}

extension TreeNode {
    /// The container that `focus parent` selects: the closest alive ancestor container, skipping
    /// transparent (`mustBeFlattened`) containers. nil for direct children of the root container (like in i3, you
    /// can't go above the workspace level; in HydroSpace, the root container is the workspace level)
    @MainActor fileprivate var parentContainerForFocusParent: TilingContainer? {
        var node: TreeNode = self
        while let parent = node.parent as? TilingContainer, !parent.isRootContainer {
            switch parent.lifeStatus {
                case .alive: return parent
                case .mustBeFlattened, .deadOrInvisible: node = parent
            }
        }
        return nil
    }
}

extension Window {
    /// The node that `focus child` selects when `container` is selected: one level down, towards the focused window.
    /// Returns nil if the next level is the window itself
    @MainActor fileprivate func childContainerForFocusChild(of container: TilingContainer) -> TilingContainer? {
        let path = parentsWithSelf // [self, parent, grandparent, ...]
        guard let containerIndex = path.firstIndex(where: { $0 === container }) else { return nil }
        for node in path[..<containerIndex].reversed() {
            if let node = node as? TilingContainer, node.lifeStatus == .alive {
                return node
            }
        }
        return nil
    }

    /// `focus <direction>` and others always land on a window, even if the window is already focused
    @MainActor fileprivate func focusWindowAndResetSelection() -> Bool {
        let result = focusWindow()
        if result { _ = setSelectedContainer(nil) }
        return result
    }
}

@MainActor private func hitWorkspaceBoundaries(
    _ target: LiveFocus,
    _ io: CmdIo,
    _ args: FocusCmdArgs,
    _ direction: CardinalDirection,
) -> BinaryExitCode {
    switch args.boundaries {
        case .workspace:
            return switch args.boundariesAction {
                case .stop: .succ
                case .fail: .fail
                case .wrapAroundTheWorkspace: wrapAroundTheWorkspace(target, io, direction)
                case .wrapAroundAllMonitors: .fail(io.err("Must be discarded by args parser"))
            }
        case .allMonitorsOuterFrame:
            let currentMonitor = target.workspace.workspaceMonitorInfo
            guard let (monitors, index) = currentMonitor.findRelativeMonitor(inDirection: direction) else {
                return .fail(io.err(bugPrompt("Should never happen. Can't find the current monitor")))
            }

            if let targetMonitor = monitors.getOrNil(atIndex: index) {
                return .from(bool: targetMonitor.visibleWorkspace.focusWorkspace())
            } else {
                guard let wrapped = monitors.get(wrappingIndex: index) else { return .fail(io.err(bugPrompt("\(index) \(monitors)"))) }
                return hitAllMonitorsOuterFrameBoundaries(target, io, args, direction, wrapped)
            }
    }
}

@MainActor private func hitAllMonitorsOuterFrameBoundaries(
    _ target: LiveFocus,
    _ io: CmdIo,
    _ args: FocusCmdArgs,
    _ direction: CardinalDirection,
    _ wrappedMonitor: MonitorInfo,
) -> BinaryExitCode {
    switch args.boundariesAction {
        case .stop:
            return .succ
        case .fail:
            return .fail
        case .wrapAroundTheWorkspace:
            return wrapAroundTheWorkspace(target, io, direction)
        case .wrapAroundAllMonitors:
            wrappedMonitor.visibleWorkspace.findInhabitedLeafWindowRecursive(snappedTo: direction.opposite)?.markAsMostRecentChild()
            return .from(bool: wrappedMonitor.visibleWorkspace.focusWorkspace())
    }
}

@MainActor private func wrapAroundTheWorkspace(_ target: LiveFocus, _ io: CmdIo, _ direction: CardinalDirection) -> BinaryExitCode {
    guard let windowToFocus = target.workspace.findInhabitedLeafWindowRecursive(snappedTo: direction.opposite) else {
        return .fail(io.err(noWindowIsFocused))
    }
    return .from(bool: windowToFocus.focusWindowAndResetSelection())
}

@MainActor private func makeFloatingWindowsSeenAsTiling(workspace: Workspace) async -> [FloatingWindowData] {
    let mruBefore = workspace.mostRecentWindowRecursive
    defer {
        mruBefore?.markAsMostRecentChild()
    }
    let floatingWindowsWithTheirCenters = try? await workspace.floatingWindows
        .mapConcurrentlyOnMain(.nonCancellable) { @MainActor @Sendable window in
            // todo bug: we shouldn't access ax api here. What if the window was moved but it wasn't committed to ax yet?
            (try? await window.getCenter(.nonCancellable)).map { (window, $0) }
        }
        .filterNotNil()
    guard let floatingWindowsWithTheirCenters else { return [] }

    let floatingWindows: [FloatingWindowData] = floatingWindowsWithTheirCenters
        .filter { $0.0.parent === workspace.floatingWindowsContainer }
        .compactMap { (window, center) -> FloatingWindowData? in
            let tilingParent: TilingContainer
            let index: Int
            if let target = center.coerce(in: workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps)?
                .findWindowRecursively(in: workspace.rootTilingContainer, virtual: true, fullscreenCoversAll: false)
            {
                guard let targetCenter = target.lastAppliedLayoutVirtualRect?.center else { return nil }
                guard let _tilingParent = target.parent as? TilingContainer else { return nil }
                tilingParent = _tilingParent
                index = switch tilingParent.layout {
                    case .tiles:
                        center.getProjection(tilingParent.orientation) >= targetCenter.getProjection(tilingParent.orientation)
                            ? target.ownIndex(in: .all).orDie() + 1
                            : target.ownIndex(in: .all).orDie()
                    case .accordion:
                        center.getProjection(tilingParent.orientation) >= targetCenter.getProjection(tilingParent.orientation)
                            ? tilingParent.children.count
                            : 0
                }
            } else {
                index = 0
                tilingParent = workspace.rootTilingContainer
            }

            let data = window.unbindFromParent()
            return FloatingWindowData(
                window: window,
                center: center,
                tilingParent: tilingParent,
                adaptiveWeight: data.adaptiveWeight,
                index: index,
            )
        }
        .sortedBy { $0.center.getProjection($0.tilingParent.orientation) }
        .reversed()

    for floating in floatingWindows { // Make floating windows be seen as tiling
        floating.window.bind(to: floating.tilingParent, adaptiveWeight: 1, index: floating.index)
    }
    return floatingWindows
}

@MainActor private func restoreFloatingWindows(floatingWindows: [FloatingWindowData], workspace: Workspace) {
    let mruBefore = workspace.mostRecentWindowRecursive
    defer {
        mruBefore?.markAsMostRecentChild()
    }
    for floating in floatingWindows {
        floating.window.bind(to: workspace.floatingWindowsContainer, adaptiveWeight: floating.adaptiveWeight, index: INDEX_BIND_LAST)
    }
}

private struct FloatingWindowData {
    let window: Window
    let center: Point

    let tilingParent: TilingContainer
    let adaptiveWeight: CGFloat
    let index: Int
}

extension TreeNode {
    @MainActor func findInhabitedLeafWindowRecursive(snappedTo direction: CardinalDirection) -> Window? {
        switch nodeCases {
            case .workspace(let workspace):
                return workspace.rootTilingContainer.findInhabitedLeafWindowRecursive(snappedTo: direction)
            case .window(let window):
                return window.lifeStatus.isInhabited ? window : nil
            case .tilingContainer(let container):
                if direction.orientation == container.orientation {
                    return (direction.isPositive ? container.inhabitedChildren.last : container.inhabitedChildren.first)?
                        .findInhabitedLeafWindowRecursive(snappedTo: direction)
                } else {
                    return container.mostRecentInhabitedChild?.findInhabitedLeafWindowRecursive(snappedTo: direction)
                }
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
                 .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer,
                 .monitor, .workspacesContainer,
                 .floatingWindowsContainer, .scratchpadWindowsContainer:
                die("Impossible")
        }
    }
}
