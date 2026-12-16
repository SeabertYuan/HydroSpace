import Common

// i3/sway-like sticky floating windows. See dev-docs/hydrospace-sticky.md for the design

extension Window {
    /// i3 `con->sticky` / sway `is_sticky`: the flag set by the `sticky` command.
    /// By default, scratchpad windows are sticky if `scratchpad.sticky` is enabled (HydroSpace default: true).
    /// The flag is kept for tiling windows, but it only takes effect while the window is floating (see ``isEffectivelySticky``)
    @MainActor var isSticky: Bool { stickyOverride ?? (scratchpadState != nil && config.scratchpad.sticky) }

    /// sway `container_is_sticky`: the window follows the visible workspace of its monitor.
    /// Only floating windows (shown scratchpad windows are floating windows) can be effectively sticky
    @MainActor var isEffectivelySticky: Bool { isSticky && parent is FloatingWindowsContainer }
}

/// Called whenever `newVisibleWorkspace` replaces `prevVisibleWorkspace` as the visible workspace of a monitor.
/// That's the single choke point for all workspace switches (`workspace`, `workspace-back-and-forth`, `summon-workspace`,
/// `move-workspace-to-monitor`, focusing a window on an invisible workspace, clicking a monitor, ...).
///
/// Sticky windows of the previously visible workspace are moved to the newly visible one (sway `seat_set_workspace_focus`).
/// The window keeps its position and size: it never leaves the monitor, so it doesn't flicker through the corner.
/// Moving the window doesn't change the focus. See ``Workspace/focusWorkspace(keepingStickyFocusOf:)``
@MainActor
func pushStickyWindows(from prevVisibleWorkspace: Workspace, to newVisibleWorkspace: Workspace) {
    if prevVisibleWorkspace == newVisibleWorkspace { return }
    let stickyWindows = prevVisibleWorkspace.floatingWindows.filter(\.isEffectivelySticky)
    // Save the destination's own focus before binding any sticky overlays raises its floating MRU branch.
    if stickyWindows.contains(where: \.isShownScratchpadWindow) {
        newVisibleWorkspace.focusBeforeScratchpad = newVisibleWorkspace.scratchpadFallbackFocus
    }
    for window in stickyWindows {
        window.bindAsFloatingWindow(to: newVisibleWorkspace)
    }
}

/// Makes sure that the sticky window is on the visible workspace of its monitor.
/// sway: a window that becomes sticky (`sticky enable`) is moved to the visible workspace of its output
@MainActor
func moveStickyWindowToVisibleWorkspaceIfNeeded(_ window: Window) {
    guard window.isEffectivelySticky, let workspace = window.nodeWorkspace, !workspace.isVisible else { return }
    let visibleWorkspace = workspace.workspaceMonitorInfo.visibleWorkspace
    if visibleWorkspace != workspace {
        window.bindAsFloatingWindow(to: visibleWorkspace)
    }
}
