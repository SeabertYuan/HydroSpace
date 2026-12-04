import AppKit
import Common

struct JoinWithCommand: Command {
    let args: JoinWithCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        let direction = args.direction.val
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }
        let currentNode: TreeNode = target.selectedContainerOrNil ?? window // i3-like `focus parent` selection
        guard let (parent, _, neighborIndex) = currentNode.closestParent(hasInhabitedChildrenInDirection: direction, withLayout: nil) else {
            return .fail(io.err("No windows in the specified direction"))
        }
        let joinWithTarget = parent.children[neighborIndex]
        switch joinWithTarget.tilingTreeNodeCasesOrDie().resolvedThroughMustBeFlattenedRecursive() {
            case .tilingContainer(let container):
                return deepMoveIn(window: currentNode, into: container, moveDirection: direction, io)
            case .window:
                let prevBinding = joinWithTarget.unbindFromParent()
                let newParent = TilingContainer(
                    parent: parent,
                    adaptiveWeight: prevBinding.adaptiveWeight,
                    parent.orientation.opposite,
                    .tiles,
                    index: prevBinding.index,
                )
                currentNode.unbindFromParent()

                joinWithTarget.bind(to: newParent, adaptiveWeight: WEIGHT_AUTO, index: 0)
                currentNode.bind(to: newParent, adaptiveWeight: WEIGHT_AUTO, index: direction.isPositive ? 0 : INDEX_BIND_LAST)
                return .succ
        }
    }
}
