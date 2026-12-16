import AppKit
import Common

/// i3: `scratchpad show` and `[criteria] scratchpad show`. See dev-docs/hydrospace-scratchpad.md
struct ScratchpadShowCommand: Command {
    let args: ScratchpadShowCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        // --window-id is a criterion in this command. It must not affect the focus
        var focusArgs = args
        focusArgs.windowId = nil
        guard let focus = focusArgs.resolveTargetOrReportError(env, io) else { return .fail }

        if args.windowId != nil || args.appBundleId != nil {
            return await toggleMatchingWindows(focus, io)
        } else {
            return await toggleWithoutCriteria(focus, io)
        }
    }

    @MainActor
    private func toggleWithoutCriteria(_ focus: LiveFocus, _ io: CmdIo) async -> BinaryExitCode {
        let workspace = focus.workspace
        // 1. The focused window is a scratchpad window => hide it
        if let window = focus.windowOrNil, window.isShownScratchpadWindow {
            return await moveWindowToScratchpad(window, io, restoreFocus: true)
        }
        // 2. There is an unfocused scratchpad window on the workspace => focus it
        if let window = workspace.floatingWindows.first(where: { $0.isShownScratchpadWindow && $0.lifeStatus.isInhabited }) {
            return .from(bool: focusShownScratchpadWindow(window, on: workspace))
        }
        // 3. There is a scratchpad window on another workspace => move it to the workspace (i3 checks all workspaces,
        //    not only visible ones. That's how a shown scratchpad window "follows" you to other workspaces).
        //    Windows on other monitors are preferred
        let otherWorkspaces = Workspace.all.filter { $0 != workspace }.sorted { $0.isVisible && !$1.isVisible }
        for otherWorkspace in otherWorkspaces {
            if let window = otherWorkspace.floatingWindows.first(where: { $0.isShownScratchpadWindow && $0.lifeStatus.isInhabited }) {
                return .from(bool: showScratchpadWindow(window, on: workspace))
            }
        }
        // 4. Show the next hidden scratchpad window
        guard let window = hiddenScratchpadWindows.first(where: { $0.lifeStatus.isInhabited }) else {
            return .fail(io.err("The scratchpad is empty. Use 'move-node-to-scratchpad' to move windows to the scratchpad"))
        }
        return .from(bool: showScratchpadWindow(window, on: workspace))
    }

    @MainActor
    private func toggleMatchingWindows(_ focus: LiveFocus, _ io: CmdIo) async -> BinaryExitCode {
        let windows: [Window]
        if let windowId = args.windowId {
            guard let window = Window.get(byId: windowId) else {
                return .fail(io.err("Invalid <window-id> \(windowId) passed to --window-id"))
            }
            if !window.isScratchpadWindow {
                return .fail(io.err("Window \(windowId) is not a scratchpad window. Use 'move-node-to-scratchpad' first"))
            }
            windows = [window]
        } else if let appBundleId = args.appBundleId {
            windows = allScratchpadWindows.filter { $0.app.rawAppBundleId == appBundleId }
            if windows.isEmpty {
                return .fail(io.err("No scratchpad windows of '\(appBundleId)' app. Use 'move-node-to-scratchpad' first"))
            }
        } else {
            return .fail(io.err(bugPrompt()))
        }
        var result = BinaryExitCode.succ
        var hasShownWindow = false
        for window in windows {
            let exitCode: BinaryExitCode
            if window.isShownScratchpadWindow && window.nodeWorkspace == focus.workspace {
                exitCode = await moveWindowToScratchpad(window, io, restoreFocus: true)
            } else {
                // A batch of matching overlays has one underlying focus, not the previous overlay in the batch.
                exitCode = .from(bool: showScratchpadWindow(window, on: focus.workspace, rememberFocus: !hasShownWindow))
                hasShownWindow = true
            }
            result = result.and(exitCode)
        }
        return result
    }
}
