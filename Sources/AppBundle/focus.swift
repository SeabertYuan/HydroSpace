import AppKit
import Common

enum EffectiveLeaf {
    case window(Window)
    case emptyWorkspace(Workspace)
}
extension LiveFocus {
    var asLeaf: EffectiveLeaf {
        if let windowOrNil { .window(windowOrNil) } else { .emptyWorkspace(workspace) }
    }
}

/// This object should be only passed around but never memorized
/// Alternative name: ResolvedFocus
struct LiveFocus: HydroAny, Equatable {
    let windowOrNil: Window?
    var workspace: Workspace
    /// i3-like `focus parent` selection (HydroSpace). See ``focusedNode``.
    /// Only the global focus (``globalFocus``) can have it.
    /// If non-nil, it's guaranteed to be an alive non-root TilingContainer that contains ``windowOrNil``
    var selectedContainerOrNil: TilingContainer? = nil

    /// The node that commands should act on: the selected container (if any) or the window
    var focusedNodeOrNil: TreeNode? { selectedContainerOrNil ?? windowOrNil }

    @MainActor fileprivate var frozen: FrozenFocus {
        return FrozenFocus(
            windowId: windowOrNil?.windowId,
            workspaceName: workspace.name,
            monitorId_oneBased: workspace.workspaceMonitorInfo.monitorId_oneBased ?? 0,
        )
    }
}

/// "old", "captured", "frozen in time" Focus
/// It's safe to keep a hard reference to this object.
/// Unlike in LiveFocus, information inside FrozenFocus isn't guaranteed to be self-consistent.
/// window - workspace - monitor relation could change since the moment object was created
private struct FrozenFocus: HydroAny, Equatable, Sendable {
    let windowId: OpaqueWindowId?
    let workspaceName: String
    // monitorId is not part of the focus. We keep it here only for 'on-focused-monitor-changed' to work
    let monitorId_oneBased: Int

    @MainActor var live: LiveFocus { // Important: don't access focus.monitorId here. monitorId is not part of the focus. Always prefer workspace
        let window: Window? = windowId.flatMap { Window.get(byId: $0) }
        let workspace = Workspace.get(byName: workspaceName)

        let workspaceFocus = workspace.toLiveFocus()
        let windowFocus = window?.toLiveFocusOrNil() ?? workspaceFocus

        return workspaceFocus.workspace != windowFocus.workspace
            ? workspaceFocus // If window and workspace become separated prefer workspace
            : windowFocus
    }
}

@MainActor private var _focus: FrozenFocus = {
    let monitor = mainMonitorInfo
    return FrozenFocus(windowId: nil, workspaceName: monitor.visibleWorkspace.name, monitorId_oneBased: monitor.monitorId_oneBased ?? 0)
}()

/// Global focus.
/// Commands must be cautious about accessing this property directly. There are legitimate cases.
/// But, in general, commands must firstly check --window-id, --workspace, HYDROSPACE_WINDOW_ID env and
/// HYDROSPACE_WORKSPACE env before accessing the global focus.
@MainActor var globalFocus: LiveFocus {
    var focus = _focus.live
    if let selection = _selectedContainer, let container = selection.container,
       focus.windowOrNil?.windowId == selection.windowId, isValidContainerSelection(container, focus)
    {
        focus.selectedContainerOrNil = container
    }
    return focus
}

// ======================================== i3-like `focus parent` / `focus child` (HydroSpace)
// See dev-docs/hydrospace-focus-parent.md

/// The container selected by `focus parent`. macOS can't focus containers, so the native focus stays on the
/// `globalFocus.windowOrNil` leaf (just like in i3). The selection is validated on every read (see
/// ``isValidContainerSelection(_:_:)``) and dropped in ``setFocus(to:)`` whenever the focus changes
@MainActor private var _selectedContainer: ContainerSelection? = nil
private struct ContainerSelection {
    weak var container: TilingContainer?
    /// The focused window at the moment of selection. If the focused window changes, the selection is invalid
    let windowId: OpaqueWindowId
}

