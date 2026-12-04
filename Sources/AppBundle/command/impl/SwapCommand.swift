import AppKit
import Common

struct SwapCommand: Command {
    let args: SwapCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache: Bool = true

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard let target = args.resolveTargetOrReportError(env, io) else {
            return .fail
        }

        guard let currentWindow = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }

        let currentNode: TreeNode = target.selectedContainerOrNil ?? currentWindow // i3-like `focus parent` selection
        let targetWindow: Window?
        switch args.target.val {
            case .direction(let direction):
                switch currentNode.closestParent(hasInhabitedChildrenInDirection: direction, withLayout: nil) {
                    case let (parent, _, neighborIndex)?:
                        targetWindow = parent.children[neighborIndex].findInhabitedLeafWindowRecursive(snappedTo: direction.opposite)
                    case nil where args.wrapAround:
                        targetWindow = target.workspace.findInhabitedLeafWindowRecursive(snappedTo: direction.opposite)
                    case nil:
                        return .fail
                }
            case .dfsNextPrev(let nextPrev):
                let windows = target.workspace.rootTilingContainer.allInhabitedLeafWindowsRecursive
                let anchor: Window? = switch target.selectedContainerOrNil {
                    case let container?:
                        nextPrev == .dfsNext
                            ? container.allInhabitedLeafWindowsRecursive.last
                            : container.allInhabitedLeafWindowsRecursive.first
                    case nil: currentWindow
                }
                guard let currentIndex = windows.firstIndex(where: { $0 == anchor }) else {
                    return .fail
                }
                var targetIndex = switch nextPrev {
                    case .dfsNext: currentIndex + 1
                    case .dfsPrev: currentIndex - 1
                }
                if !(0 ..< windows.count).contains(targetIndex) {
                    if !args.wrapAround {
                        return .fail
                    }
                    targetIndex = (targetIndex + windows.count) % windows.count
                }
                targetWindow = windows[targetIndex]
        }

        guard let targetWindow else {
            return .fail
        }

        if targetWindow.parents.contains(where: { $0 === currentNode }) {
            return .fail(io.err("Can't swap the selected container with its own window"))
        }
        swapWindows(mruDominant: currentNode, targetWindow)

        if args.swapFocus {
            return .from(bool: targetWindow.focusWindow())
        }
        return .succ
    }
}
