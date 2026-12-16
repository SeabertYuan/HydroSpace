# Development Notes

To build/install from sources do the following:
1. Install dependencies
2. Create codesign certificate in `Keychain Access.app`
3. Run one of the entry point scripts to build/install from sources

If you struggle to build HydroSpace locally, you can also refer to [builds in GitHub Actions](https://github.com/SeabertYuan/HydroSpace/actions?query=branch%3Amain)

## Definitions

**SPM.** Swift package manager and Swift build tool. In other words, `swift` CLI tool

## 1. Install dependencies

1.  Install Xcode from App Store https://apps.apple.com/us/app/xcode/id497799835
2.  Install [swiftly](https://github.com/swiftlang/swiftly).
    Swiftly is a Swift toolchain manager that will make sure that you use the same swift version as written in `.swift-version` file.
    `brew install swiftly`
3.  If you want to build shell completion, install rust, bash and fish
    -   Install Rust using rustup. https://www.rust-lang.org/tools/install
    -   `brew install bash fish`
4.  If you want to build man pages, install Ruby >= 3.0. I recommend using [rbenv](https://github.com/rbenv/rbenv).
    -   `rbenv install 3.3.4` (or whatever 3.x version)
    -   Install asciidoctor using Ruby `bundler`. `cd HydroSpace && bundler install`

## 2. Create codesign certificate

If you want to run HydroSpace as App Bundle (HydroSpace.app) you need to create self-signed certificate that will be used to codesign HydroSpace.
Release artifact is built as App Bundle.
If you only plan to build the debug version of HydroSpace, you can run it from the terminal and custom certificate is not required.

1.  Open `Keychain Access.app`
2.  Menu -> `Keychain Access` -> `Certificate Assistance` -> `Create a Certificate...`
    -   Name: `hydrospace-codesign-certificate`
    -   Identity Type: `Self-Signed Root`
    -   Certificate Type: `Code Signing`

## 3. Entry point scripts

**Debug build**
-   `build-debug.sh` - Build debug build to `.debug` dir by using SPM. (Xcode is not involved)
-   `test.sh` - Run tests.
-   `swiftformat.sh` - Format the code.
-   `run-debug.sh` - Build and run the HydroSpace debug app. Quit the previous instance first (Ctrl-C, not Ctrl-Z).
    The launcher refuses to start when another debug app is running, including suspended older builds. The app also
    holds a process-lifetime lock per app identity/user, acquired before termination handlers, Accessibility prompts,
    hotkeys or the socket are touched. Direct launches cannot replace the socket while leaving another instance's
    overlays alive; rejecting a duplicate cannot run shutdown and disturb the active instance. A suspended process
    retains its lock. The kernel releases it even after a forced exit. Debug and release use separate locks.
    The renamed app also retains the pre-rename fork's corresponding lock so changing bundle IDs cannot bypass
    the single-instance guarantee during upgrades; `run-debug.sh` checks both executable names for the same reason.
    `ServerInstanceLockTest` exercises cross-process contention, suspension and forced-exit recovery.
-   `WorkspaceTest.testHideLoop*` and `testCancelledHideLoopDoesNotContinueWithStaleSnapshot` cover workspaces
    collected, windows moved, workspaces made visible, and refresh cancellation while the hide loop is suspended.
    The loop must revalidate tree membership and visibility after suspension and never force-unwrap a stale monitor.
-   `run-cli.sh` - Run `hydrospace` in CLI. Arguments are forwarded to `hydrospace` binary.
-   `build-docs.sh` - Build the site and man pages to `.site` and `.man` dirs respectively.
-   `build-shell-completion.sh` - Build shell completion to `.shell-completion`.
    You can test that the completion works properly by sourcing the file `source ./.shell-completion/zsh/_hydrospace`
-   `generate.sh` - Regenerate generated project files. `xcode/HydroSpace.xcodeproj` is generated, and some of the source files
    (the source files have `Generated` suffix in their names).

**Release build**
-   `build-release.sh` - Build release build to `.release` dir by using Xcode.
-   `install-from-sources.sh` - Build release build from sources and install it as `hydrospace-dev` brew cask.
    This script is "work in progress".
    Use it on your own risk.

## IDE

-   You can obviously [open the project in Xcode](#xcode).
-   You can use your editor of choice (Neovim, Vim, Emacs, Sublime, VS Code) by using [sourcekit-lsp LSP](https://github.com/apple/sourcekit-lsp).
    I only tested it in Neovim
-   AppCode. The initial codebase was written in AppCode and the IDE was pretty solid.
    But AppCode was unfortunately sunsetted, and it started falling apart.
    Last time I checked it, it didn't support Swift 5.9 features, and I couldn't make it reliably import the project.
    RIP

## Xcode

Even if you use LSP and another text editor, Xcode is still useful to attach debugger (though you can use `lldb` in CLI).

1.  To open the project in Xcode: File -> Open -> Choose `Package.swift` file instead of `xcode/HydroSpace.xcodeproj`.
    It's better to open `Package.swift`, because SPM project is more lightweight.
    `xcode/HydroSpace.xcodeproj` is only used in `*release*.sh` build scripts.
2.  After you opened the project in Xcode.
    Edit Scheme... -> Options -> Console -> Choose `Terminal`.
    This way Accessibility permission will be requested from Terminal.
    If you don't change Console to `Terminal`, Accessibility permission will be requested on every rebuild, because the debug binary is unsigned.

## Tips

- Use built-in "Accessibility Inspector.app" to inspect accessibility properties of windows
- Use [DeskPad](https://github.com/Stengo/DeskPad) or [BetterDisplay 2](https://github.com/waydabber/BetterDisplay) to emulate several monitors
- You can use `script/clean-project.sh` to clean the project when something goes wrong.
