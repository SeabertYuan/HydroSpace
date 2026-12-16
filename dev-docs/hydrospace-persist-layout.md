# HydroSpace: keep the window tree across restarts (i3 `restart` parity)

Status: **implemented** (Phase 2). The open questions were answered with the recommendations, see
[Decisions](#decisions). Deviations from the original design are listed in [Implementation notes](#implementation-notes).

## Problem

"A HydroSpace restart completely forgets the tiling it had before the restart." The tree lives only in memory. On
startup every window is detected again and goes into the visible workspace of the monitor it's on, so all of this is
lost:

- the workspace of each window
- container nesting, layouts (h/v tiles, accordion), weights
- floating state and floating geometry
- scratchpad membership (hidden scratchpad windows come back as regular windows) and sticky flags
- the workspace → monitor binding, the visible workspace of each monitor, the focused workspace and window

i3 solves this with `restart`: it serializes the tree to JSON, `exec`s itself and puts every still-existing X11 window
back in place by its window id. We do the same for HydroSpace restarts **while the apps keep running**.

## Scope

In scope:

- `hydrospace-restart` (SIGTERM), Ctrl-C in the terminal (SIGINT), menu-bar *Quit*, and a crash. In each case the
  apps keep running.
- Windows are matched **exactly**: same process (pid, bundle id and launch date) and same native `CGWindowID`.
  `CGWindowID`s are assigned by the WindowServer and never change during the life of the window.

Out of scope (future work):

- Restoring after a reboot, a logout or an app relaunch. Window ids and pids are different then, so the windows would
  have to be matched by app + title, like i3's "swallows" (`append_layout`). That's fuzzy by nature, so it's a separate
  feature.
- Restoring without restarting (`hydrospace restore-layout <file>`, like i3 `append_layout`).
- Persisting the `focus parent` selection and the binding mode. i3 resets the mode on restart too.

## Findings

1. **SIGTERM doesn't run the termination handler.** `interceptTermination` is only installed for SIGINT (and SIGKILL,
   which can't be caught), and only in debug builds. `hydrospace-restart` does `pkill -TERM`, so today the process dies
   right away. Windows on invisible workspaces and hidden scratchpad windows **stay hidden in the screen corner**, and
   the next startup lays them out from there. The only graceful paths are menu *Quit* (it calls
   `terminationHandler?.beforeTermination()` explicitly), Ctrl-C of a debug build and `die()`. There's no `hydrospace`
   CLI command that quits the server. A macOS logout quits through an Apple Event → `NSApplication.terminate`, which
   doesn't run the handler either, but that doesn't matter here: after a logout the apps are gone anyway.
2. `AppServerTerminationHandler.beforeTermination` moves **every** window (tiling, floating, hidden) to the center of
   "its" monitor with `lastFloatingSize`. Upstream bug: the position doesn't add the monitor origin, so on a
   multi-monitor setup every window ends up in the main monitor's area. After a graceful quit, floating windows have
   therefore lost their positions, and the saved state must include them.
3. Frozen tree (`tree/frozen/`, used by `closedWindowsCache` for the lock screen):
   - It's keyed by `OpaqueWindowId`, which is per session (`MacApp.getOrRegisterOpaqueWindowId`). The file must store
     `(pid, native window id)` instead.
   - `FrozenMonitor` is keyed by `topLeftCorner`. `MonitorInfo.displayId` exists on main now (fix/monitor-resize).
   - It lacks: floating geometry, `lastFloatingSize`, `isFullscreen`/`noOuterGapsInFullscreen`, the
     `layoutReason.prevParentKind` of macOS minimized/fullscreen/hidden-app windows, the focus and the MRU order.
   - `restoreClosedWindowsCacheIfNeeded` re-restores the whole world each time one cached window is re-detected.
     `restoreTreeRecursive` stops at the first window it can't find, because the following indices would be wrong.
     That's fine for the lock screen (all windows come back), but not for a restart, where some windows may have
     closed in the meantime.
4. Startup (`initAppBundle`):
   1. Focus the smallest workspace of every monitor.
   2. Run a heavy refresh session with `.startup`. It registers all windows of all running apps in one pass:
      `MacWindow.getOrRegister` → `on-window-detected`, with `during-hydrospace-startup = true` matching.
   3. Run a light session: `smartLayoutAtStartup()` (overwrites the root layout of the focused workspace!), then
      `after-startup-command`, then layout. Hiding the windows of invisible workspaces happens only here.

   `refreshModel_nonCancellable` garbage-collects empty invisible workspaces **before** windows are registered, so
   restored monitor bindings of workspaces must be applied after the windows are registered.
5. Debug and release builds have different app ids (`io.github.seabertyuan.hydrospace.debug` / `io.github.seabertyuan.hydrospace`). A debug build switches
   the release server off but doesn't stop it. Both can run at the same time.

## Design

### File

- `~/Library/Application Support/HydroSpace/layout.json` (release) and `.../HydroSpace/layout-debug.json` (debug builds).
  There's one file per build flavour, because both processes can run at the same time (finding 5). A debug build never
  overwrites the release file, and vice versa.
- Written atomically (`Data.write(options: .atomic)`, i.e. a temp file and a rename). The directory is created if
  needed.
- Unit tests never touch it. The path is injectable, and the tests use a temp dir or an in-memory round trip.
- **Consume-on-read crash guard:** at startup, the file is renamed to `layout.restoring.json` before it's restored. The
  next save writes a fresh `layout.json`. If the restored state itself crashes HydroSpace, the next start finds no
  `layout.json` and starts clean, so there's no crash loop. It also leaves the last restored file around for debugging.

### Schema (version 1)

```jsonc
{
  "version": 1,
  "bootTime": 1730000000,            // kern.boottime (seconds). Different boot → the whole file is ignored
  "savedAt": "2025-01-01T12:00:00Z", // informational
  "reason": "termination",           // "termination" | "periodic" (informational; termination files have floating rects)
  "hydrospaceVersion": "0.0.0 abc123", // informational
  "apps": [ { "pid": 501, "bundleId": "org.mozilla.firefox", "launchDate": 1730000123.25 } ],
  // OpaqueWindowId of the saving session → native window. The ids below ("id", "mru", "focusedWindow") refer to it
  "windows": [ { "id": 7, "pid": 501, "windowId": 4711 } ],
  "world": {
    "monitors": [
      { "displayId": 1, "name": "Built-in Retina Display", "topLeftX": 0, "topLeftY": 0, "visibleWorkspace": "1",
        "workspaces": [
          { "name": "1",
            "mru": [ 7 ],  // all windows of the workspace, most recent first; replayed to restore per-container MRU
            "root": { "layout": "tiles", "orientation": "h", "weight": 1, "children": [
                { "window": { "id": 7, "weight": 864 } },
                { "container": { "layout": "accordion", "orientation": "v", "weight": 864, "children": [ … ] } } ] },
            "floating": [ { "id": 8, "weight": 1, "floatingGeometry": { "x": 0.25, "y": 0.1, "width": 800, "height": 600 } } ],
            "macosFullscreen": [ { "id": 9, "weight": 1, "macosPrevParent": "tiling" } ],
            "macosHiddenApp":  [ … ] } ] }
    ],
    "focusedWorkspace": "1",
    "prevFocusedWorkspace": "3",       // workspace-back-and-forth
    "focusedWindow": 7,
    "macosMinimized": [ … ],           // global container in HydroSpace
    "scratchpad": [ { "id": 3, "weight": 1, "scratchpad": "changed", "floatingGeometry": { … } } ] // hidden, in show order
  }
}
```

Every window entry has the same optional fields:

- `weight`
- `lastFloatingSize`
- `floatingGeometry`: the floating rect. The position is proportional to the monitor of the window's workspace, the same way
  `hideInCorner` remembers it. The size is in points.
- `scratchpad`: `fresh` or `changed` (`Window.scratchpadState`). Shown scratchpad windows are in `floating` with this field.
- `sticky`: `Window.stickyOverride`. Only explicit flags are stored; the scratchpad default stays computed.
- `fullscreen`, `noOuterGapsInFullscreen`: the HydroSpace `fullscreen` command
- `macosPrevParent`

Popup windows aren't stored. They are re-detected.

Rules for the `version` field:

- Unknown or newer `version`, or a corrupt or unreadable file: log one line to stderr and start normally. HydroSpace
  never crashes and never blocks startup because of this file.
- Older versions: a migration or "ignore" decision is made when v2 exists.

Implementation: the in-memory snapshot stays `FrozenWorld` and friends. They gain the missing fields from finding 3
and become `Codable` + `Equatable`, so the lock-screen cache benefits too (for example, scratchpad/fullscreen info is
already there). The persisted file is an envelope around the frozen world: the header, the `apps` table and a mapping
`OpaqueWindowId → (pid, nativeWindowId)`. Encoding turns opaque ids into native refs, and decoding gives back a
`FrozenWorld` whose window ids are resolved lazily as windows register (see Restore). One model is serialized two ways,
so there's no parallel DTO tree to keep in sync.

### Save

- **On graceful termination**, in `beforeTermination`, *before* windows are un-hidden:
  - Build the snapshot synchronously.
  - Read floating rects with `getAxRectForTermination`. It's already used there, one synchronous AX call per window.
    Visible floating windows are read from AX. Hidden ones use the remembered pre-hide position + `lastFloatingSize`.
  - Write the file synchronously.
  - Skipped on the `die()` path (`recursionDetectorDuringTermination`). A tree that made us crash mustn't be persisted,
    and a second crash inside the snapshot code would skip un-hiding the windows. The last periodic save is used then.
- **SIGTERM, SIGINT and SIGHUP become graceful in all builds.** They're handled by a `DispatchSourceSignal` on the main
  queue, which is async-signal-safe, unlike the current `signal()` closure, which runs `check(isMainThread)` inside a
  signal handler. They run the same handler as *Quit*: save, un-hide all windows, exit. This also fixes finding 1:
  `pkill HydroSpace` no longer leaves windows stuck in the corner.
- **Periodic (crash safety), debounced:**
  - The trigger is the end of every successful light/heavy refresh session (`schedulePersistLayout()`).
  - 1 s after the last trigger, build the `FrozenWorld` on the main actor. It's an O(windows) in-memory walk with no AX
    calls, expected to take ≪1 ms for ~50 windows; Phase 2 will measure it with the signposter and report the number.
  - Skip the write if it's `==` to the last written snapshot. Heavy sessions run on every focus change.
  - Otherwise, encode and atomically write off the main actor (`Task.detached`).
  - Periodic saves don't read floating rects from AX: after a crash, visible floating windows haven't moved, so they
    don't need them.
- **Never saved** before the startup restore has finished, so the flat freshly-detected tree can't overwrite the file.
  It's also not saved in `--read-only` mode or when `persist-layout = false`.

### Restore

The restore happens only once, at startup. If `persist-layout = true`, the file passes the checks below and at least
one saved window is alive:

0. **Load and validate.** The version is known and `bootTime` equals the current boot time. Apps are resolved via
   `NSWorkspace.runningApplications`. An app counts only if pid, bundle id and launch date all match. That rules out
   pid reuse by another app, and the bundle id is a sanity check. Everything else is dropped. If nothing is left, the
   file is ignored (reboot, all apps relaunched).
1. **Before window detection** (replaces "focus the smallest workspace of every monitor"):
   - Saved monitors are matched to the current ones by `displayId`, then by `topLeftCorner`, one to one.
   - Matched monitors get their saved visible workspace. The focused workspace is focused.
   - This way, the windows that aren't in the file are detected into the right visible workspace.
2. **During window detection** (`MacWindow.getOrRegister`):
   - A window whose `(pid, native id)` is in the file skips the AX window-type heuristic and `on-window-detected`. It
     goes straight to its saved container kind on its saved workspace: tiling (temporarily appended to the root),
     floating, scratchpad, or a macOS container with `layoutReason = .macos(prevParentKind)`.
   - Its flags are set: `scratchpadState`, `stickyOverride`, `lastFloatingSize`, `isFullscreen`, and the remembered
     pre-hide position, so the regular hide/unhide machinery brings the window back to its saved geometry.
   - Windows that aren't in the file go through normal detection: callbacks, `during-hydrospace-startup = true`, etc.
3. **After the startup refresh has registered all windows**, in one pass:
   1. Bind every saved workspace to its matched monitor. Workspaces of monitors that are gone stay on the main monitor,
      as with hotplug while running. `workspace-to-monitor-force-assignment` from the config still wins, because
      `forceAssignWorkspaces` runs on every refresh.
   2. Rebuild each saved workspace's tiling tree from the snapshot with the live windows. Missing windows are
      **skipped**, not stop-the-world, and containers that end up empty are pruned by normalization. Weights, layouts
      and orientations are restored. Windows that went into the workspace by normal detection (new windows) are
      appended after the restored tree, like `closedWindowsCache`'s orphans.
   3. Visible workspaces are set again (step 1 may have been undone by GC or detection). The `mru` lists are replayed
      (`markAsMostRecentChild`, oldest first). Focus goes to the saved focused window if it's alive, otherwise to the
      saved focused workspace. `prevFocusedWorkspace` is restored too.
   4. `smartLayoutAtStartup()` is skipped if the focused workspace was restored. It would overwrite the restored root
      layout.
   5. Then the existing startup light session runs `after-startup-command` and the first layout. That layout puts the
      tiling windows in place and hides the windows of invisible workspaces and hidden scratchpad windows.
4. **Late windows.** Some apps answer AX only after the startup session. For 30 s, a late window that's in the file
   still goes to its saved workspace and container kind, with all its flags, and skips the callbacks. Its exact
   position in the tiling tree is best-effort: it's inserted like a new tiling window of that workspace. After 30 s,
   the snapshot is dropped.

### Callbacks and startup rules (decision)

Restored windows **don't run `on-window-detected` callbacks and don't broadcast `window-detected`**. That's the same as
`closedWindowsCache`. The saved state already contains what the callbacks did (moved, floated, scratchpad), and maybe
what the user changed after that, so running them again would undo the user's changes. Windows that aren't restored
run the callbacks as on any startup. `during-hydrospace-startup = true` only matches them. `after-startup-command` still
runs after the restore (like i3 `exec_always` on restart). This will be documented in the guide.

### Hiding and flicker

A graceful quit must keep un-hiding all windows. If HydroSpace doesn't come back (for example, `hydrospace-restart`
kills first and builds afterwards, and the build fails), windows must not stay stuck in the corner. So during the
restart, windows of invisible workspaces are briefly visible: from the quit until the first startup layout, which runs
right after the restore. HydroSpace can't avoid that and stay safe.

