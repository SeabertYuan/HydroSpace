import AppKit
import Common
import ServiceManagement

@MainActor
func syncStartAtLogin() {
    cleanupPlistFromPrevVersions()
    let service = SMAppService.mainApp
    switch true {
        case !config.startAtLogin: _ = try? service.unregister()
        case isDebug: print("'start-at-login = true' has no effect in debug builds")
        case isStartedByNixOrLaunchd(env: ProcessInfo.processInfo.environment, bundlePath: Bundle.main.bundlePath):
            // HydroSpace: the login item would point to a Nix store path that gets garbage collected, or it would
            // start a second instance next to the Home Manager launchd agent. See dev-docs/hydrospace-nix-release.md
            _ = try? service.unregister()
            eprint("'start-at-login = true' is ignored: HydroSpace is installed by Nix or started by launchd. " +
                "Use 'programs.hydrospace.launchd.enable = true' in Home Manager and set 'start-at-login = false'")
        default: _ = try? service.register()
    }
}

/// HYDROSPACE_LAUNCHD is set by the launchd agent of the Home Manager module (nix/hm-module.nix)
func isStartedByNixOrLaunchd(env: [String: String], bundlePath: String) -> Bool {
    env["HYDROSPACE_LAUNCHD"] == "1" || bundlePath.hasPrefix("/nix/store/")
}

private func cleanupPlistFromPrevVersions() { // todo Drop after a couple of versions
    let launchAgentsDir = FileManager.default.homeDirectoryForCurrentUser.appending(component: "Library/LaunchAgents/")
    Result { try FileManager.default.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true) }.getOrDie()
    let url: URL = launchAgentsDir.appending(path: "bobko.aerospace.plist")
    try? FileManager.default.removeItem(at: url)
}
