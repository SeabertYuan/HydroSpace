# HydroSpace: i3/sway-style decorations (borders, title bars, tab/stack bars)

User docs: `docs/guide.adoc#decorations`. Config: `[decorations]` (disabled by default, stock layout unchanged).

## Pipeline

```
layoutRecursive (reserve space)  ->  buildDecorationsModel (pure)  ->  DecorationsController (thin AppKit renderer)
```

1. **Config** — `config/parseDecorations.swift`: `DecorationsConfig`, i3 color classes (`DecorationColorSet`,
   `DecorationColors`, `DecorationColorClass`), hex colors. Omitted colors fall back to the i3 defaults of their class;
   omitted `child-border` follows `background` (i3 semantics).
2. **Geometry** — `layout/decorationsLayout.swift` (pure functions, unit-tested):
   - `DecorationsConfig.tiledWindowInsets(...)`: space reserved around a tiling window.
     `pixel` → `border-width` on all sides; `title-bar = 'normal'` → title bar height on top; child of an accordion
     with bars → no top border (the bar is right above it, like i3); `smart-borders` + sole tiling window → zero.
     Floating windows never reserve space.
   - `accordionBarHeight` (tabbed: one row, stacking: one row per child), `accordionBarCellRects` (tab/row rects),
     `decorationBorderStrips` (ring → 4 strips, one of them is the "indicator"), `decorationLayerFrame` (y-flip).
3. **Layout** — `layout/layoutRecursive.swift`:
   - a tiling window is laid out into `cell.inset(by: insets)`. `lastAppliedLayoutPhysicalRect` of the window is the
     *actual* frame (inset) — mouse resize compares it against the real AX frame, so it must match.
     Containers keep their cell rect in `lastAppliedLayoutPhysicalRect`.
   - accordion with bars (`decorations.enabled && tabbed-stacked-bars`): every child is laid out into the same rect
     below the bar (i3-style full overlap) instead of AeroSpace's padded accordion.
   - floating windows: the AX rect fetched during layout is stored in `Window.lastKnownFloatingRect` (tree user data).
4. **Model** — `layout/decorationsModel.swift`: `buildDecorationsModel(config, visibleWorkspaces, focusedNode, title:)`
   walks the tiling tree of every visible workspace and produces `DecorationsModel`:
   - `WindowBorderDecoration` (outer = cell, inner = window frame, color class, indicator edge)
   - `TitleDecoration` (kind: titleBar | tab | stackRow, rect, label, color class, isActive)
   - floating window borders.
   For accordions with bars only the active (most recent) child is recursed into, because the children overlap.
   Fullscreen workspaces have no tiling decorations. Invisible workspaces are not visited at all.
   - Color class resolution follows i3 `x_draw_decoration`: `focused` if the node is the focused node or inside it;
     else `focused-inactive` if it's the MRU child of its parent (i3 `focus_head` first) — or `focused-tab-title`
     for a non-leaf whose descendant is focused; else `unfocused`.
   - Labels: window → AX title (fallback: app name); container → i3 tree representation `H[a V[b c]]`
     (`H`/`V` tiles, `T`/`S` h/v accordion) or the MRU window title if `show-container-layout-in-titles = false`.
   - **Focus is resolved by exactly one function: `decorationsFocusedNode()`**, which returns `focusedNode` from the
     focus-parent feature (the container selected by `focus parent`, else the focused window). Everything inside a
     selected container is drawn `focused`, like in i3 (`testFocusedContainer`,
     `testFocusParentSelectionGetsFocusedBorder`). `focus parent|child` are commands, so the light refresh session
     re-renders decorations right away.
5. **Rendering** — `ui/DecorationsController.swift`:
   - one transparent, click-through, non-activating `NSPanel` per monitor (pooled by index), level `normal - 1`, i.e.
     *below every normal window*. Decorations are CALayers (border strips, title cells with `CATextLayer`), pooled and
     reused. Because the layout reserves space for decorations, nothing covers them except floating windows, which is
     exactly the desired stacking. No z-order juggling with foreign windows is needed for the tiling case.
   - floating windows can't reserve space, so each gets a small ring panel at level `.normal`, ordered right
     below the floating window via `order(.below, relativeTo: <CGWindowID>)`, re-ordered on every refresh.
   - `render` diffs the whole model + config and skips work when nothing changed.
   - Memory: the monitor panels have no bitmap content of their own (only sublayers with background colors / small
     text layers), so a monitor-sized transparent panel is cheap.

## Update triggers

- End of `runHeavyCompleteRefreshSession` (after `layoutWorkspaces`): fetch missing titles (+ the focused window's
  title), then render. Covers window open/close, monitor changes, AX move/resize, app hide/unhide, etc.
- End of `runLightSession` (every command, hotkey, focus-follows-mouse, mouse move/resize): render with cached titles.
  Covers focus change, layout change, workspace switch, move, config reload, `enable off` (renders empty model).
- `kAXTitleChangedNotification` (subscribed per window in `MacApp.swift`, best effort: a failed subscription doesn't
  prevent the window from being managed) → `titleChangedObs` → refetch that title, render. No layout pass.
- Everything is a no-op in unit tests (`isUnitTest`), and when `decorations.enabled = false` the model is empty.

## Trade-offs / known limitations

- Overlays are click-through: clicking tabs doesn't focus them (future work: a separate clickable tab-bar panel).
- A window that doesn't accept the requested frame (min size, terminal cell rounding) may cover decorations.
- Floating borders depend on `NSWindow.order(_:relativeTo:)` with a foreign window number; if macOS ever ignores
  it the ring ends up on top of normal windows (it's hollow, so only the 2px ring would overlap). Can be disabled with
  `floating-borders = false`.
- `collectionBehavior = [.transient, .ignoresCycle]`: hidden by Mission Control, not part of window cycling.
- `urgent` colors are parsed but unused (no urgency hints on macOS).
- i3 draws the indicator only for single-child split containers. Here it's drawn on every window in a `tiles`
  container, since AeroSpace always inserts the next window right after the focused one.
- During a mouse drag of a tiling window it has no border (`lastAppliedLayoutPhysicalRect` is nil while dragging).

## Other additions

- `layout tabbed|stacking|splith|splitv` — i3 aliases for `h_accordion|v_accordion|h_tiles|v_tiles`
  (parsed in `LayoutCmdArgs.parseLayoutDescription`, like the legacy `list` alias).
- `TestWindow.setAxFrame` records the frame, which makes `layoutWorkspace()` testable (`DecorationsTest`).
