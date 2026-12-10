# HydroSpace: signed GitHub releases + Nix flake (Apple Silicon)

Status: **implemented** (Phase 2). The design questions were answered, see [Decisions](#decisions). The certificate
exists, the GitHub secrets are uploaded, the release workflow passed an artifact-only dry run. No tag/release exists
yet: the first release is tagged after the PR is merged, see [First release](#first-release).

## Goal

Install HydroSpace on any Apple Silicon Mac from Home Manager via a flake input `github:SeabertYuan/HydroSpace`:

- the app + CLI come from a **prebuilt, signed GitHub release** (like nixpkgs' `aerospace`), built in CI;
- a **self-signed** code-signing certificate gives a **stable designated requirement (DR)**, so the Accessibility
  (TCC) grant survives updates / new store paths;
- `aarch64-darwin` only;
- The Home Manager module installs the package, optionally runs the app at login via launchd and **optionally**
  writes `~/.config/hydrospace/hydrospace.toml` from `programs.hydrospace.settings`. The default (`settings = { }`)
  writes nothing: the hand-written `~/.hydrospace.toml` (+ legacy `~/.aerospace.toml`) keep working.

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
  (confirmed with `codesign -d -r- HydroSpace.app`; leaf SHA-1 `6578200b4b44d11bcb10ed30226ce7745d0afef7`). It depends only on
  the bundle id and the certificate, not on the binary or the path. So every release signed with the same cert
  satisfies the stored DR → **the grant survives updates and new store paths**.

Done:

1. Generate once with openssl (RSA 3072, 20 years, `CN=HydroSpace Code Signing`, `keyUsage=critical,digitalSignature`,
   `extendedKeyUsage=critical,codeSigning`, `basicConstraints=critical,CA:false`). Export a `.p12` with legacy PBE
   (`-legacy`), because macOS `security import` can't read OpenSSL 3's default p12 encryption. Files:
   `hydrospace-signing.{key,crt,p12}`, `p12-password.txt`.
2. Key material lives **outside the repo**: `~/Documents/hydrospace-dev/signing/` (dir 700, files 600) + recommended
   copy in a password manager. `.gitignore` gets `*.p12`, `*.key` as a safety net.
3. GitHub: secrets `HYDROSPACE_SIGNING_P12_BASE64`, `HYDROSPACE_SIGNING_P12_PASSWORD` in a **GitHub Environment
   `release`** whose deployment policy allows only tags `hydrospace-v*` and the branch `main`. PR workflows can't
   read them. (During the dry run the policy temporarily also allowed `feature/nix-release`; removed afterwards.)
4. The p12 is imported into the user's login keychain for local release builds (`./build-release.sh
   --codesign-identity "HydroSpace Code Signing"`). `security find-identity` shows it as `CSSMERR_TP_NOT_TRUSTED`;
   that's fine, codesign still signs with it.
5. The public DR is committed as `script/designated-requirement.txt` (not in `resources/`, that dir is bundled into
   the app). `script/check-designated-requirement.sh`, run by the release workflow, asserts that the built app has
   exactly this DR → a wrong cert / bundle id can never be released silently.

Security: whoever has the private key can sign binaries that inherit HydroSpace's Accessibility grant. Hence
environment-scoped secrets and no other copies.

CI signing: create a temporary keychain with a random password, import the p12 with `-T /usr/bin/codesign`,
`set-key-partition-list -S apple-tool:,apple:,codesign:` (no UI prompts), prepend it to the keychain search list,
build, and delete it in an `if: always()` step (runners are ephemeral anyway). If xcodebuild refuses the untrusted
self-signed identity on the runner, fallback: build with `-` (ad-hoc) and re-sign. Not needed: xcodebuild and
codesign accept the untrusted identity (locally and in the dry run).

Key rotation: a new cert means a new leaf hash → one Accessibility re-grant per Mac (the app already calls
`tccutil reset Accessibility <bundle id>` when the stored entry doesn't match, so the user just re-ticks the box).
Rotate only on compromise. (Alternative not proposed: an own root CA with DR `certificate root = H"<CA>"` lets you
rotate the leaf without re-grant, at the cost of managing a CA. Overkill for one user.)

## 2. Identity: bundle ids, names, socket

| thing                          | before                              | now                                                          |
|--------------------------------|-------------------------------------|--------------------------------------------------------------|
| release bundle id              | `bobko.aerospace`                   | `io.github.seabertyuan.hydrospace`                           |
| debug bundle id                | `bobko.aerospace.debug`             | `io.github.seabertyuan.hydrospace.debug`                     |
| app bundle / executable        | `AeroSpace.app` / `AeroSpace`       | `HydroSpace.app` / `HydroSpace`                              |
| app name (menu, dialogs, CLI messages) | `AeroSpace` / `AeroSpace-Debug` | `HydroSpace` / `HydroSpace-Debug`                     |
| CLI in the release / Nix package | `bin/aerospace`                   | `bin/hydrospace` only (no `aerospace`: it would clash with an upstream install) |
| man pages / completions        | `aerospace*.1`, `_aerospace` …      | `hydrospace*.1`, `_hydrospace`, `hydrospace.fish`, bash `hydrospace` (command names rewritten) |
| socket                         | `/tmp/bobko.aerospace[.debug]-$USER.sock` | `/tmp/io.github.seabertyuan.hydrospace[.debug]-$USER.sock` (derived from the id, as before) |
| UserDefaults domain            | bundle id                           | bundle id (new domain; only the experimental menu-bar style lives there) |
| GUI message dir                | `/tmp/bobko.aerospace/`             | `/tmp/io.github.seabertyuan.hydrospace/`                     |
| release zip                    | `AeroSpace-v$ver.zip`               | `HydroSpace-v$ver.zip` (root dir `HydroSpace-v$ver/`)        |
| local brew casks (install-from-sources.sh) | `aerospace`, `aerospace-dev` | `hydrospace`, `hydrospace-dev` (an upstream `aerospace` cask is left alone) |
| SPM products, Xcode target/scheme | `AeroSpaceApp`, `aerospace`, `AeroSpace` | unchanged (less churn; the dev flow keeps working)   |

Centralized in `Sources/Common/appMetadata.swift` (ids + app name; everything in Swift derives from it),
`xcode/project.yml` (`PRODUCT_BUNDLE_IDENTIFIER`, `PRODUCT_NAME`; the pbxproj is regenerated) and
`script/app-names.sh` (`APP_NAME`, `CLI_NAME`, `rename-cli-in-text`), sourced by `build-release.sh`,
`build-shell-completion.sh`, `script/build-release-app.sh`, `script/validate-release-binaries.sh`,
`script/build-brew-cask.sh`, `script/check-designated-requirement.sh`.

The SwiftPM CLI product is still `aerospace`; `build-release.sh` packs it as `bin/hydrospace`. Man pages and the
completion grammar are rewritten with `rename-cli-in-text`: `aerospace` as a command (`aerospace focus`,
`\fBaerospace\fP`, `{{{ aerospace list-workspaces }}}`) becomes `hydrospace`; config paths (`~/.aerospace.toml`,
`aerospace/aerospace.toml`) are left alone. Help texts inside the binary (`hydrospace focus --help`) still say
`aerospace` (generated from `docs/aerospace-*.adoc`; renaming them would be a big upstream-merge burden).

Coexistence with upstream AeroSpace: different bundle id, app name, socket, CLI name, man pages and completions → both
can be installed side by side, even in the same Nix profile. Third-party tools that call `aerospace` or open the
socket file directly need to use `hydrospace` / the new socket path.

What changes for the user:

- Release: one Accessibility grant for `HydroSpace.app` (new bundle id). Config files: unchanged. Persisted layout
  (`~/Library/Application Support/HydroSpace/`): unchanged. In the HydroSpace config, `exec-and-forget aerospace …`
  must become `hydrospace …` when the release is used (the release package has no `aerospace`).
- Dev flow (`hydrospace-restart`, `.debug/AeroSpaceApp`, `.debug/aerospace`): binary names unchanged. The debug server
  and the debug CLI both move to the new debug socket, so `~/.local/bin/{aerospace,hydrospace}` → `.debug/aerospace`
  keep working. The debug binary isn't a bundle: its Accessibility grant belongs to the terminal (WezTerm), so nothing
  to re-grant.
- Once the release is installed, `~/.local/bin/hydrospace` (debug CLI, debug socket) shadows the release
  `hydrospace` if `~/.local/bin` comes first in `PATH`. Rename the dev symlinks, e.g. to `hydrospace-dev`.
- Debug + release side by side keeps working as upstream designed: the debug server disables the release server while
  it runs (`toggleReleaseServerIfDebug`, now via the HydroSpace release socket).

## 3. Versioning

- Independent semver, starting at `0.1.0`. Tags: **`hydrospace-v0.1.0`**, not `v0.1.0`: the local clone has 64
  upstream `v*` tags, and an accidental `git push --tags` must not trigger 64 release runs or clash with upstream.
- `.build-info.txt` keeps its 3 lines (version, hash, short hash) → `hydrospace --version` prints
  `HydroSpace CLI client version: 0.1.0 <hash>`; the menu shows `HydroSpace v0.1.0 <hash>`. The upstream base (e.g.
  `v0.21.3-Beta`, `git describe --tags --match 'v*'`) goes into the release notes.
- `0.x` while features churn; bump minor for features, patch for fixes.

## 4. Release workflow (`.github/workflows/release.yml`)

Triggers:

- `push: tags: ['hydrospace-v*']` → real release + flake bump PR.
- `workflow_dispatch` (inputs: `version`, `mode` = `artifact` | `prerelease`). `artifact` = dry run: the signed zip is
  only uploaded as a workflow artifact. `prerelease` publishes a GitHub **prerelease** `hydrospace-v<version>` (e.g.
  `0.1.0-rc.1`) without a flake bump, to test the Nix package against a real public URL. (Draft releases don't work
  for that: their assets need auth.) Dispatch only works once the workflow is on `main`, and the `release`
  environment only lets `main` and `hydrospace-v*` tags sign.
- Release vs dry run is decided by the ref (`refs/tags/hydrospace-v*`), not by the event.

Job `release` (runner `xcode-27`, environment `release`, permissions `contents: write`): checkout (full history),
Xcode select, `brew install bash fish swiftly`, `swiftly install` (as in `build.yml`) → version from the tag or the
input (must be semver) → temporary keychain + p12 import → `./build-release.sh --build-version $ver
--codesign-identity "HydroSpace Code Signing"` (build, validate layout/rpaths/dylibs/universal/`codesign -v`) →
`script/check-designated-requirement.sh` → `HydroSpace-v$ver.zip.sha256` + release notes → upload artifact →
`gh release create hydrospace-v$ver … --generate-notes [--prerelease]` → delete the keychain (`if: always()`).

Job `bump-flake` (tag pushes only, `ubuntu-latest`, permissions `contents: write`, `pull-requests: write`): writes
`nix/release.json` (`{version, url, hash}`), where `hash` is the SRI sha256 of the **zip file**
(`openssl dgst -sha256 -binary | base64`). The package uses `fetchurl` + `unzip` instead of `fetchzip` for exactly this
reason: no Nix needed in CI to compute the hash. Pushes `release/bump-hydrospace-v$ver` and opens the PR
"nix: bump HydroSpace to v$ver". Needs *Allow GitHub Actions to create and approve pull requests* (on). PRs opened
with `GITHUB_TOKEN` don't trigger other workflows (so `nix-check` doesn't run on them; the change is data only).

`.github/workflows/nix-check.yml`: on PRs touching `flake.nix`, `flake.lock`, `nix/**`: `ubuntu-latest` +
`cachix/install-nix-action`, `nix flake check --all-systems --no-build` (the module tests run at evaluation time) and
`nixfmt --check`. New actions are added to `.github/workflows/actions.lock` by hand, in the same format.

`build.yml`'s `build-release` job (ad-hoc signing + `install-from-sources.sh`) keeps working with the renamed zip/app
and the `hydrospace-dev` cask. `script/publish-release.sh` is upstream's manual release script and isn't used.

## 5. Nix

```
flake.nix            outputs
flake.lock           committed; pins nixpkgs-unstable (only used for `packages`; the module and the overlay use the
                     consumer's pkgs)
nix/release.json     { "version", "url", "hash" }   ← the only file the bump PR touches. null until the first release
nix/package.nix      callPackage-able derivation
nix/hm-module.nix    programs.hydrospace (doesn't need the flake)
nix/checks.nix       evaluation tests of the module (Home Manager options are stubbed, no HM input needed)
```

`package.nix` (modelled on nixpkgs' `aerospace`): `fetchurl` the zip + `unzip`; `dontStrip` (stripping breaks the
signature); installs `Applications/HydroSpace.app`, `bin/hydrospace`, man pages, bash/fish/zsh completions;
`versionCheckHook`; `meta.platforms = [ "aarch64-darwin" ]`, `mainProgram = "hydrospace"`,
`sourceProvenance = binaryNativeCode`. Arguments `release` and `src` can be overridden to test a local zip. The
binaries are universal; adding `x86_64-darwin` later is one line.

Flake outputs: `packages.aarch64-darwin.{hydrospace,default}` (empty until `nix/release.json` is filled),
`overlays.default`, `homeModules.default` + `homeManagerModules.default` (same module; older name), `checks`,
`formatter` (nixfmt).

HM module `programs.hydrospace`:

```nix
programs.hydrospace = {
  enable = true;
  package = <pkgs.callPackage nix/package.nix { }>; # null = install nothing
  settings = { };            # TOML attrs. { } (default) = write nothing
  launchd.enable = false;    # default
  launchd.keepAlive = true;  # default
};
```

- `home.packages = [ package ]` (Home Manager links/copies the app to `~/Applications/Home Manager Apps`).
- `settings != { }` → `xdg.configFile."hydrospace/hydrospace.toml"` (`pkgs.formats.toml`), `onChange` runs
  `hydrospace reload-config` if HydroSpace is running. If `settings` contains `start-at-login`, it's written as `false`.
- launchd agent `org.nix-community.home.hydrospace`: `Program = …/HydroSpace.app/Contents/MacOS/HydroSpace`,
  `RunAtLoad`, `KeepAlive = { SuccessfulExit = false; }` (restart after a crash or a kill; menu-bar *Quit* exits 0 and
  stays quit) or `false`, `ProcessType = Interactive`, logs `~/Library/Logs/hydrospace.{out,err}.log`, environment
  `HYDROSPACE_LAUNCHD=1`, `XDG_CONFIG_HOME`, and `PATH` = HM profile, `/etc/profiles/per-user/$USER`,
  `/run/current-system/sw`, the default Nix profile, Homebrew, system dirs (launchd's default PATH is only the system
  dirs, and `exec-and-forget` / `exec-*` callbacks inherit it). Override with
  `launchd.agents.hydrospace.config.EnvironmentVariables.PATH = lib.mkForce "…"`.
- Assertions: macOS only; `settings."start-at-login" = true` requires `launchd.enable` (like upstream HM's aerospace
  module); `launchd.enable` requires a package; `settings` together with a `home.file` that manages
  `~/.hydrospace.toml` fails (HydroSpace refuses two `hydrospace` config files).

Config file collisions (`settings` is optional; without it nothing changes):

- If you already write `~/.config/hydrospace/hydrospace.toml` with your own `home.file`/`xdg.configFile`, either keep
  doing that and leave `settings` empty, or move the content to `settings` and delete your own entry. Both at once is a
  Home Manager conflict error.
- A hand-written (not HM-managed) `~/.hydrospace.toml` next to the generated file: HydroSpace refuses to start
  ("ambiguous config"). Delete it when you switch to `settings`. A legacy `~/.aerospace.toml` is still merged
  underneath.

`start-at-login` at runtime: `syncStartAtLogin()` ignores `start-at-login = true` if `HYDROSPACE_LAUNCHD=1` or the app
runs from `/nix/store/` (the `SMAppService` login item would point to a store path that gets garbage-collected, or
start a second instance next to the launchd agent), unregisters a stale login item and prints a warning to stderr
(→ the launchd log). Pure check `isStartedByNixOrLaunchd` is unit-tested.

Gatekeeper / quarantine: files fetched by Nix get no `com.apple.quarantine` xattr (NARs can't carry xattrs), so
Gatekeeper never assesses the self-signed app; it just launches (`spctl -a` says "rejected", which only matters for
quarantined files). A browser-downloaded zip is quarantined → `xattr -dr com.apple.quarantine HydroSpace.app`.

### Wiring into a standalone Home Manager

A. Flake-based Home Manager (recommended; reproducible via `flake.lock`, update with `nix flake update hydrospace`):

```nix
# ~/.config/home-manager/flake.nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11";
    home-manager.url = "github:nix-community/home-manager/release-25.11";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    hydrospace.url = "github:SeabertYuan/HydroSpace";
    hydrospace.inputs.nixpkgs.follows = "nixpkgs";
  };
  outputs = { nixpkgs, home-manager, hydrospace, ... }: {
    homeConfigurations.seabert = home-manager.lib.homeManagerConfiguration {
      pkgs = nixpkgs.legacyPackages.aarch64-darwin;
      modules = [ ./home.nix hydrospace.homeModules.default ];
    };
  };
}
```

`home-manager switch --flake ~/.config/home-manager#seabert`.

B. Keep the channel-based `home.nix` (no flake):

```nix
imports = [
  "${builtins.fetchTarball "https://github.com/SeabertYuan/HydroSpace/archive/main.tar.gz"}/nix/hm-module.nix"
];
```

Unpinned: re-fetched after `tarball-ttl` (1 h). Pin with `archive/<commit>.tar.gz` + `sha256 = "…"` for
reproducibility. (`(builtins.getFlake "github:SeabertYuan/HydroSpace").homeModules.default` works as well in HM's
impure evaluation.)

Then in `home.nix`:

```nix
programs.hydrospace = {
  enable = true;
  launchd.enable = true;
};
```

## 6. First run on a new Mac

1. Add the module, `home-manager switch`.
2. HydroSpace starts (launchd or manually), macOS asks for Accessibility → grant once.
3. With `launchd.enable`, macOS shows a one-time "background item added" notification.
4. Updates (`nix flake update` + switch): new store path, same DR → the grant is kept; Home Manager reloads the agent,
   which starts the new store path. Only a certificate rotation or a bundle-id change requires a new grant.

## 7. Verification

Done before merging:

- `check.sh full` (build, tests incl. `StartAtLoginTest`, lint, generate, uncommitted files).
- Local `./build-release.sh --build-version 0.1.0-local.1 --codesign-identity "HydroSpace Code Signing"` with the
  real cert: layout/dylib validation passes, DR as above, `codesign --verify --strict --deep` OK, Info.plist has the
  new id/name, zip contains `bin/hydrospace`, `hydrospace*.1`, `_hydrospace` etc.
- `nix flake check` (module tests: 8 cases) and `nixfmt --check`; `actionlint` on the workflows.
- `nix build` of `nix/package.nix` against the local zip (`src`/`release` overrides): `versionCheckHook` passes, the
  signature in the store path is intact, no quarantine xattr.
- Real Home Manager evaluation (channel `<home-manager>`) of a test config with `launchd.enable` + `settings`:
  activation package builds, agent plist and generated TOML look right.
- CI dry run of `release.yml` (artifact only) on the branch, via a temporary `push` trigger (dispatch needs the
  workflow on `main`), see the PR. The temporary trigger and the environment branch rule were removed afterwards.

Only after the first real release: the automated bump PR, `nix build github:SeabertYuan/HydroSpace`, and "the grant
survives an update" (needs two signed releases installed one after the other).

## First release

After this PR is merged:

1. `git fetch origin && git tag hydrospace-v0.1.0 origin/main && git push origin hydrospace-v0.1.0`
2. Wait for the `release` workflow; check the release page (zip + `.sha256`).
3. Merge the PR "nix: bump HydroSpace to v0.1.0" opened by the workflow.
4. `nix build github:SeabertYuan/HydroSpace` and wire it into Home Manager (above).

## Decisions

Answers to the Phase 1 open questions:

1. Bundle ids `io.github.seabertyuan.hydrospace` / `.debug`, `HydroSpace.app`: yes.
2. CLI: `hydrospace` only. No `aerospace` alias in the release / Nix package (it would clash with an upstream
   AeroSpace install).
3. Own socket derived from the new bundle id: yes.
4. Version `0.1.0`, tags `hydrospace-v*`: yes.
5. *Allow GitHub Actions to create and approve pull requests* is on. Default workflow permissions stay read; the
   workflow requests `contents`/`pull-requests: write` per job.
6. One self-signed cert (20 years), also imported into the user's login keychain: yes.
7. `launchd.enable` off by default, `KeepAlive = { SuccessfulExit = false; }`, Nix profile on the agent `PATH`: yes.
8. `start-at-login` under Nix: log-only warning.
9. Cheap flake-evaluation CI check on PRs: yes.
10. New: the HM module may configure HydroSpace. Optional `programs.hydrospace.settings` (default `{ }` = write
    nothing) writes `~/.config/hydrospace/hydrospace.toml`; assertion for `start-at-login` without launchd like
    upstream HM's aerospace module.
