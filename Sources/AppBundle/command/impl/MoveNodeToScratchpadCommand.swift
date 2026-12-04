import AppKit
import Common

/// i3: `move scratchpad`. See dev-docs/hydrospace-scratchpad.md
struct MoveNodeToScratchpadCommand: Command {
    let args: MoveNodeToScratchpadCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        // Hidden scratchpad windows can't be resolved by resolveTargetOrReportError (they don't belong to any workspace)
        if let windowId = args.windowId, let window = Window.get(byId: windowId), window.isHiddenInScratchpad {
            return .succ // Already hidden
        }
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else { return .fail(io.err(noWindowIsFocused)) }
        if target.selectedContainerOrNil != nil { // i3-like `focus parent` selection
            return .fail(io.err("Containers can't be moved to the scratchpad. Use 'focus child' to select a window"))
        }
        return await moveWindowToScratchpad(window, io)
    }
}