Two things keep it short and invisible afterwards:

- Restored windows are placed before the first layout.
- Their pre-hide positions are restored, so they're hidden once and come back to the right place later.

After a crash there's no flicker: hidden windows are still in the corner, and their remembered positions come from the
file.

### Monitor set changed while HydroSpace was down

- Matching is by `displayId`, then by top-left corner.
- Workspaces of monitors that are missing go to the main monitor as invisible workspaces. If the focused workspace was
  on a missing monitor, it becomes visible on the main monitor, as `gcMonitors` does on hotplug.
- Floating geometry is proportional to the monitor, so it adapts to a new size. The existing off-screen fix-up in
  `layoutFloatingWindow` stays as a safety net.

### Config

```toml
# Keep the window tree (workspaces, layouts, floating, scratchpad, sticky) across HydroSpace restarts.
# Only windows that stay open while HydroSpace restarts are restored (not after a reboot or app relaunch).
persist-layout = true
```

- It's a top-level bool, default `true`, and in `default-config.toml`.
- It's documented in `docs/guide.adoc` (a new "Restarting HydroSpace" section) and exposed via
  `hydrospace config --get persist-layout`.
- `false`: no save, no restore. An existing file is left alone. Stale files are harmless thanks to the boot time + pid
  checks.
- `reload-config` takes effect immediately for saving.

