# Monitor configuration changes: display swap, resolution change, hotplug

## Reports

1. "Switching displays from a smaller one to a bigger one leaves the area as if it were the size of the smaller display."
   Example: you go from the built-in display of a MacBook (1728x1117 pt) to an Apple Studio Display (2560x1440 pt),
   and the Studio Display is now the only display. The tiling layout still fills only a 1728x1117-ish area in the
   top-left corner. Windows of invisible workspaces, which HydroSpace "hides" in the bottom-right corner of the monitor,
   poke out in the middle of the screen at the old bottom-right corner. In the screenshot from the report, Firefox
   shows up at about (1800, 1165). `hydrospace list-monitors` showed the right name, because it reads `NSScreen.screens`
   directly. The layout didn't.
2. "Hotplugging my display is broken": plugging and unplugging the external display.

## Background

Upstream refactored monitors into tree nodes in commits `5c4f72be` ("2/n Prototype Monitor TreeNode") and
`b7175354` ("3/n … Workspaces logically belong to Monitors"). Since then:

- `Monitor` (`Sources/AppBundle/tree/Monitor.swift`) caches a `MonitorInfo` snapshot in `_info`.
- Monitor nodes are stored in `pointToMonitor`, keyed by the monitor's **top-left corner**.
- `Workspace.workspaceMonitorInfo` and `TreeNode.nodeMonitorInfo` return this cached snapshot. Layout, hide-in-corner
  and the decorations all read the monitor through them.
- Only `rearrangeMonitors()` re-matches monitor nodes with `NSScreen.screens`.

In the last release, `v0.21.3-Beta`, `Workspace.workspaceMonitor` was recomputed from `NSScreen.screens` on every access.
So these are **upstream regressions on `main`**, not in any release, which is why there are no upstream issues about them.
They are not HydroSpace regressions. The borders/decorations feature only consumes `workspaceMonitorInfo`.

## Root causes

1. **Stale monitor rects.** `rearrangeMonitors()` ran only when a lookup by top-left corner missed, or when the
   **number** of monitors changed. Some changes do neither:
   - a display at (0, 0) replaced by another display at (0, 0) (report 1)
   - a resolution change
   - a Dock/menu bar change (`visibleRect`)
   - two displays swapping positions

   In these cases, the cached rects stayed forever. Layout, `MacWindow.hideInCorner` (which uses
   `nodeMonitorInfo.visibleRect.bottomRightCorner`) and the decorations overlay (`WorkspaceDecorations.monitorRect`)
   all used the old size.
2. **No refresh on display changes.** Nothing observed `NSApplication.didChangeScreenParametersNotification`, wake
   from sleep, etc. The new configuration was picked up only by the next unrelated refresh session.
3. **Unplugging the display of the focused workspace hid that workspace.** The workspaces of a removed monitor are
   moved to the main monitor as invisible workspaces, and the focused one was no exception. So the focused workspace
   became invisible, and its windows were hidden in the corner while still "focused".
4. **Crash: infinite recursion.** `MonitorInfo.toMonitorOrRearrangeMonitors()` recursed until the lookup hit. A
   `MonitorInfo` obtained before a display was unplugged (refresh sessions have suspension points) never hits, so this
   overflowed the stack. The old code had the comment "Unless, monitor configuration data race happens".
5. **Crash: empty or duplicate `NSScreen.screens`.** Both can happen in transient states during reconfiguration.
   - Empty: `rearrangeMonitors()` died on `orDie()`, and `Point.monitorApproximation` died on `minByOrDie`.
   - Two screens with the same top-left corner: `rearrangeMonitors()` died on `singleOrNil().orDie()`.
6. **Monitor nodes matched by position only.** If the external display became the main display (and took over (0, 0)),
   the workspaces of the built-in display jumped to the external display.
7. **Floating windows stayed off-screen** after their display was removed or the resolution shrank. Floating windows
   were moved only if they were on a different monitor than their workspace.
8. **Decorations panels didn't follow main-display changes.** Panels convert HydroSpace coordinates to AppKit
   coordinates with a y-flip that uses the main monitor height (`appKitFrame`). But `DecorationsController.render`
   skipped re-rendering if the model didn't change, even when the main monitor height had changed. macOS can also move
   the panels itself when a display is removed.

## Fix

- `MonitorInfo.displayId` (`CGDirectDisplayID` from `NSScreen.deviceDescription["NSScreenNumber"]`) identifies the
  physical display.
- `rearrangeMonitors(infos)` matches monitor nodes to the new configuration in three steps:
  1. by `displayId`, so a monitor node follows its physical display wherever it moved
  2. by mutually-closest top-left corners, so in clamshell mode the external display at (0, 0) takes the built-in
     display's workspaces
  3. the rest. New displays get new monitor nodes with a stub workspace. The workspaces of removed displays are moved to
     the main monitor.

  Duplicate top-left corners are deduplicated.
