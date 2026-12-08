import AppKit
import Common

// HydroSpace: persist-layout, saving. See dev-docs/hydrospace-persist-layout.md

/// Unit tests set it to a temporary directory. In unit tests, nil means "don't touch the disk"
@MainActor var persistedLayoutDirForTests: URL? = nil

/// ~/Library/Application Support/HydroSpace/layout.json. Debug builds use a separate file, because a debug build and
/// the release build can run at the same time
@MainActor var persistedLayoutUrl: URL? {
    let fileName = isDebug ? "layout-debug.json" : "layout.json"
    if let dir = persistedLayoutDirForTests { return dir.appending(component: fileName) }
    if isUnitTest { return nil }
    guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
    return appSupport.appending(component: "HydroSpace").appending(component: fileName)
}

/// layout.json is renamed to this file before it's restored. See ``loadPersistedLayoutForRestore()``
func restoringLayoutUrl(_ url: URL) -> URL {
    url.deletingPathExtension().appendingPathExtension("restoring.json")
}

/// Serializes the writes. Encoding and writing happen off the main actor
private let layoutFileQueue = DispatchQueue(label: "HydroSpace.persist-layout")

/// Saving starts once the startup restore is done. Otherwise, the flat tree of the freshly detected windows would
/// overwrite the file before it's restored
@MainActor private var isLayoutSavingEnabled = false
@MainActor private var lastSavedLayoutContent: PersistedLayoutContent? = nil
@MainActor private var persistLayoutTask: Task<(), any Error>? = nil

@MainActor private var canPersistLayout: Bool {
    isLayoutSavingEnabled && config.persistLayout && !serverArgs.isReadOnly
}

@MainActor func enableLayoutSaving() {
    isLayoutSavingEnabled = true
    schedulePersistLayout()
}

@MainActor func resetLayoutSavingForTests() {
    isLayoutSavingEnabled = false
    lastSavedLayoutContent = nil
    persistLayoutTask?.cancel()
    persistLayoutTask = nil
}

/// Called at the end of every refresh session. Saves the layout 1 second after the last call (crash safety)
@MainActor func schedulePersistLayout() {
    guard canPersistLayout else { return }
    persistLayoutTask?.cancel()
    persistLayoutTask = Task.startUnstructured { @MainActor in
        try await Task.sleep(for: .seconds(1))
        saveLayout(reason: "periodic")
    }
}

/// Called by the termination handler before windows are moved back on screen
/// - Parameter floatingRects: the actual rects of the windows. Graceful termination moves floating windows,
///   so their positions must be saved
@MainActor func saveLayoutOnTermination(floatingRects: [OpaqueWindowId: Rect]) {
    persistLayoutTask?.cancel()
    saveLayout(reason: "termination", floatingRects: floatingRects)
    layoutFileQueue.sync {} // Wait for the writes (including pending periodic ones) before the process exits
}

/// - Returns: true if the layout changed since the last save, and the write was scheduled
@MainActor
@discardableResult
func saveLayout(reason: String, floatingRects: [OpaqueWindowId: Rect] = [:]) -> Bool {
    guard canPersistLayout, let url = persistedLayoutUrl else { return false }
    let state = signposter.beginInterval(#function, "reason: \(reason)")
    defer { signposter.endInterval(#function, state) }
    let layout = capturePersistedLayout(reason: reason, floatingRects: floatingRects)
    if layout.content == lastSavedLayoutContent { return false }
    lastSavedLayoutContent = layout.content
    layoutFileQueue.async { writeLayoutFile(layout, url) }
    return true
}

private func writeLayoutFile(_ layout: PersistedLayout, _ url: URL) {
    do {
        let data = try encodePersistedLayout(layout)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    } catch {
        eprint("HydroSpace: can't save the layout to \(url.path): \(error)")
    }
}

@MainActor
func capturePersistedLayout(reason: String, floatingRects: [OpaqueWindowId: Rect] = [:]) -> PersistedLayout {
    let world = captureFrozenWorld(floatingRects: floatingRects)
    var refs: [PersistedWindowRef] = []
    var apps: [Int32: PersistedApp] = [:]
    for id in world.windowIds.sorted(by: { $0.rawId < $1.rawId }) {
        guard let window = Window.get(byId: id) ?? macosMinimizedWindowsContainer.children.first(where: { ($0 as? Window)?.windowId == id }) as? Window,
              let nativeWindowId = persistedNativeWindowId(window)
        else { continue }
        let pid = window.app.pid
        refs.append(PersistedWindowRef(id: id, pid: pid, windowId: nativeWindowId))
        if apps[pid] == nil {
            let launchDate = (window.app as? MacApp)?.nsApp.launchDate?.timeIntervalSince1970
            apps[pid] = PersistedApp(pid: pid, bundleId: window.app.rawAppBundleId, launchDate: launchDate)
        }
    }
    return PersistedLayout(
        bootTime: systemBootTime(),
        savedAt: .now,
        reason: reason,
        apps: apps.values.sorted { $0.pid < $1.pid },
        windows: refs,
        world: world,
    )
}

/// CGWindowID. In unit tests, the raw OpaqueWindowId plays its role
@MainActor func persistedNativeWindowId(_ window: Window) -> UInt32? {
    if let window = window as? MacWindow {
        return window.macApp.nativeWindowId(of: window.windowId)
    }
    return isUnitTest ? UInt32(truncatingIfNeeded: window.windowId.rawId) : nil
}

@MainActor func captureFrozenWorld(floatingRects: [OpaqueWindowId: Rect] = [:]) -> FrozenWorld {
    let monitors = Monitor.all
        .sorted { ($0.info.rect.topLeftX, $0.info.rect.topLeftY) < ($1.info.rect.topLeftX, $1.info.rect.topLeftY) }
        .map { FrozenMonitor($0, floatingRects: floatingRects) }
    let hidden = hiddenScratchpadWindows.map { FrozenWindow($0, floatingRects: floatingRects) }
    let minimized = macosMinimizedWindowsContainer.children.filterIsInstance(of: Window.self).map { FrozenWindow($0) }
    let windowIds = monitors.flatMap(\.workspaces).flatMap(\.allWindows) + hidden + minimized
    var world = FrozenWorld(monitors: monitors, windowIds: windowIds.map(\.id).toSet())
    world.hiddenScratchpadWindows = hidden
    world.macosMinimizedWindows = minimized
    let focus = globalFocus
    world.focusedWorkspace = focus.workspace.name
    world.focusedWindow = focus.windowOrNil?.windowId
    world.prevFocusedWorkspace = _prevFocusedWorkspaceName
    return world
}

/// kern.boottime in seconds. Window ids and pids are only meaningful within the same boot
func systemBootTime() -> Int? {
    var bootTime = timeval()
    var size = MemoryLayout<timeval>.size
    let result = unsafe sysctlbyname("kern.boottime", &bootTime, &size, nil, 0)
    return result == 0 ? Int(bootTime.tv_sec) : nil
}
