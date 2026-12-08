import AppKit
import Common

enum GlobalObserver {
    private static func onNotif(_ notification: Notification) {
        // Third line of defence against lock screen window. See: closedWindowsCache
        // Second and third lines of defence are technically needed only to avoid potential flickering
        if (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == lockScreenAppBundleId {
            return
        }
        let notifName = notification.name.rawValue
        Task.startUnstructured { @MainActor in
            if !TrayMenuModel.shared.isEnabled { return }
            if notifName == NSWorkspace.didActivateApplicationNotification.rawValue {
                scheduleCancellableCompleteRefreshSession(.globalObserver(notifName), optimisticallyPreLayoutWorkspaces: true)
            } else {
                scheduleCancellableCompleteRefreshSession(.globalObserver(notifName))
            }
        }
    }

    private static func onMonitorsMaybeChanged(_ notification: Notification) {
        let notifName = notification.name.rawValue
        Task.startUnstructured { @MainActor in
            scheduleMonitorsRefresh(notifName)
        }
    }

    private static func onHideApp(_ notification: Notification) {
        let notifName = notification.name.rawValue
        Task.startUnstructured { @MainActor in
            guard let token: RunSessionGuard = .isServerEnabled else { return }
            try await runLightSession(.globalObserver(notifName), token) {
                if config.automaticallyUnhideMacosHiddenApps {
                    if let w = prevFocus?.windowOrNil,
                       w.macAppUnsafe.nsApp.isHidden,
                       // "Hide others" (cmd-alt-h) -> don't force focus
                       // "Hide app" (cmd-h) -> force focus
                       MacApp.allAppsMap.values.count(where: { $0.nsApp.isHidden }) == 1
                    {
                        // Force focus
                        _ = w.focusWindow()
                        w.nativeFocus()
                    }
                    for app in MacApp.allAppsMap.values {
                        app.nsApp.unhide()
                    }
                }
            }
        }
    }

    @MainActor
    static func initObserver() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main, using: onHideApp)
        nc.addObserver(forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main, using: onNotif)
        // Display hotplug, resolution/arrangement/main display change, Dock/menu bar change, lid close/open
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: onMonitorsMaybeChanged)
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: onMonitorsMaybeChanged)
        nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: onMonitorsMaybeChanged)
        nc.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main, using: onMonitorsMaybeChanged)

        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
            guard let token: RunSessionGuard = .isServerEnabled else { return }
            // todo reduce number of refreshSession in the callback
            //  resetManipulatedWithMouseIfPossible might call its own refreshSession
            //  The end of the callback calls refreshSession
            Task.startUnstructured { @MainActor in
                // Like in i3, a mouse click focuses the window, not the container selected by `focus parent`
                _ = setSelectedContainer(nil)
                try await resetManipulatedWithMouseIfPossible()
                let mouseLocation = mouseLocation
                let clickedMonitor = mouseLocation.monitorApproximation
                switch true {
                    // Detect clicks on desktop of different monitors
                    case clickedMonitor.visibleRect.contains(mouseLocation) && clickedMonitor.visibleWorkspace != globalFocus.workspace:
                        _ = try await runLightSession(.globalObserverLeftMouseUp, token) {
                            clickedMonitor.visibleWorkspace.focusWorkspace()
                        }
                    // Detect close button clicks for unfocused windows. Yes, kAXUIElementDestroyedNotification is that unreliable
                    //  And trigger new window detection that could be delayed due to mouseDown event
                    default:
                        scheduleCancellableCompleteRefreshSession(.globalObserverLeftMouseUp)
                }
            }
        }
    }
}

@MainActor private var monitorsRefreshTask: Task<(), any Error>? = nil

/// HydroSpace. macOS posts several notifications per display reconfiguration. NSScreen.screens, and positions of windows
/// that macOS moves off a removed display, may lag behind the notifications.
/// So: debounce, refresh, then keep re-checking the monitor configuration for a few seconds
@MainActor private func scheduleMonitorsRefresh(_ notifName: String) {
    monitorsRefreshTask?.cancel()
    monitorsRefreshTask = Task.startUnstructured { @MainActor in
        try await Task.sleep(for: .milliseconds(200))
        var prev = monitorsFingerprint()
        refreshAfterMonitorsChange(notifName)
        for _ in 1 ... 6 {
            try await Task.sleep(for: .milliseconds(500))
            let current = monitorsFingerprint()
            if current != prev {
                prev = current
                refreshAfterMonitorsChange(notifName)
            }
        }
        refreshAfterMonitorsChange(notifName) // Pick up windows that macOS has moved in the meantime
    }
}

@MainActor private func refreshAfterMonitorsChange(_ notifName: String) {
    DecorationsController.shared.invalidate()
    scheduleCancellableCompleteRefreshSession(.globalObserver(notifName))
}

private func monitorsFingerprint() -> [String] {
    globalUnsortedMonitorInfos.map { "\($0.displayId.map(String.init) ?? "nil") \($0.rect) \($0.visibleRect)" }
}
