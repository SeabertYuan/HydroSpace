# Migrating to HydroSpace

HydroSpace is an unofficial fork of [AeroSpace](https://github.com/nikitabobko/AeroSpace), not an upstream release.
Installation does not automatically migrate or remove upstream apps, launch agents, login items, or permissions.
Back up your configuration before switching. These steps are manual; build and test scripts do not perform them.

## App and CLI identity

| Surface | HydroSpace identity |
| --- | --- |
| Release app / executable | `HydroSpace.app` / `HydroSpace` |
| SwiftPM debug executable | `HydroSpaceApp` |
| CLI | `hydrospace` |
| Release bundle / login item | `io.github.seabertyuan.hydrospace` |
| Debug identity | `io.github.seabertyuan.hydrospace.debug` |
| Client/server socket | `/tmp/io.github.seabertyuan.hydrospace-<user>.sock` |
| Instance lock | `/tmp/<app-id>-<user>.sock.lock` (separate debug/release identities) |

The renamed app also holds the corresponding pre-rename fork lock (`bobko.aerospace[.debug]`) for its process lifetime.
This prevents the identity change from allowing an older HydroSpace build to run beside the renamed app and leave
stale border panels behind. Lock contention rejects startup before any socket, window, hotkey, or shutdown handler is
changed. Lockfiles are never unlinked; no legacy socket is deleted or reused.

Before first launch, quit the old window manager yourself and disable its login item in macOS System Settings.
Remove any manually configured old launch agent only after confirming what it launches.
HydroSpace deliberately does not unregister or delete upstream login entries or the historical `bobko.aerospace.plist`.
Grant Accessibility permission to HydroSpace (or the terminal for a terminal-launched debug build).
The new bundle ID cannot inherit upstream's permission grant. Re-enable `start-at-login` in your HydroSpace config if desired;
it registers the HydroSpace app, not the old app. Do not run both managers against the same windows.

The CLI connects only to the new HydroSpace socket. There is no forwarding to the upstream socket and no automatic socket deletion
or takeover. Update scripts, bars, services, and launchers to invoke `hydrospace` and the new app path.
Install matching client/server versions; old running binaries do not change when a new binary is built.

## Configuration compatibility

HydroSpace reads one primary configuration from `~/.hydrospace.toml` or
`${XDG_CONFIG_HOME:-~/.config}/hydrospace/hydrospace.toml`.
It also recognizes one legacy AeroSpace configuration at `~/.aerospace.toml` or
`${XDG_CONFIG_HOME:-~/.config}/aerospace/aerospace.toml`.
When both exist, TOML tables merge recursively, with HydroSpace values winning; arrays and scalars are replaced, not concatenated.
Multiple files in the same primary/legacy group are an error. `--config-path` selects only the specified file and disables merging.
Both merged files are watched when `auto-reload-config` is enabled.

The old `on-window-detected.if.during-aerospace-startup` matcher remains a compatibility alias for
`during-hydrospace-startup`. Use the new spelling in new configurations and do not specify both aliases in one matcher.

This is config-file discovery/merge compatibility, **not** a translation of arbitrary shell commands.
In copied or shared configs, update external commands from `aerospace` to `hydrospace`, app paths from `AeroSpace.app` to
`HydroSpace.app`, and callback references from `AEROSPACE_*` to `HYDROSPACE_*`:

- `HYDROSPACE_WINDOW_ID`
- `HYDROSPACE_WORKSPACE`
- `HYDROSPACE_FOCUSED_WORKSPACE`
- `HYDROSPACE_PREV_WORKSPACE`

Only the HydroSpace names are exported/read by this fork. Update external bar integrations and any environment forwarding too.
Use HydroSpace overrides for shared config tables; replace entire callback arrays when their shell commands need changing.
The default examples and generated completions/man pages use the new identities.
Third-party integrations designed for upstream may hardcode its CLI or socket and require adaptation.

## Developer/release migration

Package/product/target names are `HydroSpacePackage`, `HydroSpaceApp`, and `hydrospace`.
The generated release project is `xcode/HydroSpace.xcodeproj`, from `xcode/project.yml`.
Build environment overrides now use `HYDROSPACE_*`; the default local signing certificate name is
`hydrospace-codesign-certificate`. Use `./build-release.sh --codesign-identity -` for ad-hoc signing if appropriate.
The Mach-O build metadata section is `__hydro_build`. Rebuild both app and CLI together.
There is no claimed public Homebrew tap; the local installer creates `seabertyuan/hydrospace-local` on your machine only.

## Intentional upstream references

A case-insensitive `git grep aerospace` will still find:

- Honest fork attribution in the README, contributor/legal docs, guide, and man-page author credits.
- Legacy config filenames, the legacy startup matcher alias, pre-rename process/lock migration guards,
  compatibility tests/comments, and this migration document.
- Actual upstream issue URLs and upstream version history used to explain inherited behavior or deprecations.
  Issue numbers are not redirected to unrelated fork issues.
- Third-party project URLs and discussion URLs whose actual names contain the upstream brand.
- Historical `axDumps/` diagnostic fixtures, including original app names, paths, versions, and window titles.
  Their captured provenance is not rewritten. The diagnostic JSON `Aero.*` keys remain the shared upstream fixture schema;
  they are data-format compatibility keys, not product identities.

Upstream copyright notices, author names, and dependency URLs/licenses are preserved, not reassigned to fork authors.
Live installation, documentation, homepage, and bug-report links point to this repository or its local documentation.
