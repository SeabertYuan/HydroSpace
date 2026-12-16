# HydroSpace

[![Build](https://github.com/SeabertYuan/HydroSpace/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/SeabertYuan/HydroSpace/actions/workflows/build.yml)

HydroSpace is an i3-like tiling window manager for macOS, aiming for closer parity with i3/sway.

> **HydroSpace is an unofficial fork of [AeroSpace](https://github.com/nikitabobko/AeroSpace).**
> It is not affiliated with, endorsed by, or supported by upstream.
> Report HydroSpace bugs to [this fork](https://github.com/SeabertYuan/HydroSpace/issues), not upstream AeroSpace.

## Features

- Tree-based tiling, fast virtual workspace switching, and multi-monitor support
- Plain-text TOML configuration, a `hydrospace` CLI, man pages, and bash/fish/zsh completion
- Configurable i3/sway-style window borders and tree decorations, including tab/stack title bars
- `focus parent` / `focus child` for navigating containers
- i3-style scratchpad (`move-node-to-scratchpad`, `scratchpad-show`) and sticky windows
- Does not require disabling System Integrity Protection

Fork-specific additions are work in progress. Expect breaking changes and keep a copy of your configuration.

## Installation and migration

Build from this repository using the [development instructions](dev-docs/development.md) and `./build-release.sh`.
The release app is **HydroSpace.app**, the command is **hydrospace**, and artifacts are written to `.release/`.
See the [installation guide](docs/guide.adoc#installation) for manual installation of any published fork releases.
There is no advertised HydroSpace Homebrew tap; upstream's cask installs upstream, not this fork.

HydroSpace reads `~/.hydrospace.toml` or `${XDG_CONFIG_HOME:-~/.config}/hydrospace/hydrospace.toml`.
An existing `~/.aerospace.toml` (or its XDG equivalent) remains recognized and is merged underneath the HydroSpace config.
See [migration and compatibility](docs/migration.md) before switching an existing installation: app permissions,
login items, socket paths, callback environment variables, and external CLI integrations have new identities.

- [Guide](docs/guide.adoc)
- [Commands](docs/commands.adoc)
- [Goodies](docs/goodies.adoc)
- [Default configuration](docs/config-examples/default-config.toml)
- [Contributing](CONTRIBUTING.md)

## Compatibility and development

Release binaries target macOS 13+. Building requires a recent Xcode and the Swift toolchain specified in `.swift-version`.
See [development notes](dev-docs/development.md) for dependencies, build scripts, and tests.

## Attribution and license

HydroSpace builds on the work of AeroSpace's authors and contributors. Original copyright notices and third-party
licenses are preserved in [LICENSE.txt](LICENSE.txt) and [legal/](legal/README.md).
Historical upstream issue links in the implementation refer to actual upstream bug reports, not fork issues.
The original upstream documentation and project history are available in the [upstream repository](https://github.com/nikitabobko/AeroSpace).
