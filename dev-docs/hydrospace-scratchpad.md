# HydroSpace: i3-like scratchpad

User-facing docs: `docs/guide.adoc#scratchpad`, `docs/hydrospace-move-node-to-scratchpad.adoc`,
`docs/hydrospace-scratchpad-show.adoc`, `docs/hydrospace-list-windows.adoc` (`--scratchpad`).

## Model

- `scratchpadWindowsContainer` (`Sources/AppBundle/tree/scratchpad.swift`) is a global singleton
  `ScratchpadWindowsContainer: TreeNode` with `parent: NilTreeNode.instance`, the same pattern as
  `macosMinimizedWindowsContainer`. It isn't a `Workspace`, so it's naturally excluded from
  `Workspace.all`, `list-workspaces`, `workspace next/prev`, `summon-workspace`, monitor assignment,
  workspace garbage collection and `Workspace.get(byName:)`. No magic workspace name is reserved.
- New cases: `TreeNodeCases.scratchpadWindowsContainer`, `NonLeafTreeNodeCases`, `WindowParentCases`
  and `ChildParentRelation.scratchpadWindow`. All exhaustive switches were updated (mostly "impossible"/"nothing to do").
- Children order = order of `scratchpad-show`: hidden windows are appended to the end, the first one is shown first
  (FIFO, like i3's `__i3_scratch` workspace). Hide + show therefore cycles through windows.
- `Window.scratchpadState: ScratchpadState?` (`nil` = not a scratchpad window):
  - `.fresh` - moved to the scratchpad and never shown (i3 `SCRATCHPAD_FRESH`). The next show resizes the window to
    `config.scratchpad.window-{width,height}-percent` of the monitor visible rect (0 = keep the window size) and centers it.
  - `.changed` - was shown at least once (i3 `SCRATCHPAD_CHANGED`). Keeps size and (proportional) position.
- A window is
  - *hidden* scratchpad window: `parent is ScratchpadWindowsContainer`
  - *shown* scratchpad window: `scratchpadState != nil && parent is FloatingWindowsContainer`
- `Window.isFloating` is `true` for hidden scratchpad windows (i3: scratchpad windows are floating).
- Shown scratchpad windows are sticky by default (`scratchpad.sticky`, HydroSpace deviation from i3). The default is
  computed from `scratchpadState` in `Window.isSticky`; `sticky disable` overrides it. See dev-docs/hydrospace-sticky.md
- `layout tiling` (and `layout floating tiling`) clears `scratchpadState` (i3: `floating toggle` removes the window
  from the scratchpad). `layout floating` clears it as well, so a stale state can never re-appear.
  Minimize/native fullscreen/hidden app round trips keep the state (the window returns to the floating container).

## Hiding

`layoutWorkspaces()` in `layout/refresh.swift` hides every scratchpad window with `MacWindow.hideInCorner` in the corner
of the main monitor (`hideInCorner(_:on:)` got an optional monitor argument, because the container has no monitor).
`unhideFromCorner` falls back to the main monitor for scratchpad windows. When the server is disabled (`enable off`),
scratchpad windows are unhidden like all other windows. `showScratchpadWindow` calls `forgetPositionBeforeHidingInCorner()`
for fresh windows, so that the next layout doesn't move them back to the pre-hide position.

## Commands

- `move-node-to-scratchpad [--window-id]` - `moveWindowToScratchpad()`. Remembers `lastFloatingSize`, resets
  `isFullscreen`, sets `.fresh` unless the window was already a scratchpad window. No-op for hidden windows.
  macOS fullscreen/minimized/hidden-app windows are rejected.
- `scratchpad-show` - i3 `scratchpad_show` algorithm:
  1. focused window is a shown scratchpad window -> hide it
  2. a shown scratchpad window on the focused workspace -> focus it
  3. a shown scratchpad window on another workspace (visible or not, other monitors first) -> move it here, focus.
     Same as i3 (it walks all_cons and only skips the internal __i3_scratch workspace). With `scratchpad.sticky = true` (default)
     shown scratchpad windows are sticky and follow workspace switches on their monitor by themselves
     (see dev-docs/hydrospace-sticky.md), so the rule matters for windows on other monitors and for non-sticky windows
     (`sticky disable`, `scratchpad.sticky = false`)
  4. show the first hidden scratchpad window, focus; fail if the scratchpad is empty
- Hiding with `scratchpad-show` restores the window that was active underneath the overlay, not the first DFS leaf.
  `Workspace.focusBeforeScratchpad` is a weak, workspace-local return target, captured before showing/focusing a scratchpad
  (and before sticky windows are pushed into a workspace). A stale/closed/moved/minimized/tombstone target is ignored;
  fallback walks the existing tree MRU order, skipping empty branches and unavailable windows. Only hiding the currently
  focused scratchpad restores focus, so criteria hides don't override intentional focus changes. Ordinary
  `move-node-to-scratchpad` keeps its existing focus behavior.
- `scratchpad-show --window-id <id>` / `--app-bundle-id <id>` - i3 `[criteria] scratchpad show`: for each matching scratchpad
  window (hidden or shown): if shown on the focused workspace -> hide, otherwise show on the focused workspace (moving it from
  another workspace if needed) and focus. `--window-id` is a criterion here and doesn't change the command's focus target.
- `list-windows --scratchpad` - hidden + shown scratchpad windows; combinable with `--pid`, `--app-bundle-id`, formatting flags.
  `--all`/`--monitor`/`--workspace` never include hidden windows. `%{window-layout}` = `scratchpad` for hidden windows,
  workspace/monitor vars are `NULL-WORKSPACE`/`NULL-MONITOR`.
- `resolveTargetOrReportError` reports a dedicated error when `--window-id`/`HYDROSPACE_WINDOW_ID` points to a hidden
  scratchpad window (it has no workspace, so no command can operate on it).
- `on-window-detected` allows `run = 'move-node-to-scratchpad'` (no restriction needed).
- `focus parent` (feature/focus-parent): `move-node-to-scratchpad` fails when a container is selected (i3 can move
  containers to the scratchpad; not supported here). `focus parent` on a shown scratchpad window fails like on any
  floating window.
- Decorations (feature/borders): `buildDecorationsModel` only visits visible workspaces, so hidden scratchpad windows get
  no decorations; shown ones are in the floating container and get the floating border (no title bar).

## Lifecycle

- Config reload: the container is a global and isn't touched by `reload-config`.
- Window closed / app terminated: `MacWindow.garbageCollect` unbinds the window; destruction of a hidden window doesn't
  change focus (same as minimized windows).
- Lock screen (`closedWindowsCache`): `FrozenWorld.scratchpadWindows` stores id/state/hidden; restoration re-binds hidden
  windows into the scratchpad and restores `scratchpadState` of shown ones. `FrozenWorld.stickyOverrides` restores
  explicit `sticky` flags.
- HydroSpace quit: `AppServerTerminationHandler` already restores all `MacWindow.allWindowsMap` windows (incl. hidden ones).
- HydroSpace restart: persist-layout saves the hidden scratchpad windows (in show order) and the `scratchpadState` of
  shown ones, and restores them. See `dev-docs/hydrospace-persist-layout.md`.
- In unit tests `Window.get(byId:)` also looks into the scratchpad container.

## Known limitations

- Native focus of a hidden scratchpad window (cmd-tab, Dock click) doesn't show it (focus can't move to a window without a
  workspace, same as for minimized windows).
- No criteria other than `--window-id`/`--app-bundle-id` (no title regex).
- The state survives HydroSpace restarts (persist-layout), but not app relaunches or reboots.
