# Layout keeps the old monitor size after a display change

## Symptom

You switch from a smaller display to a bigger one, e.g. from the built-in display of a MacBook (1728x1117 pt) to an
Apple Studio Display (2560x1440 pt) that is now the only display. The tiling layout still fills only a
1728x1117-ish area in the top-left corner of the big screen. Windows of invisible workspaces, which AeroSpace "hides"
in the bottom-right corner of the monitor, poke out in the middle of the screen at the old bottom-right corner. In
the screenshot from the report, Firefox shows up at about (1800, 1165).

`aerospace list-monitors` showed the right name (`Studio Display`), because it reads `NSScreen.screens` directly.
The layout didn't.

## Root cause

Upstream refactored monitors into tree nodes in commits `5c4f72be` ("2/n Prototype Monitor TreeNode") and
`b7175354` ("3/n … Workspaces logically belong to Monitors"). Since then, `Monitor` (`Sources/AppBundle/tree/Monitor.swift`)
caches a `MonitorInfo` snapshot in `_info`, and monitor nodes are stored in `pointToMonitor`, keyed by the monitor's
**top-left corner**. Only `rearrangeMonitors()` refreshes `_info`, and it runs in just two cases:

1. `MonitorInfo.toMonitorOrRearrangeMonitors()` misses. That means no monitor node exists for that top-left corner.
2. `gcMonitors()` (once per heavy refresh session) sees that the **number** of monitors changed.

When one display at (0, 0) is replaced by another display at (0, 0), neither case applies. The point lookup hits
the old node and the monitor count stays at 1. So the node keeps the old display's `rect` and `visibleRect` for good.
Everything that reads the monitor through the tree then uses the stale rects:

- `Workspace.workspaceMonitorInfo` → `nodeMonitorInfo` → `Monitor.info`
- `layoutWorkspace()` uses `workspaceMonitorInfo.visibleRectPaddedByOuterGaps`, so the layout stays at the old size
- `MacWindow.hideInCorner` uses `nodeMonitorInfo.visibleRect.bottomRightCorner`, so hidden windows sit at the old
  corner, which is visible on the bigger screen
- HydroSpace decorations use `WorkspaceDecorations.monitorRect = workspace.workspaceMonitorInfo.rect`, so the overlay
  panel stays at the old size

The same stale snapshot also appears in these cases:

- a resolution change of the same display ("More space" ↔ "Default")
- a `visibleRect` change of the same display: showing/hiding the Dock, menu bar auto-hide, moving the Dock

There is a second, smaller problem. Nothing observed `NSApplication.didChangeScreenParametersNotification`, so after
a display change nothing re-laid out the windows until some other event triggered a refresh session.

## Upstream status

This is an **upstream AeroSpace regression on `main`**. It is not in any release: the latest tag, `v0.21.3-Beta`,
doesn't contain `5c4f72be`. It is not a HydroSpace regression. The borders/decorations changes only consume
`workspaceMonitorInfo`. In v0.21.3, `Workspace.workspaceMonitor` was recomputed on every access from
`globalUnsortedMonitorInfos` (`visibleWorkspaceToScreenPoint[self]?.monitorApproximation`), so it was always up to
date. I found no upstream issue about it. That's expected, because the code isn't released yet.

## Fix

- `gcMonitors(_ monitorInfos = globalUnsortedMonitorInfos)` now syncs the monitor nodes with the actual
  configuration. If the set of top-left corners changed, it calls `rearrangeMonitors(monitorInfos)` as before.
  Otherwise, it refreshes `_info` of every monitor node with the fresh `MonitorInfo` at the same top-left corner.
  Monitor node identity is kept, so workspaces stay bound to their monitor.
- `layoutWorkspaces()` calls `gcMonitors(monitors)` with the monitor infos it has already fetched. Without this, a
  command running in a light session (which doesn't call `gcMonitors`) could still lay out windows with stale rects.
- `GlobalObserver` now observes `NSApplication.didChangeScreenParametersNotification` and schedules a complete
  refresh session. Layout, window hiding and decorations follow a display change right away.
- Test support: `globalUnsortedMonitorInfos` and `mainMonitorInfo` read `testMonitorInfos` in unit tests. Tests can
  set this to simulate a monitor configuration change. `setUpWorkspacesForTests()` resets it.
  `Sources/AppBundleTests/tree/MonitorTest.swift` covers:
  - a smaller display swapped for a bigger one at the same origin, and back
  - a `visibleRect`-only change
  - decorations following the change
  - clamshell mode (2 displays → the external one only)

  Without the fix, every test except the clamshell one fails. The clamshell case already worked through
  `rearrangeMonitors`.

## How to verify manually

1. Switch from the built-in display to the external one (close the lid, or pick a single display in System
   Settings → Displays), or change the resolution of the current display.
2. `aerospace list-monitors` should show the new monitor.
3. The tiling layout should fill the whole new screen. Windows of invisible workspaces must not poke out in the middle
   of the screen. Tab bars/borders should line up with their windows.