/// i3 "focused container": the container selected by `focus parent`, or the focused window otherwise.
/// nil if the focused workspace is empty.
/// Use it to visualize the focus (e.g. to draw the focus border around the whole selected container)
@MainActor var focusedNode: TreeNode? { globalFocus.focusedNodeOrNil }

/// Select `container` in addition to the focused window (`focus parent`). Pass nil to reset the selection back
/// to the window. The container must contain the currently focused window. Returns false if the selection is invalid
@MainActor func setSelectedContainer(_ container: TilingContainer?) -> Bool {
    guard let container else {
        _selectedContainer = nil
        return true
    }
    let focus = _focus.live
    guard let window = focus.windowOrNil, isValidContainerSelection(container, focus) else { return false }
    _selectedContainer = ContainerSelection(container: container, windowId: window.windowId)
    return true
}

@MainActor private func isValidContainerSelection(_ container: TilingContainer, _ focus: LiveFocus) -> Bool {
    guard let window = focus.windowOrNil else { return false }
    return container.lifeStatus == .alive &&
        container.parent is TilingContainer && // non-root and bound
        container.nodeWorkspace == focus.workspace &&
        window.parents.contains(where: { $0 === container })
}

@MainActor func setFocus(to newFocus: LiveFocus) -> Bool {
    if _focus == newFocus.frozen { return true }
    let oldFocus = globalFocus
    // Normalize mruWindow when focus away from a workspace
    if oldFocus.workspace != newFocus.workspace {
        oldFocus.windowOrNil?.markAsMostRecentChild()
    }

    _focus = newFocus.frozen
    _selectedContainer = nil // Any focus change resets the `focus parent` selection
    let status = newFocus.workspace.workspaceMonitorInfo.setVisibleWorkspace(newFocus.workspace)

    newFocus.windowOrNil?.markAsMostRecentChild()
    return status
}
extension Window {
    @MainActor func focusWindow() -> Bool {
        if let focus = toLiveFocusOrNil() {
            return setFocus(to: focus)
        } else {
            // todo We should also exit-native-hidden/unminimize[/exit-native-fullscreen?] window if we want to fix ID-B6E178F2
            //      and retry to focus the window. Otherwise, it's not possible to focus minimized/hidden windows
            return false
        }
    }

    @MainActor func toLiveFocusOrNil() -> LiveFocus? { visualWorkspace.map { LiveFocus(windowOrNil: self, workspace: $0) } }
}
extension Workspace {
    @MainActor func focusWorkspace() -> Bool { focusWorkspace(keepingStickyFocusOf: globalFocus.windowOrNil) }

    /// i3 `output_push_sticky_windows`: if the previously focused window is a sticky window that was pushed to this
    /// workspace (because the workspace became visible on the window's monitor), the window keeps the focus.
    /// `prevFocusedWindow` must be captured before the workspace becomes visible. See dev-docs/hydrospace-sticky.md
    @MainActor func focusWorkspace(keepingStickyFocusOf prevFocusedWindow: Window?) -> Bool {
        let result = setFocus(to: toLiveFocus())
        if result, let prevFocusedWindow, prevFocusedWindow.isEffectivelySticky, prevFocusedWindow.nodeWorkspace == self,
           globalFocus.windowOrNil != prevFocusedWindow
        {
            return prevFocusedWindow.focusWindow()
        }
        return result
    }

    func toLiveFocus() -> LiveFocus {
        // todo unfortunately mostRecentWindowRecursive may recursively reach empty rootTilingContainer
        //      while floating or macos unconventional windows might be presented
        if let wd = mostRecentWindowRecursive ?? anyLeafWindowRecursive {
            LiveFocus(windowOrNil: wd, workspace: self)
        } else {
            LiveFocus(windowOrNil: nil, workspace: self) // emptyWorkspace
        }
    }
}

@MainActor private var _lastKnownFocus: FrozenFocus = _focus

