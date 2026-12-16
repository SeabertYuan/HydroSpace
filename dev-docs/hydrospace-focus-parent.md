# HydroSpace: i3-like `focus parent` / `focus child`

User docs: `docs/hydrospace-focus.adoc`. Tests: `Sources/AppBundleTests/command/FocusParent*Test.swift`.

## Model

In i3, focus can be on any container. In HydroSpace, focus was always a window (or an empty workspace), and macOS
can only focus windows anyway. HydroSpace adds an optional **selected container** on top of the focused window:

```
globalFocus.windowOrNil              -> the leaf window. It keeps the macOS focus (like in i3, the focused leaf
                                        inside the focused container keeps the input focus)
globalFocus.selectedContainerOrNil   -> the container selected by `focus parent` (or nil)
focusedNode (global, focus.swift)    -> selectedContainerOrNil ?? windowOrNil. Use it to visualize the focus
                                        (e.g. to draw the focus border around the whole selected container)
```

The selection lives in `focus.swift` next to `_focus` (`_selectedContainer`), but it is **not** part of
`FrozenFocus`. Consequences:

- Selecting a container is not a "focus change": `on-focus-changed`, `focus-changed` subscription events,
  `focus-back-and-forth` history and `prevFocus` are untouched. The macOS focus is not touched either.
- `LiveFocus.selectedContainerOrNil` is only filled in by `globalFocus`. Targets resolved from `--window-id`,
  `--workspace`, `HYDROSPACE_WINDOW_ID`, `HYDROSPACE_WORKSPACE` never have a selection, so scripts that address a
  specific window keep addressing that window.

## Validity / reset rules

The selection is stored as a weak reference to the container + the id of the focused window at the moment of the
selection. It is validated on every `globalFocus` read. It's valid only if:

1. the focused window is still the same window
2. the container is alive (not a tombstone, not `mustBeFlattened`), bound, and not the root container
3. the container is on the focused workspace and contains the focused window

Additionally, it is reset explicitly:

- in `setFocus(to:)` whenever the frozen focus actually changes (focusing another window, workspace switch, macOS
  focus change, new window appearing, the focused window closing, ...)
- on any left mouse click (`GlobalObserver`), like in i3 where clicking focuses the clicked window
- by `focus <direction>`, `focus --window-id`, `focus --dfs-index`, `focus dfs-next|dfs-prev` (they always land on a
  window, even if it's the already focused one)
- by `move-node-to-workspace`/`move-node-to-monitor` without `--focus-follows-window` (the container leaves the
  focused workspace)

`setFocus` doesn't reset the selection when the same window is "re-focused". That's intentional: macOS focus sync
(`updateFocusCache`) is lazy and may re-focus the already focused window after the command has run.

Normalization (`normalizeContainers.swift`) can flatten/unbind containers. No special hooks are needed: unbound or
`mustBeFlattened` containers fail validation, and the selection falls back to the window.

## Walking

- `focus parent`: start from the selected container (or the window), go to the closest *alive* ancestor
  container, skipping transparent `mustBeFlattened` containers. Like i3, you can't go above the workspace level.
  In HydroSpace, the root container *is* the workspace level (`layout` of the root is the workspace layout), so the
  topmost selectable containers are the children of the root container. Floating windows have no parent container.
- `focus child`: one level down along the path to the focused window (= the most recently focused leaf of the
  container, because focusing a window makes it the MRU child). Selecting the window itself clears the selection.

## Commands that honour the selection

| command                                      | behaviour with a selected container                                       |
|----------------------------------------------|---------------------------------------------------------------------------|
| `focus left/down/up/right`                   | navigate from the container to its siblings (doesn't cycle inside tabs)  |
| `focus dfs-next/dfs-prev`                    | jump over the container                                                   |
| `move`                                       | moves the container (same algorithm as for windows, generalized to nodes)|
| `move-node-to-workspace/monitor`             | moves the container; stays selected with `--focus-follows-window`         |
| `swap`                                       | swaps the container with the window in the direction                      |
| `join-with`                                  | joins the container with the neighbor                                     |
| `split`                                      | wraps the container in a new container                                    |
| `resize`                                     | resizes the container                                                     |
| `layout`                                     | changes the layout of the *parent* of the selected container (exactly i3's `con_set_layout` behavior; same rule as for windows: "the layout of a node is the layout of its parent"). `layout floating` fails |
| `close`, `fullscreen`, `macos-native-*`      | act on the focused window (deliberate: i3's `kill` closes every window in the container, which is too destructive on macOS, and HydroSpace's fullscreen is a window property) |
| `list-windows --focused`                     | still the focused window                                                  |

## Known limitations

- No format variable / `debug-windows` output for the selected container yet.
- Selection changes don't emit an event. The borders feature should redraw on every refresh/layout (each command
  run triggers `layoutWorkspaces`).
- Entering an accordion with `focus <direction>` along its orientation lands on the edge window, not on the MRU tab
  (pre-existing HydroSpace behaviour, unrelated to this feature).
