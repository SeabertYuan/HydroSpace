import AppKit
import Common

struct MoveCommand: Command {
    let args: MoveCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        let direction = args.direction.val
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let currentWindow = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }
        if await shouldFailBecauseFullscreen_nonCancellable(
            window: currentWindow,
            failIfFullscreen: args.failIfFullscreen,
            failIfMacosNativeFullscreen: args.failIfMacosNativeFullscreen,
        ) {
            return .fail
        }
        // i3-like `focus parent`: move the whole selected container
        if let container = target.selectedContainerOrNil {
            guard let parent = container.parent as? TilingContainer else { return .fail(io.err(bugPrompt())) }
            return moveTilingNode(container, parent, direction, io, args, env)
        }
        switch currentWindow.windowParentCases {
            case nil: return .fail
            case .tilingContainer(let parent):
                return moveTilingNode(currentWindow, parent, direction, io, args, env)
            case .floatingWindowsContainer: // floating window
                return .fail(io.err("moving floating windows isn't yet supported")) // todo
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer:
                return .fail(io.err(moveOutMacosUnconventionalWindow))
            case .macosPopupWindowsContainer, .scratchpadWindowsContainer:
                return .fail(io.err(bugPrompt())) // Impossible
        }
    }
}

@MainActor private func moveTilingNode(
    _ node: TreeNode, // window or container
    _ parent: TilingContainer,
    _ direction: CardinalDirection,
    _ io: CmdIo,
    _ args: MoveCmdArgs,
    _ env: CmdEnv,
) -> BinaryExitCode {
    guard let indexOfCurrent = node.ownIndex(in: .all) else { return .fail(io.err(bugPrompt())) }
    if parent.orientation == direction.orientation,
       let siblingIndex = parent.inhabitedSiblingIndex(of: indexOfCurrent, in: direction)
    {
        switch parent.children[siblingIndex].tilingTreeNodeCasesOrDie().resolvedThroughMustBeFlattenedRecursive() {
            case .tilingContainer(let topLevelSiblingTargetContainer):
                return deepMoveIn(window: node, into: topLevelSiblingTargetContainer, moveDirection: direction, io)
            case .window: // "swap windows"
                let prevBinding = node.unbindFromParent()
                node.bind(to: parent, adaptiveWeight: prevBinding.adaptiveWeight, index: siblingIndex)
                return .succ
        }
    } else {
        return moveOut(tilingNode: node, direction: direction, io, args, env)
    }
}

@MainActor private func hitWorkspaceBoundaries(
    _ node: TreeNode,
    _ workspace: Workspace,
    _ io: CmdIo,
    _ args: MoveCmdArgs,
    _ direction: CardinalDirection,
    _ env: CmdEnv,
) -> BinaryExitCode {
    switch args.boundaries {
        case .workspace:
            switch args.boundariesAction {
                case .stop: return .succ
                case .fail: return .fail
                case .createImplicitContainer:
                    createImplicitContainerAndMoveWindow(node, workspace, direction)
                    return .succ
            }
        case .allMonitorsOuterFrame:
            guard let (monitors, index) = node.nodeMonitorInfo?.findRelativeMonitor(inDirection: direction) else {
                return .fail(io.err("Should never happen. Can't find the current monitor"))
            }

            if monitors.indices.contains(index) {
                let moveNodeToMonitorArgs: MoveNodeToMonitorCmdArgs = switch node {
                    case let window as Window:
                        MoveNodeToMonitorCmdArgs(target: .direction(direction))
                            .with(\.windowId, window.windowId)
                            .with(\.focusFollowsWindow, globalFocus.windowOrNil == window)
                    default:
                        // The selected container (`focus parent`) is only possible for the global focus.
                        // MoveNodeToMonitorCommand resolves the same container from the global focus
                        MoveNodeToMonitorCmdArgs(target: .direction(direction))
                            .with(\.focusFollowsWindow, true)
                }

                return MoveNodeToMonitorCommand(args: moveNodeToMonitorArgs).run(env, io)
            } else {
                return hitAllMonitorsOuterFrameBoundaries(node, workspace, args, direction)
            }
    }
}

@MainActor private func hitAllMonitorsOuterFrameBoundaries(
    _ node: TreeNode,
    _ workspace: Workspace,
    _ args: MoveCmdArgs,
    _ direction: CardinalDirection,
) -> BinaryExitCode {
    switch args.boundariesAction {
        case .stop: return .succ
        case .fail: return .fail
        case .createImplicitContainer:
            createImplicitContainerAndMoveWindow(node, workspace, direction)
            return .succ
    }
}