// Used by workspace-back-and-forth
@MainActor var _prevFocusedWorkspaceName: String? = nil {
    didSet {
        prevFocusedWorkspaceDate = .now
    }
}
@MainActor var prevFocusedWorkspaceDate: Date = .distantPast
@MainActor var prevFocusedWorkspace: Workspace? { _prevFocusedWorkspaceName.map { Workspace.get(byName: $0) } }

// Used by focus-back-and-forth
@MainActor private var _prevFocus: FrozenFocus? = nil
@MainActor var prevFocus: LiveFocus? { _prevFocus?.live.takeIf { $0 != globalFocus } }

@MainActor private var onFocusChangedRecursionGuard = false
// Should be called in refreshSession
@MainActor func checkOnFocusChangedCallbacks_nonCancellable() async {
    if refreshSessionEvent?.isStartup == true {
        return
    }
    let focus = globalFocus
    let frozenFocus = focus.frozen
    var hasFocusChanged = false
    var hasFocusedWorkspaceChanged = false
    var hasFocusedMonitorChanged = false
    if frozenFocus != _lastKnownFocus {
        _prevFocus = _lastKnownFocus
        hasFocusChanged = true
    }
    if frozenFocus.workspaceName != _lastKnownFocus.workspaceName {
        _prevFocusedWorkspaceName = _lastKnownFocus.workspaceName
        hasFocusedWorkspaceChanged = true
    }
    if frozenFocus.monitorId_oneBased != _lastKnownFocus.monitorId_oneBased {
        hasFocusedMonitorChanged = true
    }
    _lastKnownFocus = frozenFocus

    if onFocusChangedRecursionGuard { return }
    onFocusChangedRecursionGuard = true
    defer { onFocusChangedRecursionGuard = false }
    if hasFocusChanged {
        _ = await onFocusChanged(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut, focus)
    }
    if let _prevFocusedWorkspaceName, hasFocusedWorkspaceChanged {
        onWorkspaceChanged(_prevFocusedWorkspaceName, frozenFocus.workspaceName, focus)
    }
    if hasFocusedMonitorChanged {
        _ = await onFocusedMonitorChanged(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut, focus)
    }
}

@MainActor func onFocusedMonitorChanged(_ env: CmdEnv, _ io: CmdIo, _ focus: LiveFocus) async -> Int32ExitCode {
    broadcastEvent(.focusedMonitorChanged(
        workspace: focus.workspace.name,
        monitorId_oneBased: focus.workspace.workspaceMonitorInfo.monitorId_oneBased ?? 0,
    ))
    return await config.onFocusedMonitorChanged.run(env.withFocus(focus), io)
}

@MainActor func onFocusChanged(_ env: CmdEnv, _ io: CmdIo, _ focus: LiveFocus) async -> Int32ExitCode {
    broadcastEvent(.focusChanged(
        windowId: focus.windowOrNil?.windowId,
        workspace: focus.workspace.name,
    ))
    return await config.onFocusChanged.run(env.withFocus(focus), io)
}

@MainActor private func onWorkspaceChanged(_ oldWorkspace: String, _ newWorkspace: String, _ focus: LiveFocus) {
    broadcastEvent(.workspaceChanged(
        workspace: newWorkspace,
        prevWorkspace: oldWorkspace,
    ))
    if let exec = config.execOnWorkspaceChange.first {
        let process = Process()
        process.executableURL = URL(filePath: exec)
        process.arguments = Array(config.execOnWorkspaceChange.dropFirst())
        var environment = config.execConfig.envVariables
        environment[HYDROSPACE_FOCUSED_WORKSPACE] = newWorkspace
        environment[HYDROSPACE_PREV_WORKSPACE] = oldWorkspace
        switch focus.asLeaf {
            case .emptyWorkspace(let w):
                environment[HYDROSPACE_WORKSPACE] = w.name
                environment[HYDROSPACE_WINDOW_ID] = nil
            case .window(let w):
                environment[HYDROSPACE_WORKSPACE] = nil
                environment[HYDROSPACE_WINDOW_ID] = w.windowId.description
        }
        process.environment = environment
        _ = Result { try process.run() }
    }
}
