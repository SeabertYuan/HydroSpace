# HydroSpace: i3/sway-like sticky floating windows

User-facing docs: `docs/guide.adoc#sticky-windows`, `docs/hydrospace-sticky.adoc`, `docs/guide.adoc#scratchpad`
(`scratchpad.sticky`), `%{window-is-sticky}` in `docs/util/interpolation-vars-window.adoc`.

## Motivation

User report: "When I change desktops it keeps the scratchpad window away, so I have to toggle it off and on again to see it.
On sway and i3 it's always pinned." Vanilla i3/sway don't make scratchpad windows sticky. They have a separate
`sticky enable|disable|toggle` command for floating windows, and users typically configure
`for_window [...] move scratchpad, sticky enable`. HydroSpace implements `sticky` and makes shown scratchpad windows
sticky by default (`scratchpad.sticky = true`).

## References

- i3 userguide §6.6 "Sticky floating windows"; i3 `src/workspace.c` `workspace_show` → `src/output.c`
  `output_push_sticky_windows(old_focus)`: for every output, sticky floating cons of all workspaces of that output are moved
  to the visible workspace. If the sticky window contained the previously focused con, it's activated again (it keeps focus).
- sway `sway/input/seat.c` `seat_set_workspace_focus`: sticky floaters of the output's *previously active* workspace are moved
  to the new workspace. `container_is_sticky` = `is_sticky && floating`. `sway/commands/sticky.c`: enabling moves the
  container to the active workspace of its output. `sway/commands/move.c`: "Can't move sticky container to another
  workspace on the same output".

## Model

- `Window.stickyOverride: Bool?` (`tree/Window.swift`) - the flag set by the `sticky` command. `nil` = default.
- `Window.isSticky` (`tree/sticky.swift`) = `stickyOverride ?? (scratchpadState != nil && config.scratchpad.sticky)`.
  i3's `con->sticky`. Exposed as `%{window-is-sticky}`.
  - The scratchpad default is computed, not stored: `reload-config` changes it live, and it naturally disappears when the
    window leaves the scratchpad (`layout tiling` clears `scratchpadState`). An explicit `sticky disable` on a scratchpad
    window wins and survives hide/show (i3: hidden scratchpad windows keep the flag).
- `Window.isEffectivelySticky` = `isSticky && parent is FloatingWindowsContainer` (sway `container_is_sticky`). The flag is
  inert for tiling windows, hidden scratchpad windows, minimized/fullscreen/hidden-app windows.

## The choke point

All visible workspace changes go through `WorkspacesContainer.setVisibleWorkspace` (`tree/WorkspacesContainerEx.swift`):
`setFocus` (→ `workspace`, `workspace-back-and-forth`, `focus`, native focus/cmd-tab, monitor click,
`move-node-to-workspace --focus-follows-window`), `summon-workspace`, `move-workspace-to-monitor`, stub workspaces,
closedWindowsCache restoration. When the visible workspace changes, `pushStickyWindows(from:to:)` rebinds effectively sticky
windows of the previously visible workspace *of the same container (monitor)* into the floating container of the newly
visible one. The previous name can be stale (the workspace was moved to another monitor) - then nothing is pushed.

Sway semantics (only the previously visible workspace) rather than i3's (all workspaces of the output) were chosen:
the result is the same in the normal case, and sticky windows on invisible workspaces can only appear in edge cases
(e.g. monitor disconnect), where silently teleporting them on the next unrelated switch is surprising.

Position/size: the window stays in the same monitor, so `layoutFloatingWindow` (which moves floating windows only if the
window's monitor doesn't show the window's workspace) doesn't touch it, and since the rebind happens before the next
layout, it's never hidden in the corner (no flicker).

## Focus

- Pushing doesn't change the focus by itself (`setFocus` computes the target before the workspace becomes visible).
- i3: if the sticky window was focused, it stays focused. Implemented in `Workspace.focusWorkspace()` (all "switch to
  workspace" paths) via `focusWorkspace(keepingStickyFocusOf:)`: after the switch, if the previously focused window is
  effectively sticky and now belongs to the workspace, focus it. `summon-workspace` captures the focused window before it
  changes the visible workspace. Focusing a *specific* window on another workspace focuses that window (i3: same).
- Sway doesn't keep the focus on the sticky window (it focuses the new workspace's focus-inactive). We follow i3.
- If the newly visible workspace is empty, HydroSpace's focus model resolves to the sticky window (a workspace with windows
  always has a focused window), whereas i3 would focus the empty workspace.
- Bind marks the pushed window as most recent child of the new workspace's floating container. `setFocus` marks the actual
  focus target afterwards, so MRU-based focus is not affected.

## Commands

- `sticky [--window-id <id>] (enable|disable|toggle)` - `StickyCommand`. Sets `stickyOverride` (toggle flips `isSticky`).
  Enabling a floating window on an invisible workspace moves it to the visible workspace of its monitor (sway).
  Tiling window: succeeds, sets the flag, prints a hint to stderr (i3/sway keep the flag; it's inert).
  `--window-id` may point to a hidden scratchpad window (like `move-node-to-scratchpad`). Fails if a container is selected
  with `focus parent` (i3 `con_is_sticky` handles containers; not supported here). `shouldResetClosedWindowsCache = true`.
- `move-node-to-workspace`: fails for an effectively sticky window if the target workspace is on the same monitor (sway),
  unless `--focus-follows-window` (then the target becomes visible, the window would be there anyway). Moving to another
  monitor's workspace is allowed.
- `scratchpad-show`: unchanged. With sticky scratchpad windows rule 3 ("move a shown window from another workspace") only
  triggers for windows on other monitors or non-sticky windows.

## Persistence

`FrozenWorld.stickyOverrides` (closedWindowsCache) stores the explicit flags of all windows (incl. hidden scratchpad
windows) and restores them after the lock screen. Persist-layout saves `FrozenWindow.stickyOverride` to disk and
restores it after a HydroSpace restart (see `dev-docs/hydrospace-persist-layout.md`).

## Tests

`Sources/AppBundleTests/command/StickyCommandTest.swift`. The multi-monitor test uses the `testMonitorInfos` unit-test hook in
`model/MonitorInfo.swift` (byte-identical to the one on `fix/monitor-resize`, so the merge is clean).

## Known limitations

- Only windows; containers selected with `focus parent` can't be sticky.
- When a monitor is disconnected, its workspaces (incl. sticky windows) move to the main monitor as invisible workspaces;
  the sticky windows show up again when their workspace is visited.
- macOS native fullscreen / minimized windows aren't sticky until they come back as floating windows.
