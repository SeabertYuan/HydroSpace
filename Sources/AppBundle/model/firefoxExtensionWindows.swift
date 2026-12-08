import AppKit
import Common

// HydroSpace: Firefox extension pop-out windows (Bitwarden, MetaMask, 1Password "pop out", ...)
//
// From the Accessibility API point of view, these windows are indistinguishable from regular Firefox windows
// (AXStandardWindow subrole, all titlebar buttons are enabled, normal window level). The only reliable difference is the
// title. Firefox prefixes the title of windows that don't have the location bar (popups) with the name of the
// extension: "Extension: (Bitwarden Password Manager) - Bitwarden". Regular windows never get the prefix.
// See axDumps/firefox_extension_popup_window_bitwarden.json5
//
// The title is usually not known yet when the window appears, that's why the window is also floated later, when its
// title changes (once, and unless the user or on-window-detected callbacks already decided the layout of the window)

private let firefoxExtensionWindowTitlePrefix = "Extension: ("

func isFirefoxExtensionWindowTitle(_ title: String?) -> Bool {
    title?.hasPrefix(firefoxExtensionWindowTitlePrefix) == true
}

extension Window {
    /// Called right after the window is detected (after on-window-detected callbacks)
    @MainActor
    func armFloatingByTitleIfNeeded(isFirefox: Bool) async {
        guard isFirefox, parent is TilingContainer else { return }
        for callback in config.onWindowDetected where await callback.matches(self) {
            return // The user has a rule for this window. Respect it
        }
        floatsWhenTitleRevealsPopup = true
    }

    /// Returns true if the window must be floated now
    @MainActor
    func shouldFloatOnTitleChange(_ title: String?) -> Bool {
        guard floatsWhenTitleRevealsPopup, isFirefoxExtensionWindowTitle(title) else { return false }
        floatsWhenTitleRevealsPopup = false // Once. If the user tiles the window back, it stays tiled
        return parent is TilingContainer
    }

    /// Float the window that was tiled by mistake and center it on its monitor (the tiled position is meaningless)
    @MainActor
    func floatDetectedPopup() {
        guard let workspace = nodeWorkspace else { return }
        bindAsFloatingWindow(to: workspace)
        guard let size = lastFloatingSize else { return }
        let rect = workspace.workspaceMonitorInfo.visibleRect
        setAxFrame(
            Point(x: rect.topLeftX + ((rect.width - size.width) / 2).rounded(), y: rect.topLeftY + ((rect.height - size.height) / 2).rounded()),
            size,
        )
    }
}

@MainActor
func titleChangedFloatIfPopup(_ window: Window) async {
    guard window.floatsWhenTitleRevealsPopup, let token: RunSessionGuard = .isServerEnabled else { return }
    let title = try? await window.getTitle(.cancellable)
    guard window.shouldFloatOnTitleChange(title) else { return }
    _ = try? await runLightSession(.ax("titleChanged"), token) {
        window.floatDetectedPopup()
    }
}
