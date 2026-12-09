# HydroSpace: signed GitHub releases + Nix flake (Apple Silicon)

Status: **design** (Phase 1). Nothing is implemented yet. No certificate, secret, tag or release exists yet.

## Goal

Install HydroSpace on any Apple Silicon Mac from Home Manager via a flake input `github:SeabertYuan/HydroSpace`:

- the app + CLI come from a **prebuilt, signed GitHub release** (like nixpkgs' `aerospace`), built in CI;
- a **self-signed** code-signing certificate gives a **stable designated requirement (DR)**, so the Accessibility
  (TCC) grant survives updates / new store paths;
- `aarch64-darwin` only;
- Home Manager **never writes a config file**. `~/.hydrospace.toml` (+ legacy `~/.aerospace.toml`) stay hand-written.
  The module installs the package and optionally runs the app at login via launchd.

Why prebuilt and not from source in Nix: the build needs full Xcode 27 + Swift 6.4.2 (swiftly). Xcode is
unfree/non-redistributable and nixpkgs' Swift is older. nixpkgs packages upstream AeroSpace the same way.

## 1. Code-signing certificate

Facts:

- TCC stores, per client, the bundle id **and** the client's DR (`csreq`). When the app changes, TCC evaluates the
  stored DR against the new binary. Ad-hoc signatures have a cdhash-based DR, which changes on every build → re-grant
  on every update. That's today's pain.
- Upstream AeroSpace does the same thing we propose: it's signed with a self-signed `aerospace-codesign-certificate`.
- With a certificate that isn't rooted in Apple's CA, codesign's implicit DR is
  `designated => identifier "io.github.seabertyuan.hydrospace" and certificate leaf = H"<SHA-1 of our cert>"`
  (the exact text gets confirmed with `codesign -d -r- HydroSpace.app` and committed, see below). It depends only on
  the bundle id and the certificate, not on the binary or the path. So every release signed with the same cert
  satisfies the stored DR → **the grant survives updates and new store paths**.

Plan (executed only after approval):

1. Generate once with openssl (RSA 3072, 20 years, `CN=HydroSpace Code Signing`, `keyUsage=critical,digitalSignature`,
   `extendedKeyUsage=critical,codeSigning`, `basicConstraints=critical,CA:false`). Export a `.p12` with legacy PBE
   (`-legacy`), because macOS `security import` can't read OpenSSL 3's default p12 encryption.
2. Key material lives **outside the repo**: `~/Documents/hydrospace-dev/signing/` (dir 700, files 600) + recommended
   copy in a password manager. `.gitignore` gets `*.p12`, `*.key` as a safety net.
3. GitHub: secrets `HYDROSPACE_SIGNING_P12_BASE64`, `HYDROSPACE_SIGNING_P12_PASSWORD` in a **GitHub Environment
   `release`** restricted to tags `hydrospace-v*` (+ manual dispatch from `main`). PR workflows can't read them.
4. Optional: import the p12 into the user's login keychain for local release builds (`./build-release.sh
   --codesign-identity "HydroSpace Code Signing"`).
5. The public DR is committed as `resources/hydrospace-designated-requirement.txt`. The release job asserts that the
   built app has exactly this DR → a wrong cert / bundle id can never be released silently.

Security: whoever has the private key can sign binaries that inherit HydroSpace's Accessibility grant. Hence
environment-scoped secrets and no other copies.

CI signing: create a temporary keychain with a random password, import the p12 with `-T /usr/bin/codesign`,
`set-key-partition-list -S apple-tool:,apple:,codesign:` (no UI prompts), prepend it to the keychain search list,
build, and delete it in an `if: always()` step (runners are ephemeral anyway). If xcodebuild refuses the untrusted
self-signed identity on the runner, fallback: build with `-` (ad-hoc) and re-sign in a new `script/sign-release.sh`
(nested dylib first, then the app with `--preserve-metadata=entitlements`, then the CLI). The dry run decides.

Key rotation: a new cert means a new leaf hash → one Accessibility re-grant per Mac (the app already calls
`tccutil reset Accessibility <bundle id>` when the stored entry doesn't match, so the user just re-ticks the box).
Rotate only on compromise. (Alternative not proposed: an own root CA with DR `certificate root = H"<CA>"` lets you
rotate the leaf without re-grant, at the cost of managing a CA. Overkill for one user.)

## 2. Identity: bundle ids, names, socket

| thing                          | today                               | proposed                                                     |
|--------------------------------|-------------------------------------|--------------------------------------------------------------|
| release bundle id              | `bobko.aerospace`                   | `io.github.seabertyuan.hydrospace`                           |
| debug bundle id                | `bobko.aerospace.debug`             | `io.github.seabertyuan.hydrospace.debug`                     |
| app bundle / executable        | `AeroSpace.app` / `AeroSpace`       | `HydroSpace.app` / `HydroSpace`                              |
| app name (menu, dialogs)       | `AeroSpace` / `AeroSpace-Debug`     | `HydroSpace` / `HydroSpace-Debug`                            |
| CLI                            | `aerospace`                         | `aerospace` **+ `hydrospace` symlink** (same binary)         |
| socket                         | `/tmp/bobko.aerospace[.debug]-$USER.sock` | `/tmp/io.github.seabertyuan.hydrospace[.debug]-$USER.sock` (derived from the id, as today) |
| UserDefaults domain            | bundle id                           | bundle id (new domain; only the experimental menu-bar style lives there) |
| GUI message dir                | `/tmp/bobko.aerospace/`             | `/tmp/<release bundle id>/`                                  |
| release zip                    | `AeroSpace-v$ver.zip`               | `HydroSpace-v$ver.zip` (root dir `HydroSpace-v$ver/`)        |
| man pages / completions        | `aerospace*.1`, `_aerospace` …      | unchanged (they document the `aerospace` CLI)                |
| SPM products, Xcode target/scheme | `AeroSpaceApp`, `aerospace`, `AeroSpace` | unchanged (less churn; dev flow keeps working)        |

Centralized in: `Sources/Common/appMetadata.swift` (ids + app name; everything in Swift derives from it),
`xcode/project.yml` (`PRODUCT_BUNDLE_IDENTIFIER`, `PRODUCT_NAME`, then regenerate the pbxproj), and one shell
variable file sourced by the release scripts (app name / zip name), used by `build-release.sh`,
`script/build-release-app.sh`, `script/validate-release-binaries.sh`, `script/build-brew-cask.sh`.

Why keep the `aerospace` CLI name: the user's config and third-party tools (sketchybar plugins, scripts,
`exec-and-forget aerospace …`) call `aerospace`. `hydrospace` is an alias. Completions are only registered for
`aerospace`.

Coexistence with upstream AeroSpace: different bundle id, app name and socket → both can be installed. Each CLI talks
to its own server; whichever `aerospace` is first in `PATH` wins. Third-party tools that open the socket file directly
(rare) would need the new path.

Migration / what changes for the user:

- Release: one Accessibility grant for `HydroSpace.app` (new bundle id). Config files: unchanged. Persisted layout
  (`~/Library/Application Support/HydroSpace/`): unchanged.
- Dev flow (`hydrospace-restart`, `.debug/AeroSpaceApp`): binary names unchanged. The debug server and the debug CLI
  both move to the new debug socket, so `~/.local/bin/{aerospace,hydrospace}` → `.debug/aerospace` keep working. The
  debug binary isn't a bundle: its Accessibility grant belongs to the terminal (WezTerm), so nothing to re-grant.
- Conflict to resolve: once the release app is installed, `~/.local/bin/{aerospace,hydrospace}` (debug CLI) would
  shadow the release CLI in `PATH` and talk to the debug socket. Suggest renaming the dev symlinks to
  `aerospace-dev`/`hydrospace-dev` (user's own home.nix, not touched by me).
- Debug + release side by side keeps working as upstream designed: the debug server disables the release server while
  it runs (`toggleReleaseServerIfDebug`, now via the HydroSpace release socket).

## 3. Versioning

- Independent semver, starting at `0.1.0`. Tags: **`hydrospace-v0.1.0`**, not `v0.1.0`: the local clone has 64
  upstream `v*` tags, and an accidental `git push --tags` must not trigger 64 release runs or clash with upstream.
- `.build-info.txt` keeps its 3 lines (version, hash, short hash) → `aerospace --version` prints
  `0.1.0 <hash>`; the menu shows `HydroSpace v0.1.0 <hash>`. The upstream base (e.g. `v0.21.3-Beta`, from
  `git describe --tags --match 'v*'`) goes into the release notes.
- `0.x` while features churn; bump minor for features, patch for fixes.

## 4. Release workflow (`.github/workflows/release.yml`)

Triggers:

- `push: tags: ['hydrospace-v*']` → real release.
- `workflow_dispatch` (inputs: `version`, `mode` = `artifact` | `prerelease`) → dry run. `artifact` only uploads a
  workflow artifact. `prerelease` publishes a GitHub **prerelease** `hydrospace-v<version>` (e.g. `0.1.0-rc.1`)
  without a flake bump, so the Nix package can be tested against a real public URL. (Draft releases don't work for
  that: their assets need auth.)

Job `release` (runner `xcode-27`, environment `release`, permissions `contents: write`):

1. checkout (full history for `git describe`), `.github/gh-actions-runner-xcode-select.sh`, `brew install bash fish
   swiftly`, `swiftly install` (copied from `build.yml`).
2. Version from the tag (`hydrospace-v0.1.0` → `0.1.0`); fail if it isn't semver.
3. Temporary keychain + p12 import (§1).
4. `./build-release.sh --build-version $ver --codesign-identity "HydroSpace Code Signing"` (builds, validates layout,
   rpaths, universal binary, `codesign -v`).
5. Assert DR == `resources/hydrospace-designated-requirement.txt`.
6. `shasum -a 256` → `HydroSpace-v$ver.zip.sha256`.
7. `gh release create hydrospace-v$ver HydroSpace-v$ver.zip{,.sha256} --title "HydroSpace v$ver"
   --generate-notes [--prerelease]`.
8. Delete the keychain (`if: always()`).

Job `bump-flake` (only for tag pushes, after `release`, permissions `contents: write`, `pull-requests: write`):

- Writes `nix/release.json` (`{version, url, hash}`), where `hash` is the SRI sha256 of the **zip file**
  (`openssl dgst -sha256 -binary zip | base64`). The package uses `fetchurl` + `unzip` instead of `fetchzip` for
  exactly this reason: no Nix needed in CI to compute the hash.
- Pushes branch `release/hydrospace-v$ver` and opens a PR "nix: bump HydroSpace to v$ver" against `main`. The user
  merges it; flake users get the update on `nix flake update hydrospace`.
- Requires repo setting *Actions → General → Allow GitHub Actions to create and approve pull requests* (currently
  **off**). Note: PRs opened with `GITHUB_TOKEN` don't trigger other workflows; fine here.

Optional job `nix-check` on PRs touching `flake.nix`/`nix/**` (`macos` runner + `DeterminateSystems/nix-installer`
or `cachix/install-nix-action`, pinned in `actions.lock`): `nix flake check` + `nix build .#hydrospace`.

Releasing then is: `git tag hydrospace-v0.2.0 origin/main && git push origin hydrospace-v0.2.0`, then merge the bump PR.

Existing `build.yml` `build-release` job (ad-hoc signing + `install-from-sources.sh` via an `aerospace-dev` brew cask)
gets adapted to the renamed zip/app. No upstream brew cask is published by us.

## 5. Nix

Files (flake-independent parts in `nix/`, so they're usable without flakes):

```
flake.nix            outputs
flake.lock           committed; pins nixpkgs (nixpkgs-unstable). Consumers may use `inputs.nixpkgs.follows`
nix/release.json     { "version", "url", "hash" }   ← only file the bump PR touches
nix/package.nix      callPackage-able derivation
nix/hm-module.nix    programs.hydrospace
```

`package.nix` (modelled on nixpkgs' `aerospace`): `fetchurl` the zip, `unzip`, `dontStrip = true` and no fixup that
rewrites Mach-O (would break the signature), install `Applications/HydroSpace.app`, `bin/aerospace`,
`bin/hydrospace -> aerospace`, man pages (`installManPage`), bash/fish/zsh completions; `versionCheckHook`;
`meta.platforms = [ "aarch64-darwin" ]`, `mainProgram = "aerospace"`, `sourceProvenance = binaryNativeCode`, MIT.
(The binaries are universal; adding `x86_64-darwin` later is one line.)

Flake outputs:

- `packages.aarch64-darwin.{hydrospace,default}`
- `overlays.default` (`hydrospace = final.callPackage ./nix/package.nix { }`)
- `homeModules.default` + `homeManagerModules.default` (same module; HM is moving to the `homeModules` name)
- `checks.aarch64-darwin`: the package + an eval test of the module

HM module `programs.hydrospace`:

```nix
programs.hydrospace = {
  enable = true;
  package = <defaults to pkgs.callPackage ./package.nix {}>;  # null = don't install, only run
  launchd.enable = true;       # default false
  launchd.keepAlive = true;    # default true
};
```

- `home.packages = [ cfg.package ]` (app via HM's darwin app linking/copying, CLI, man pages, completions).
- launchd agent `launchd.agents.hydrospace`: `Program = ${pkg}/Applications/HydroSpace.app/Contents/MacOS/HydroSpace`,
  `RunAtLoad = true`, `KeepAlive = { SuccessfulExit = false; }` when keepAlive (restarts after a crash, but menu-bar
  *Quit* stays quit; upstream HM uses plain `true`, which makes Quit impossible), `ProcessType = "Interactive"`, logs
  in `~/Library/Logs/HydroSpace/{out,err}.log`, `EnvironmentVariables.HYDROSPACE_LAUNCHD = "1"`.
  Launchd's PATH is minimal; `exec-and-forget` commands should use the toml's `[exec.env-vars]` (same as for any
  login-item start). Optional (open question): the module sets `PATH` to include the HM profile.
- No `settings` option, no `home.file`, no `onChange` reload. Never writes a config file.

`start-at-login` vs launchd (we can't rewrite the toml like upstream HM does): small runtime change in
`syncStartAtLogin()`: if `HYDROSPACE_LAUNCHD=1` **or** the app runs from `/nix/store/`, `start-at-login = true` is
ignored (the `SMAppService` item would point at a store path that gets garbage-collected, or double-start next to the
launchd agent), any stale registration is unregistered, and a warning is printed to stderr (→ the launchd log).
Docs (`guide.adoc` + module option description) say: with Nix, use `launchd.enable` and set `start-at-login = false`.
`after-login-command` is already deprecated/no-op.

Gatekeeper / quarantine: files fetched by the Nix daemon get no `com.apple.quarantine` xattr (and NARs can't carry
xattrs), so Gatekeeper never assesses the self-signed app; it just launches. A browser-downloaded zip is quarantined
→ `xattr -dr com.apple.quarantine HydroSpace.app` (documented in the release notes).

Wiring into the user's standalone, non-flake `~/.config/home-manager/home.nix` (docs only; I won't touch it):

- A. **Convert HM to a flake** (recommended): `flake.nix` with inputs `nixpkgs`, `home-manager`,
  `hydrospace.url = "github:SeabertYuan/HydroSpace"` (+ `inputs.nixpkgs.follows`), `modules = [ ./home.nix
  hydrospace.homeModules.default ]`; `home-manager switch --flake ~/.config/home-manager`. Reproducible
  (`flake.lock`), update with `nix flake update hydrospace`.
- B. **No flake**: `imports = [ "${builtins.fetchTarball "https://github.com/SeabertYuan/HydroSpace/archive/main.tar.gz"}/nix/hm-module.nix" ];`
  (pin with a commit URL + `sha256` for reproducibility). Works because the module and package don't need the flake.
- C. `(builtins.getFlake "github:SeabertYuan/HydroSpace").homeModules.default` — works in HM's impure eval, but
  unpinned refs re-fetch every `tarball-ttl`; pin with `/<rev>`. Less nice than B.

## 6. First run on a new Mac

1. Add the input/module, `home-manager switch`.
2. HydroSpace starts (launchd or manually), macOS asks for Accessibility → grant once.
3. With `launchd.enable`, macOS shows a one-time "background item added" notification.
4. Updates (`nix flake update` + switch): new store path, same DR → the grant is kept; the agent restarts on the new
   path. Only a certificate rotation or a bundle-id change requires a new grant.

## 7. Verification

Before merging (no real release needed): `check.sh full`; `nix flake check`; HM module eval (`checks` + evaluating a
minimal HM config with `launchd.enable = true` and dumping the agent plist); `nix build` of the package against a
locally built zip (`--override-input`/a `file://` url); a local release build signed with the real cert (if imported
into the login keychain) to read and commit the DR; `actionlint` on the workflow. After the cert/secrets exist: a
`workflow_dispatch` dry run in `artifact` mode, then a `prerelease` (`0.1.0-rc.1`) to `nix build` from the real URL.

Only after the first real release: the automated bump PR, and the "grant survives an update" check (needs two
signed releases installed one after the other — do `rc.1` → `rc.2`).

## Open questions

1. Bundle ids `io.github.seabertyuan.hydrospace` / `.debug`, app name `HydroSpace.app`: OK?
2. CLI: keep `aerospace` + add `hydrospace` alias: OK? (Alternative: only `hydrospace`; breaks scripts.)
3. New socket path derived from the new id (coexists with upstream) vs keep `bobko.aerospace` socket name (drop-in for
   socket-level third-party tools, but clashes with an upstream install): new path OK?
4. Versioning `0.1.0`, tags `hydrospace-v*`: OK?
5. Enable *Allow GitHub Actions to create and approve pull requests* for the bump PR (or provide a fine-grained PAT)?
6. Single self-signed cert (20 y) vs own CA + leaf: single cert OK? Should I also import it into your login keychain?
7. Module defaults: `launchd.enable = false` (like upstream HM) and `KeepAlive = { SuccessfulExit = false; }`: OK?
   Should the agent set `PATH` to include your Nix profile?
8. `start-at-login` under Nix: ignore + stderr warning OK, or also show a GUI message?
9. Optional `nix-check` CI workflow on PRs: want it?