### Files touched

- New: `tree/frozen/persistLayoutFormat.swift` (envelope, Codable), `persistLayoutSave.swift` (path, save scheduling),
  `persistLayoutRestore.swift` (load/validate, restore passes)
- `tree/frozen/*` (Codable/Equatable, new fields, skip-missing tree restore)
- `MacWindow.getOrRegister` (hook)
- `initAppBundle.swift` (load + restore passes, skip `smartLayoutAtStartup`)
- `layout/refresh.swift` (save trigger)
- `util/appBundleUtil.swift` (snapshot before un-hide, signal sources)
- `Common/util/commonUtil.swift` (`isTerminatingBecauseOfFatalError`, to skip the save on the `die()` path)
- `config/Config.swift`, `config/parseConfig.swift`, `ConfigCommand` (`persist-layout`)
- docs: `guide.adoc`, `default-config.toml`, and the scratchpad/sticky dev-docs ("not persisted" → persisted)

## Tests (Phase 2)

`Sources/AppBundleTests/tree/PersistLayoutTest.swift`, with `TestWindow`/`TestApp` and the `testMonitorInfos` hook.
Each test runs freeze → JSON → decode → restore against a re-created set of windows:

- nested tiles/accordion with weights and orientations
- floating windows with geometry
- scratchpad hidden and shown (`fresh`/`changed`, order kept)
- sticky overrides, `fullscreen`
- multi-monitor: workspace→monitor binding, visible workspaces, focused workspace + window, MRU
- monitor missing at restore
- partial match: some windows gone (siblings keep their structure, empty containers pruned), new windows present
  (detected normally, appended)
