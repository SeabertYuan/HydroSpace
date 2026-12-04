import AppKit
import Common

struct SplitCommand: Command {
    let args: SplitCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        if config.enableNormalizationFlattenContainers {
            return .fail(io.err("'split' has no effect when 'enable-normalization-flatten-containers' normalization enabled. My recommendation: keep the normalizations enabled, and prefer 'join-with' over 'split'."))
        }
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }
        if let container = target.selectedContainerOrNil { // i3-like `focus parent`: split the whole container
            guard let parent = container.parent as? TilingContainer else { return .fail(io.err(bugPrompt())) }
            splitTilingNode(container, parent)
            return .succ
        }
        switch window.windowParentCases {
            case nil: return .fail(io.err(bugPrompt()))
            case .floatingWindowsContainer:
                // Nothing to do for floating and macOS native fullscreen windows
                return .fail(io.err("Can't split floating windows"))
            case .tilingContainer(let parent):
                splitTilingNode(window, parent)
                return .succ
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer:
                return .fail(io.err("Can't split macos fullscreen, minimized windows and windows of hidden apps. This behavior may change in the future"))
            case .macosPopupWindowsContainer, .scratchpadWindowsContainer:
                return .fail(io.err(bugPrompt())) // Impossible
        }
    }

    @MainActor private func splitTilingNode(_ node: TreeNode, _ parent: TilingContainer) {
        let orientation: Orientation = switch args.arg.val {
            case .vertical: .v
            case .horizontal: .h
            case .opposite: parent.orientation.opposite
        }
        if parent.inhabitedChildren.count == 1 {
            parent.changeOrientation(orientation)
        } else {
            let data = node.unbindFromParent()
            let newParent = TilingContainer(
                parent: parent,
                adaptiveWeight: data.adaptiveWeight,
                orientation,
                .tiles,
                index: data.index,
            )
            node.bind(to: newParent, adaptiveWeight: WEIGHT_AUTO, index: 0)
        }
    }
}
