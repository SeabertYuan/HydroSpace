import AppKit
import Common

/// i3: `sticky enable|disable|toggle`. See dev-docs/hydrospace-sticky.md
struct StickyCommand: Command {
    let args: StickyCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true // The flag is part of the closedWindowsCache

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        // Hidden scratchpad windows can't be resolved by resolveTargetOrReportError (they don't belong to any workspace).
        // i3 allows to change the flag of scratchpad windows. It takes effect once the window is shown
        if let windowId = args.windowId, let window = Window.get(byId: windowId), window.isHiddenInScratchpad {
            setSticky(window)
            return .succ
        }
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else { return .fail(io.err(noWindowIsFocused)) }
        if target.selectedContainerOrNil != nil { // i3-like `focus parent` selection
            return .fail(io.err("Containers can't be sticky. Use 'focus child' to select a window"))
        }
        setSticky(window)
        if window.isSticky && !window.isFloating {
            // i3/sway keep the flag for tiling windows. It takes effect once the window is floating
            io.err("Window \(window.windowId) is tiling. It will be sticky once it's floating (e.g. 'layout floating')")
        }
        return .succ
    }

    @MainActor
    private func setSticky(_ window: Window) {
        window.stickyOverride = switch args.action.val {
            case .enable: true
            case .disable: false
            case .toggle: !window.isSticky
        }
        // sway: the window that becomes sticky is moved to the visible workspace of its monitor
        moveStickyWindowToVisibleWorkspaceIfNeeded(window)
    }
}