- rejected: pid reuse (bundle id or launch date mismatch), other `bootTime`, corrupt JSON, unknown/old `version`
- `persist-layout = false`: no restore, no save
- restored windows don't run `on-window-detected`, new windows do
- debounce: an unchanged snapshot isn't rewritten
- config parsing of `persist-layout`

Then `check.sh full`, and a manual plan for `hydrospace-restart persist-layout`.

## Decisions

All six open questions below were answered with the recommendation:

1. Config: a top-level `persist-layout = true` (default `true`).
2. SIGTERM, SIGINT and SIGHUP quit gracefully in all builds (`DispatchSourceSignal` on the main queue).
3. Quit keeps un-hiding all windows. The short flash during a restart is accepted.
4. One file per build flavour: `layout.json` (release) and `layout-debug.json` (debug).
5. Restored windows skip `on-window-detected` and the `window-detected` broadcast.
6. The termination handler bug (finding 2) is fixed in a separate commit of this PR.

## Implementation notes

Where the implementation differs from the design above, or makes it more precise:

- Writes run on a private serial `DispatchQueue`, not `Task.detached`. Writes stay ordered, and the termination save
  can wait for a pending periodic write (`queue.sync {}`) before the process exits.
- Containers whose windows are all gone aren't created at all, instead of being created and pruned by normalization.
  Containers that keep one window stay; normalization flattens them as usual (if enabled).
