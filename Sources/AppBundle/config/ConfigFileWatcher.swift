import Common
import Foundation

private final class ConfigFileWatcher {
    private let source: DispatchSourceFileSystemObject
    private let fd: Int32

    init?(url: URL, onChange: @escaping @MainActor () -> Void) {
        fd = unsafe open(url.path, O_EVTONLY)
        if fd < 0 { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .revoke],
            queue: .main,
        )
        source.setEventHandler { MainActor.checkIsolated { onChange() } }
        source.setCancelHandler { [fd] in close(fd) }
        source.activate()
    }

    deinit {
        source.cancel()
    }
}

@MainActor private var currentWatchers: [ConfigFileWatcher] = []
@MainActor private var debounceTask: Task<Void, any Error>? = nil

private let debounceDelay: Duration = .milliseconds(200)

@MainActor func syncConfigFileWatcher() {
    currentWatchers = []
    if !config.autoReloadConfig { return }
    // HydroSpace: watch every merged config file (HydroSpace + legacy AeroSpace)
    for url in allConfigUrls {
        guard let watcher = ConfigFileWatcher(url: url, onChange: onConfigFileChanged) else { continue }
        currentWatchers.append(watcher)
    }
}

@MainActor private func onConfigFileChanged() {
    debounceTask?.cancel()
    debounceTask = Task.startUnstructured {
        try await Task.sleep(for: debounceDelay)
        if let token: RunSessionGuard = .isServerEnabled {
            try await runLightSession(.configAutoReload, token) {
                _ = await reloadConfig_nonCancellable()
            }
        }
    }
}
