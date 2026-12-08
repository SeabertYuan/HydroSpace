@testable import AppBundle
import AppKit
import Common
import Foundation
import Testing

// HydroSpace: persist-layout. See dev-docs/hydrospace-persist-layout.md

@MainActor
@Suite(.serializedGlobally)
struct PersistLayoutTest {
    init() { setUpWorkspacesForTests() }

    @Test func testNestedTilingTree() async throws {
        var workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer, adaptiveWeight: 2)
        let accordion = TilingContainer(parent: workspace.rootTilingContainer, adaptiveWeight: 3, .v, .accordion, index: INDEX_BIND_LAST)
        TestWindow.new(id: 2, parent: accordion, adaptiveWeight: 5)
        TestWindow.new(id: 3, parent: accordion, adaptiveWeight: 7)
        let expected: LayoutDescription = .workspace([.h_tiles([.window(1), .v_accordion([.window(2), .window(3)])])])
        assertEquals(workspace.layoutDescription, expected)

        assertTrue(try await simulateRestart()) // smartLayoutAtStartup is skipped
        workspace = Workspace.get(byName: name) // The workspace object is re-created by the restart

        assertEquals(workspace.layoutDescription, expected)
        let root = workspace.rootTilingContainer
        assertEquals(root.children.map { $0.getWeight(.h) }, [2, 3])
        assertEquals((root.children[1] as! TilingContainer).children.map { $0.getWeight(.v) }, [5, 7])
    }

    @Test func testMissingWindowsArePruned() async throws {
        var workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let v1 = TilingContainer.newVTiles(parent: workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        TestWindow.new(id: 2, parent: v1)
        TestWindow.new(id: 3, parent: v1)
        let v2 = TilingContainer.newVTiles(parent: workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        TestWindow.new(id: 4, parent: v2)
        TestWindow.new(id: 5, parent: workspace.rootTilingContainer)

        // 2 and 4 were closed during the restart. 6 is a new window
        try await simulateRestart(closedWindows: [2, 4], newWindows: [6])
        workspace = Workspace.get(byName: name) // The workspace object is re-created by the restart

        // Unlike restoreTreeRecursive, the restore doesn't stop at the first missing window.
        // Empty containers aren't created. New windows are appended
        assertEquals(workspace.layoutDescription, .workspace([.h_tiles([.window(1), .v_tiles([.window(3)]), .window(5), .window(6)])]))
    }

    @Test func testSmartLayoutAtStartupIsSkippedOnlyIfFocusedWorkspaceIsRestored() async throws {
        let workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: Workspace.get(byName: "other").rootTilingContainer)
        assertFalse(try await simulateRestart(closedWindows: [1]))
    }

    @Test func testFloatingWindows() async throws {
        var workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let floatingRect = Rect(topLeftX: 192, topLeftY: 108, width: 400, height: 300)
        let floating = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer, rect: floatingRect)
        floating.lastFloatingSize = CGSize(width: 640, height: 480)

        // On termination, the termination handler moves the window. The rect before the move is saved
        try await simulateRestart(floatingRects: [2: floatingRect], movedRects: [2: Rect(topLeftX: 0, topLeftY: 0, width: 10, height: 10)])
        workspace = Workspace.get(byName: name) // The workspace object is re-created by the restart

        assertEquals(workspace.layoutDescription, .workspace([.h_tiles([.window(1)]), .floatingWindowsContainer([.window(2)])]))
        let restored = Window.get(byId: 2)!
        assertEquals(try await restored.getAxRect(.nonCancellable), floatingRect)
        assertEquals(restored.lastFloatingSize, CGSize(width: 640, height: 480))
    }

    @Test func testWindowFlags() async throws {
        var workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        let fullscreen = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        fullscreen.isFullscreen = true
        fullscreen.noOuterGapsInFullscreen = true
        let sticky = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer)
        sticky.stickyOverride = true
        let notSticky = TestWindow.new(id: 3, parent: workspace.floatingWindowsContainer)
        notSticky.stickyOverride = false
        notSticky.scratchpadState = .changed
        let nativeFullscreen = TestWindow.new(id: 4, parent: workspace.macOsNativeFullscreenWindowsContainer)
        nativeFullscreen.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)

        try await simulateRestart()
        workspace = Workspace.get(byName: name) // The workspace object is re-created by the restart

        let (w1, w2, w3, w4) = (Window.get(byId: 1)!, Window.get(byId: 2)!, Window.get(byId: 3)!, Window.get(byId: 4)!)
        assertTrue(w1.isFullscreen)
        assertTrue(w1.noOuterGapsInFullscreen)
        assertEquals(w2.stickyOverride, true)
        assertEquals(w3.stickyOverride, false)
        assertEquals(w3.scratchpadState, .changed)
        assertNil(w1.scratchpadState)
        assertNil(w1.stickyOverride)
        assertTrue(w4.parent === workspace.macOsNativeFullscreenWindowsContainer)
        assertEquals(w4.layoutReason, .macos(prevParentKind: .floatingWindowsContainer))
    }

    @Test func testScratchpad() async throws {
        var workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        for id: OpaqueWindowId in [2, 3, 4] {
            let window = TestWindow.new(id: id, parent: workspace.rootTilingContainer, rect: Rect(topLeftX: 100, topLeftY: 100, width: 640, height: 480))
            assertTrue(window.focusWindow())
            assertEquals(await runCmd("move-node-to-scratchpad").exitCode.rawValue, 0)
        }
        assertEquals(await runCmd("scratchpad-show --window-id 3").exitCode.rawValue, 0) // Shown
        let shown = Window.get(byId: 3)!
        assertTrue(shown.isShownScratchpadWindow)
        assertEquals(scratchpadWindowsContainer.layoutDescription, .scratchpad([.window(2), .window(4)]))

        try await simulateRestart()
        workspace = Workspace.get(byName: name) // The workspace object is re-created by the restart

        assertEquals(scratchpadWindowsContainer.layoutDescription, .scratchpad([.window(2), .window(4)]))
        assertEquals(Window.get(byId: 2)!.scratchpadState, .fresh)
        assertTrue(Window.get(byId: 2)!.isHiddenInScratchpad)
        let restoredShown = Window.get(byId: 3)!
        assertTrue(restoredShown.isShownScratchpadWindow)
        assertTrue(restoredShown.parent === workspace.floatingWindowsContainer)
        assertEquals(workspace.layoutDescription, .workspace([.h_tiles([.window(1)]), .floatingWindowsContainer([.window(3)])]))
    }

    @Test func testMacosMinimized() async throws {
        var workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let minimized = TestWindow.new(id: 2, parent: macosMinimizedWindowsContainer)
        minimized.layoutReason = .macos(prevParentKind: .tilingContainer)

        try await simulateRestart()
        workspace = Workspace.get(byName: name) // The workspace object is re-created by the restart

        let restored = macosMinimizedWindowsContainer.children.singleOrNil() as? Window
        defer { restored?.unbindFromParent() }
        assertEquals(restored?.windowId, 2)
        assertEquals(restored?.layoutReason, .macos(prevParentKind: .tilingContainer))
    }

    @Test func testMultiMonitorVisibleWorkspacesFocusAndMru() async throws {
        testMonitorInfos = [persistTestMonitor1, persistTestMonitor2]
        gcMonitors()
        var (a, b, x, y) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"), Workspace.get(byName: "x"), Workspace.get(byName: "y"))
        for workspace in [x, y] { check(persistTestMonitor2.bindWorkspace(workspace)) }
        TestWindow.new(id: 1, parent: a.rootTilingContainer)
        TestWindow.new(id: 2, parent: b.rootTilingContainer)
        TestWindow.new(id: 3, parent: x.rootTilingContainer)
        let w4 = TestWindow.new(id: 4, parent: y.rootTilingContainer)
        let w5 = TestWindow.new(id: 5, parent: y.rootTilingContainer)
        let w6 = TestWindow.new(id: 6, parent: y.rootTilingContainer)
        assertTrue(a.focusWorkspace())
        assertTrue(w4.focusWindow())
        assertTrue(w6.focusWindow())
        assertTrue(w5.focusWindow()) // MRU of y: 5, 6, 4
        assertTrue(b.focusWorkspace())
        assertTrue(Window.get(byId: 2)!.focusWindow())
        assertEquals(persistTestMonitor1.visibleWorkspace, b)
        assertEquals(persistTestMonitor2.visibleWorkspace, y)
        _prevFocusedWorkspaceName = "y" // Normally set by the refresh session

        try await simulateRestart()
        (a, b, x, y) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"), Workspace.get(byName: "x"), Workspace.get(byName: "y"))

        assertEquals(persistTestMonitor1.visibleWorkspace, b)
        assertEquals(persistTestMonitor2.visibleWorkspace, y)
        assertEquals(x.workspaceMonitorInfo.rect.topLeftCorner, persistTestMonitor2.rect.topLeftCorner)
        assertEquals(a.workspaceMonitorInfo.rect.topLeftCorner, persistTestMonitor1.rect.topLeftCorner)
        assertEquals(globalFocus.workspace, b)
        assertEquals(globalFocus.windowOrNil?.windowId, 2)
        assertEquals(prevFocusedWorkspace, y)
        assertEquals(y.mostRecentWindowRecursive?.windowId, 5)
        Window.get(byId: 5)!.unbindFromParent()
        assertEquals(y.mostRecentWindowRecursive?.windowId, 6)
    }

    @Test func testMissingMonitor() async throws {
        testMonitorInfos = [persistTestMonitor1, persistTestMonitor2]
        gcMonitors()
        var (a, x) = (Workspace.get(byName: "a"), Workspace.get(byName: "x"))
        check(persistTestMonitor2.setVisibleWorkspace(x))
        TestWindow.new(id: 1, parent: a.rootTilingContainer)
        TestWindow.new(id: 2, parent: x.rootTilingContainer)
        let floatingRect = Rect(topLeftX: 1920 + 960, topLeftY: 540, width: 400, height: 300)
        TestWindow.new(id: 3, parent: x.floatingWindowsContainer, rect: floatingRect)
        assertTrue(a.focusWorkspace())

        // Monitor 2 is unplugged during the restart
        try await simulateRestart(floatingRects: [3: floatingRect], monitorsAfterRestart: [persistTestMonitor1])
        (a, x) = (Workspace.get(byName: "a"), Workspace.get(byName: "x"))

        // The workspaces of the missing monitor go to the main monitor
        assertEquals(x.workspaceMonitorInfo.rect.topLeftCorner, persistTestMonitor1.rect.topLeftCorner)
        assertEquals(x.layoutDescription, .workspace([.h_tiles([.window(2)]), .floatingWindowsContainer([.window(3)])]))
        assertEquals(persistTestMonitor1.visibleWorkspace, a)
        assertEquals(globalFocus.workspace, a)
        assertEquals(Window.get(byId: 3)?.nodeWorkspace, x)
    }

    @Test func testMonitorMatchingPrefersDisplayId() {
        let frozen1 = FrozenMonitor(visibleWorkspace: "1", topLeftCorner: Point(x: 0, y: 0), workspaces: [], displayId: 2, name: nil)
        let frozen2 = FrozenMonitor(visibleWorkspace: "2", topLeftCorner: Point(x: 1920, y: 0), workspaces: [], displayId: 1, name: nil)
        // The displays were swapped: display 1 is now on the right
        let matches = matchFrozenMonitors([frozen1, frozen2], [persistTestMonitor1, persistTestMonitor2])
        assertEquals(matches.map { "\($0.0.visibleWorkspace)->\($0.1.displayId!)" }.sorted(), ["1->2", "2->1"])

        let noIds = FrozenMonitor(visibleWorkspace: "3", topLeftCorner: Point(x: 1920, y: 0), workspaces: [], displayId: nil, name: nil)
        assertEquals(matchFrozenMonitors([noIds], [persistTestMonitor1, persistTestMonitor2]).map(\.1.displayId), [2])
    }

    @Test func testRestoredWindowIsPlacedOnce() async throws {
        let workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let layout = capturePersistedLayout(reason: "test")
        let restore = try parse(try encodePersistedLayout(layout)).get()
        // MacWindow.getOrRegister skips on-window-detected callbacks and closedWindowsCache iff there is a placement
        assertNotNil(restore.placement(pid: TestApp.shared.pid, nativeWindowId: 1))
        assertNil(restore.placement(pid: TestApp.shared.pid, nativeWindowId: 2))
        assertNil(restore.placement(pid: 42, nativeWindowId: 1))
        assertNil(restore.placement(pid: TestApp.shared.pid, nativeWindowId: nil))
        assertTrue(restore.restore(Window.get(byId: 1)!))
        // The native window id can be reused by a new window later. It isn't a restored window
        assertNil(restore.placement(pid: TestApp.shared.pid, nativeWindowId: 1))
    }

    @Test func testRejectedFiles() throws {
        let workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let layout = capturePersistedLayout(reason: "test")
        let data = try encodePersistedLayout(layout)

        assertEquals(parse(data, bootTime: (layout.bootTime ?? 0) + 1).failureOrNil, "it was saved before the last reboot")
        assertEquals(parse(data, isAppAlive: { _ in false }).failureOrNil, "none of its windows are open")
        assertEquals(parse(Data("{".utf8)).failureOrNil, "corrupt file: not a JSON object")
        assertEquals(parse(Data(#"{"version": 2}"#.utf8)).failureOrNil, "unsupported version 2 (supported: 1)")
        assertEquals(parse(Data(#"{"foo": 1}"#.utf8)).failureOrNil, "unsupported version nil (supported: 1)")
        assertTrue(parse(Data(#"{"version": 1}"#.utf8)).failureOrNil?.hasPrefix("corrupt file: ") == true)
        assertNotNil(parse(data).successOrNil)
    }

    @Test func testPartiallyAliveApps() throws {
        let workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        var layout = capturePersistedLayout(reason: "test")
        layout.apps.append(PersistedApp(pid: 42, bundleId: "com.example.dead", launchDate: 1))
        layout.windows.append(PersistedWindowRef(id: 1, pid: 42, windowId: 7))
        let restore = try parse(try encodePersistedLayout(layout), isAppAlive: { $0.pid != 42 }).get()
        assertNotNil(restore.placement(pid: TestApp.shared.pid, nativeWindowId: 1))
        assertNil(restore.placement(pid: 42, nativeWindowId: 7))
    }

    @Test func testSameProcess() {
        let launchDate = Date(timeIntervalSince1970: 1_000_000)
        let app = PersistedApp(pid: 42, bundleId: "com.example", launchDate: launchDate.timeIntervalSince1970)
        assertTrue(app.isSameProcess(bundleId: "com.example", launchDate: launchDate))
        // The pid was reused by another app
        assertFalse(app.isSameProcess(bundleId: "com.example.other", launchDate: launchDate))
        // The app was relaunched and got the same pid
        assertFalse(app.isSameProcess(bundleId: "com.example", launchDate: launchDate.addingTimeInterval(5)))
        assertFalse(app.isSameProcess(bundleId: "com.example", launchDate: nil))
    }

    @Test func testJsonRoundTrip() throws {
        let workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        let accordion = TilingContainer(parent: workspace.rootTilingContainer, adaptiveWeight: 1, .v, .accordion, index: INDEX_BIND_LAST)
        let w1 = TestWindow.new(id: 1, parent: accordion)
        w1.isFullscreen = true
        w1.lastFloatingSize = CGSize(width: 10, height: 20)
        let w2 = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer)
        w2.stickyOverride = false
        w2.scratchpadState = .fresh
        let w3 = TestWindow.new(id: 3, parent: workspace.macOsNativeHiddenAppsWindowsContainer)
        w3.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
        let layout = capturePersistedLayout(reason: "test", floatingRects: [2: Rect(topLeftX: 96, topLeftY: 54, width: 100, height: 100)])
        assertEquals(layout.world.monitors.first?.workspaces.first { $0.name == name }?.floatingWindows.first?.floatingGeometry, FrozenFloatingGeometry(x: 0.05, y: 0.05, size: CGSize(width: 100, height: 100)))

        let decoded = try parse(try encodePersistedLayout(layout)).get().layout
        assertEquals(decoded.content, layout.content)
        assertEquals(decoded.bootTime, layout.bootTime)
        assertEquals(decoded.reason, "test")
    }

    @Test func testSaveSkipsUnchangedLayout() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        persistedLayoutDirForTests = dir
        let workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

        assertFalse(saveLayout(reason: "periodic")) // Saving is enabled once the startup restore is done
        enableLayoutSaving()
        assertTrue(saveLayout(reason: "periodic"))
        assertFalse(saveLayout(reason: "periodic")) // Unchanged
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        assertTrue(saveLayout(reason: "periodic"))

        saveLayoutOnTermination(floatingRects: [:]) // Waits for the writes
        let url = try #require(persistedLayoutUrl)
        let saved = try parse(Data(contentsOf: url)).get().layout
        assertEquals(saved.world.monitors.first?.workspaces.first { $0.name == name }?.rootTilingNode.allWindows.map(\.id), [1, 2])
        resetLayoutSavingForTests()
    }

    @Test func testDisabled() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        persistedLayoutDirForTests = dir
        let workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let url = try #require(persistedLayoutUrl)
        try encodePersistedLayout(capturePersistedLayout(reason: "test")).write(to: url)

        config.persistLayout = false
        enableLayoutSaving()
        assertFalse(saveLayout(reason: "periodic"))
        // An existing file is neither restored nor deleted
        assertNil(loadPersistedLayoutForRestore())
        assertTrue(FileManager.default.fileExists(atPath: url.path))
        resetLayoutSavingForTests()
    }

    @Test func testLoadConsumesTheFile() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        persistedLayoutDirForTests = dir
        let url = try #require(persistedLayoutUrl)
        try Data("garbage".utf8).write(to: url)

        assertNil(loadPersistedLayoutForRestore()) // Corrupt files don't crash
        // The file is renamed before it's restored, so that a crash during the restore doesn't cause a crash loop
        assertFalse(FileManager.default.fileExists(atPath: url.path))
        assertTrue(FileManager.default.fileExists(atPath: restoringLayoutUrl(url).path))
    }

    @Test func testConfig() {
        assertEquals(defaultConfig.persistLayout, true)
        let result = parseConfig("persist-layout = false")
        assertEquals(result.strErrors, [])
        assertEquals(result.config.persistLayout, false)
        assertEquals(parseConfig("persist-layout = 'no'").strErrors.count, 1)
    }
}

/// Saves the layout, "restarts" HydroSpace (the tree is cleared, windows are detected again) and restores the layout
/// - Returns: the result of ``finishStartupLayoutRestore()``
@MainActor
@discardableResult
private func simulateRestart(
    floatingRects: [OpaqueWindowId: Rect] = [:],
    movedRects: [OpaqueWindowId: Rect] = [:],
    closedWindows: Set<OpaqueWindowId> = [],
    newWindows: [OpaqueWindowId] = [],
    monitorsAfterRestart: [MonitorInfo]? = nil,
) async throws -> Bool {
    let layout = capturePersistedLayout(reason: "termination", floatingRects: floatingRects)
    let data = try encodePersistedLayout(layout)
    var rects: [OpaqueWindowId: Rect] = [:]
    for window in TestApp.shared.windows {
        let rect = try await window.getAxRect(.nonCancellable)
        rects[window.windowId] = movedRects[window.windowId] ?? rect
    }
    let monitors = monitorsAfterRestart ?? testMonitorInfos
    let minimized = macosMinimizedWindowsContainer.children
    minimized.forEach { $0.unbindFromParent() }

    setUpWorkspacesForTests()
    testMonitorInfos = monitors
    gcMonitors()
    let restore = try parse(data).get()
    pendingLayoutRestore = restore
    restorePersistedVisibleWorkspaces()
    // The startup detection: windows that aren't in the file go to the visible workspace of the focused monitor
    let ids = layout.windows.map(\.id).filter { !closedWindows.contains($0) } + newWindows
    for id in ids {
        let window = TestWindow.new(id: id, parent: globalFocus.workspace.rootTilingContainer, rect: rects[id])
        restore.restore(window)
    }
    return finishStartupLayoutRestore()
}

@MainActor
private func parse(
    _ data: Data,
    bootTime: Int? = systemBootTime(),
    isAppAlive: (PersistedApp) -> Bool = { _ in true },
) -> Result<PendingLayoutRestore, String> {
    parsePersistedLayoutForRestore(data, bootTime: bootTime, isAppAlive: isAppAlive)
}

private func temporaryDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(component: "hydrospace-persist-layout-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func runCmd(_ command: String) async -> CmdResult {
    await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
}

extension Result {
    fileprivate var failureOrNil: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }

    fileprivate var successOrNil: Success? {
        if case .success(let success) = self { return success }
        return nil
    }
}

private struct PersistTestMonitorInfo: MonitorInfo {
    let monitorAppKitNsScreenScreensId: Int
    let name: String
    var displayId: UInt32? { UInt32(monitorAppKitNsScreenScreensId) }
    let rect: Rect
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
    var isMain: Bool { monitorAppKitNsScreenScreensId == 1 }
}

private let persistTestMonitor1 = PersistTestMonitorInfo(
    monitorAppKitNsScreenScreensId: 1,
    name: "Monitor 1",
    rect: Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080),
)
private let persistTestMonitor2 = PersistTestMonitorInfo(
    monitorAppKitNsScreenScreensId: 2,
    name: "Monitor 2",
    rect: Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080),
)