private let moveOutMacosUnconventionalWindow = "moving macOS fullscreen, minimized windows and windows of hidden apps isn't yet supported. This behavior is subject to change"

@MainActor private func moveOut(
    tilingNode node: TreeNode,
    direction: CardinalDirection,
    _ io: CmdIo,
    _ args: MoveCmdArgs,
    _ env: CmdEnv,
) -> BinaryExitCode {
    let proposedSibling = node.parents.first(where: { proposedSibling in
        return switch proposedSibling.parent?.cases {
            case .tilingContainer(let proposedParent):
                switch proposedParent.lifeStatus {
                    case .alive: proposedParent.orientation == direction.orientation
                    case .mustBeFlattened, .deadOrInvisible: false
                }
            // Stop searching: we have hit the workspace
            case nil, .workspace: true
            // Impossible: tilingContainer's parent can only be a workspace or tilingContainer
            case .floatingWindowsContainer,
                 .macosMinimizedWindowsContainer,
                 .monitor,
                 .workspacesContainer,
                 .macosFullscreenWindowsContainer,
                 .macosHiddenAppsWindowsContainer,
                 .macosPopupWindowsContainer,
                 .scratchpadWindowsContainer: true
        }
    }) as? TilingContainer
    guard let proposedSibling else { return .fail(io.err(bugPrompt())) } // Impossible
    switch proposedSibling.tilingContainerParentCases {
        case .unbound: return .fail
        case .tilingContainer(let parent):
            check(parent.orientation == direction.orientation)
            guard let ownIndex = proposedSibling.ownIndex(in: .all) else { return .fail(io.err(bugPrompt())) }
            node.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: ownIndex + direction.insertionOffset)
            return .succ
        case .workspace(let parent):
            return hitWorkspaceBoundaries(node, parent, io, args, direction, env)
    }
}

@MainActor private func createImplicitContainerAndMoveWindow(
    _ node: TreeNode,
    _ workspace: Workspace,
    _ direction: CardinalDirection,
) {
    let prevRoot = workspace.rootTilingContainer
    prevRoot.unbindFromParent()
    // Force tiles layout
    _ = TilingContainer(parent: workspace, adaptiveWeight: WEIGHT_AUTO, direction.orientation, .tiles, index: 0)
    check(prevRoot != workspace.rootTilingContainer)
    prevRoot.bind(to: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: 0)
    node.bind(to: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: direction.insertionOffset)
}

/// `window` can also be a container (i3-like `focus parent` selection)
@MainActor func deepMoveIn(window: TreeNode, into container: TilingContainer, moveDirection: CardinalDirection, _ io: CmdIo) -> BinaryExitCode {
    let deepTarget = container.tilingTreeNodeCasesOrDie().findDeepMoveInTargetRecursive(moveDirection.orientation)
    switch deepTarget {
        case .tilingContainer(let deepTarget):
            window.bind(to: deepTarget, adaptiveWeight: WEIGHT_AUTO, index: 0)
        case .window(let deepTarget):
            guard let (parent, deepTargetIndex) = deepTarget.nearestAliveTilingParent() else { return .fail(io.err(bugPrompt())) }
            window.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: deepTargetIndex + 1)
    }
    return .succ
}

extension TilingTreeNodeCases {
    @MainActor fileprivate func findDeepMoveInTargetRecursive(_ orientation: Orientation) -> TilingTreeNodeCases {
        switch self {
            case .window:
                self
            case .tilingContainer(let container):
                switch container.lifeStatus {
                    case .alive where container.orientation == orientation:
                        .tilingContainer(container)
                    case .alive, .mustBeFlattened:
                        container.mostRecentInhabitedChild.orDie("Inhabited containers must have at least one inhabited child")
                            .tilingTreeNodeCasesOrDie()
                            .findDeepMoveInTargetRecursive(orientation)
                    case .deadOrInvisible:
                        die("Tombstone containers are skipped by the callers")
                }
        }
    }
}

func shouldFailBecauseFullscreen_nonCancellable(
    window: Window,
    failIfFullscreen: Bool,
    failIfMacosNativeFullscreen: Bool,
) async -> Bool {
    if failIfFullscreen && window.isFullscreen {
        return true
    }
    if failIfMacosNativeFullscreen {
        if true == (try? await window.isMacosFullscreen(.nonCancellable)) {
            return true
        }
    }
    return false
}