- `gcMonitors(infos)`:
  - Ignores an empty `NSScreen.screens`.
  - Calls `rearrangeMonitors` if the set of monitors changed (count, top-left corners or display ids).
  - Otherwise, refreshes the cached `MonitorInfo` of every monitor node.
  - After a rearrangement, if the focused workspace is invisible, makes it visible on its (new) monitor. i3 does the
    same: when an output is removed, the focused workspace stays focused on the remaining output.
- `layoutWorkspaces()` calls `gcMonitors(monitors)` first, because commands (light sessions) don't call `gcMonitors`.
  It skips the layout if there are no screens.
- `toMonitorOrRearrangeMonitors()` doesn't recurse anymore. If the info is outdated, it falls back to the closest
  monitor. It never rearranges with an empty screen list.
- `Point.monitorApproximation` falls back to `mainMonitorInfo` if there are no screens.
- `layoutFloatingWindow`: within 10 s after a monitor configuration change, floating windows whose center is
  off-screen are moved back on-screen, the same way windows moved between monitors are (proportional position,
  clamped). This is similar to i3's `floating_fix_coordinates`. It's limited in time because some apps hide their
  windows by moving them off-screen on purpose.
- Hidden windows follow automatically:
  - `hideInCorner` uses `nodeMonitorInfo`, which is fresh now, and always re-applies the corner position.
  - `monitorToOptimalHideCorner` is computed from fresh infos.
  - Scratchpad windows are hidden on the fresh `mainMonitorInfo`.
- `GlobalObserver` triggers a debounced refresh on any of these notifications:
  - `NSApplication.didChangeScreenParametersNotification` (hotplug, resolution/arrangement/main-display change,
    Dock/menu bar change, lid close/open)
  - `NSWorkspace.didWakeNotification`
  - `NSWorkspace.screensDidWakeNotification`
  - `NSWorkspace.sessionDidBecomeActiveNotification`

  The refresh works like this:
  1. Wait 200 ms to coalesce the burst of notifications, then run a full refresh.
  2. For 3 s, re-check the monitor configuration every 500 ms and refresh again if it changed, because
     `NSScreen.screens` can lag behind the notifications.
  3. Run a final refresh to pick up windows that macOS has moved off a removed display in the meantime.

  Each refresh also invalidates the decorations cache.
- `DecorationsController` (minimal change): `invalidate()`, and the main monitor height is part of the render cache
  key.

## Tests

`Sources/AppBundleTests/tree/MonitorTest.swift`. Unit tests can simulate any monitor configuration through
`testMonitorInfos`. `setUpWorkspacesForTests()` resets it. The tests cover:

- a smaller display swapped for a bigger one at (0, 0), and back
- a `visibleRect`-only change
- decorations following the change
- plugging in an external display (the built-in display stays main / the external display becomes main)
- unplugging an external display (non-main / main)
- clamshell mode and opening the lid again
- displays swapping positions
- off-screen floating windows after a monitor change, and that nothing happens without a recent monitor change
- an outdated `MonitorInfo` (previously a stack overflow)
- an empty screen list
- duplicate top-left corners

With the old `Monitor.swift`, the outdated-`MonitorInfo` test crashes with SIGSEGV, and most other tests fail.

## Known limitations

- Workspaces of an unplugged display stay on the remaining display when it's plugged back in. i3 behaves the same.
  Use `workspace-to-monitor-force-assignment` to pin workspaces to a display.
- Within 10 s after a monitor change, floating windows that an app deliberately parks off-screen are pulled
  on-screen.

## Manual hotplug checklist

After each step, check:
- `hydrospace list-monitors` shows the new configuration.
- The tiling layout fills each screen.
- No window pokes out of a corner in the middle of a screen.
- Tab bars and borders line up with their windows.
- The focused workspace is still focused and visible.

Steps:

1. Laptop only → plug in the external display (built-in display stays main). The new display gets an empty
   workspace, and the laptop layout doesn't change.
2. Unplug it again. The workspace that was focused on the external display shows up on the laptop. The other
   workspaces of the external display are reachable with `hydrospace workspace <name>`, laid out at the laptop size.
3. Make the external display the main display (System Settings → Displays → drag the menu bar), then unplug and
   replug it.
4. Clamshell: with the external display connected, close the lid. Then open it again.
5. Change the resolution of a display ("More Space" ↔ "Larger Text").
6. Put a floating window near the bottom-right corner of the external display, then unplug it. The window must end
   up fully on the laptop screen.
7. Sleep and wake with the display connected. Unplug while asleep, then wake.