- `smartLayoutAtStartup()` is skipped iff at least one window of the focused workspace was restored.
- The periodic snapshot is compared without the informational header fields (`savedAt`, `reason`, ...).
- The MRU replay marks workspaces as recent too, so the visible workspace of each monitor is marked as the most recent
  one afterwards (`getStubWorkspace` relies on it).
- The `on-window-detected` skip itself (`MacWindow.getOrRegister`) can't be unit-tested, because `TestWindow` isn't a
  `MacWindow`. The tests cover the lookup that decides it (`PendingLayoutRestore.placement`), and the manual test plan
  covers the callbacks.

## Open questions (with my recommendation)

1. **Config shape:** a top-level `persist-layout = true` (recommended), or a section `[persist-layout] enabled = true`
   that leaves room for future options (e.g. a swallow-like restore after reboot)?
2. **SIGTERM/SIGINT/SIGHUP graceful in all builds** (recommended), which also changes `pkill HydroSpace` to un-hide
   windows. Or only in debug builds, as upstream does for SIGINT?
3. **Flicker vs. safety:** keep un-hiding all windows on quit (recommended), accepting the short flash of hidden
   windows during a restart? The alternative is a special "restart" signal that saves and exits without un-hiding,
   which `hydrospace-restart` would send. It's flicker-free, but windows stay stuck in the corner if the new build
   fails or isn't started.
4. **File per build flavour** (`layout.json` vs `layout-debug.json`, recommended), or one shared file?
5. **Restored windows skip `on-window-detected`** (recommended), or should they re-run the callbacks?
6. Fix the upstream bug in the termination handler that centers every window on the main monitor (finding 2) in this
   PR, as a separate small commit? It's a one-line monitor-origin offset. I'd include it, since it affects what
   windows look like during a restart.
