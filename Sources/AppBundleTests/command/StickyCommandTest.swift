@testable import AppBundle
import AppKit
import Common
import Testing

private let stickyRect = Rect(topLeftX: 100, topLeftY: 100, width: 640, height: 480)

@MainActor
@Suite(.serializedGlobally)
struct StickyCommandTest {
    init() {
        setUpWorkspacesForTests()
        // Commands garbage collect empty invisible workspaces. Keep them, so that the test can hold references
        config.persistentWorkspaces = ["a", "b", "c", "x", "y"]
    }

    @Test func testParse() {
        testParseSingleCommandSucc("sticky enable", StickyCmdArgs(rawArgs: [], action: .enable))
        testParseSingleCommandSucc("sticky disable", StickyCmdArgs(rawArgs: [], action: .disable))
        testParseSingleCommandSucc("sticky toggle", StickyCmdArgs(rawArgs: [], action: .toggle))
        assertNil(parseCommand("sticky --window-id 1 toggle").errorOrNil)
        assertEquals(parseCommand("sticky").errorOrNil, "ERROR: Argument '(enable|disable|toggle)' is mandatory")
        assertNotNil(parseCommand("sticky on").errorOrNil)
    }

    @Test func testStickyWindowFollowsWorkspaceSwitch() async throws {
        let (a, b) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"))
        let sticky = TestWindow.new(id: 1, parent: a.floatingWindowsContainer, rect: stickyRect)
        TestWindow.new(id: 2, parent: a.floatingWindowsContainer, rect: stickyRect) // Not sticky
        TestWindow.new(id: 3, parent: a.rootTilingContainer)
        TestWindow.new(id: 4, parent: b.rootTilingContainer)
        assertTrue(Window.get(byId: 3)!.focusWindow())
        assertEquals(await runStickyTestCmd("sticky --window-id 1 enable").exitCode.rawValue, 0)
        assertTrue(sticky.isSticky)
        assertTrue(sticky.isEffectivelySticky)

        assertEquals(await runStickyTestCmd("workspace b").exitCode.rawValue, 0)
        assertEquals(a.floatingWindows.map(\.windowId), [2])
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        assertTrue(sticky.isFloating)
        assertEquals(globalFocus.windowOrNil?.windowId, 4) // The sticky window wasn't focused, it doesn't steal the focus
        // Same position and size (the window stays on the same monitor)
        try await b.layoutWorkspace()
        assertEquals(try await sticky.getAxRect(.cancellable), stickyRect)

        // And back
        assertEquals(await runStickyTestCmd("workspace a").exitCode.rawValue, 0)
        assertEquals(a.floatingWindows.map(\.windowId), [2, 1])
        assertEquals(b.floatingWindows.map(\.windowId), [])
        assertEquals(globalFocus.windowOrNil?.windowId, 3)

        // Disabled
        assertEquals(await runStickyTestCmd("sticky --window-id 1 disable").exitCode.rawValue, 0)
        assertEquals(await runStickyTestCmd("workspace b").exitCode.rawValue, 0)
        assertEquals(a.floatingWindows.map(\.windowId), [2, 1])
        assertEquals(b.floatingWindows.map(\.windowId), [])
    }

    @Test func testFocusedStickyWindowKeepsFocus() async {
        let (a, b) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"))
        let sticky = TestWindow.new(id: 1, parent: a.floatingWindowsContainer, rect: stickyRect)
        TestWindow.new(id: 2, parent: a.rootTilingContainer)
        TestWindow.new(id: 3, parent: b.rootTilingContainer)
        assertTrue(sticky.focusWindow())
        assertEquals(await runStickyTestCmd("sticky enable").exitCode.rawValue, 0)

        // i3: the focused sticky window stays focused
        assertEquals(await runStickyTestCmd("workspace b").exitCode.rawValue, 0)
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(globalFocus.workspace, b)

        // summon-workspace
        assertEquals(await runStickyTestCmd("summon-workspace a").exitCode.rawValue, 0)
        assertEquals(a.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(globalFocus.workspace, a)

        // Focusing a window on another workspace focuses that window. The sticky window follows
        assertEquals(await runStickyTestCmd("focus --window-id 3").exitCode.rawValue, 0)
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.windowOrNil?.windowId, 3)
        assertEquals(globalFocus.workspace, b)
    }

    @Test func testStickyFlagIsInertForTilingWindows() async {
        let (a, b) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"))
        let window = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        TestWindow.new(id: 2, parent: a.rootTilingContainer)
        assertTrue(window.focusWindow())

        let result = await runStickyTestCmd("sticky toggle")
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(result.stderr, ["Window 1 is tiling. It will be sticky once it's floating (e.g. 'layout floating')"])
        assertTrue(window.isSticky)
        assertFalse(window.isEffectivelySticky)

        assertTrue(b.focusWorkspace())
        assertEquals(a.rootTilingContainer.children.count, 2) // Didn't move
        assertTrue(window.focusWindow())

        // Takes effect once floating
        assertEquals(await runStickyTestCmd("layout floating").exitCode.rawValue, 0)
        assertTrue(window.isEffectivelySticky)
        assertTrue(b.focusWorkspace())
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.windowOrNil?.windowId, 1)

        // Toggle off
        assertEquals(await runStickyTestCmd("sticky toggle").exitCode.rawValue, 0)
        assertFalse(window.isSticky)
    }

    @Test func testEnableMovesWindowToVisibleWorkspace() async {
        let (a, b) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"))
        TestWindow.new(id: 1, parent: a.floatingWindowsContainer, rect: stickyRect)
        assertTrue(b.focusWorkspace())
        // sway: the window that becomes sticky is moved to the visible workspace of its monitor
        assertEquals(await runStickyTestCmd("sticky --window-id 1 enable").exitCode.rawValue, 0)
        assertEquals(a.floatingWindows.map(\.windowId), [])
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.workspace, b)
    }

    @Test func testEmptyWorkspace() async {
        let (a, b) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"))
        TestWindow.new(id: 1, parent: a.floatingWindowsContainer, rect: stickyRect)
        assertTrue(TestWindow.new(id: 2, parent: a.rootTilingContainer).focusWindow())
        assertEquals(await runStickyTestCmd("sticky --window-id 1 enable").exitCode.rawValue, 0)
        // The sticky window is the only window of the empty workspace. HydroSpace always focuses a window if there is one
        assertEquals(await runStickyTestCmd("workspace b").exitCode.rawValue, 0)
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.workspace, b)
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
    }

    @Test func testMoveNodeToWorkspace() async {
        let (a, b) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"))
        let sticky = TestWindow.new(id: 1, parent: a.floatingWindowsContainer, rect: stickyRect)
        assertTrue(sticky.focusWindow())
        assertEquals(await runStickyTestCmd("sticky enable").exitCode.rawValue, 0)

        // sway: sticky windows can't be moved to another workspace of the same monitor
        let result = await runStickyTestCmd("move-node-to-workspace b")
        assertEquals(result.exitCode.rawValue, 2)
        assertEquals(result.stderr, ["Can't move sticky window 1 to another workspace on the same monitor. Use --focus-follows-window or 'sticky disable' first"])
        assertEquals(a.floatingWindows.map(\.windowId), [1])

        // Unless the target workspace becomes visible
        assertEquals(await runStickyTestCmd("move-node-to-workspace --focus-follows-window b").exitCode.rawValue, 0)
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(globalFocus.workspace, b)
    }

    @Test func testScratchpadWindowsAreStickyByDefault() async {
        let (a, b, c) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"), Workspace.get(byName: "c"))
        let window = TestWindow.new(id: 1, parent: a.rootTilingContainer, rect: stickyRect)
        TestWindow.new(id: 2, parent: b.rootTilingContainer)
        assertTrue(a.focusWorkspace())
        assertFalse(window.isSticky) // Not a scratchpad window yet
        assertEquals(await runStickyTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        assertTrue(window.isSticky) // Inert while hidden
        assertFalse(window.isEffectivelySticky)
        assertEquals(await runStickyTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(a.floatingWindows.map(\.windowId), [1])
        assertTrue(window.isEffectivelySticky)
        assertEquals(await runStickyTestCmd("list-windows --scratchpad --format %{window-is-sticky}").stdout, ["true"])

        // The user report: the shown scratchpad window is "pinned" when you switch workspaces (i3/sway with 'sticky enable')
        assertEquals(await runStickyTestCmd("workspace b").exitCode.rawValue, 0)
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.windowOrNil?.windowId, 1)

        // Hide it back
        assertEquals(await runStickyTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertTrue(window.isHiddenInScratchpad)
        assertEquals(globalFocus.windowOrNil?.windowId, 2)

        // Show it on another workspace, it's still sticky
        assertEquals(await runStickyTestCmd("workspace c").exitCode.rawValue, 0)
        assertEquals(await runStickyTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(c.floatingWindows.map(\.windowId), [1])
        assertEquals(await runStickyTestCmd("workspace a").exitCode.rawValue, 0)
        assertEquals(a.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.windowOrNil?.windowId, 1)

        // Leaving the scratchpad (i3 'floating toggle') drops the default
        assertEquals(await runStickyTestCmd("layout floating tiling").exitCode.rawValue, 0)
        assertFalse(window.isSticky)
    }

    @Test func testStickyDisableOverridesScratchpadDefault() async {
        let (a, b) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"))
        let window = TestWindow.new(id: 1, parent: a.rootTilingContainer, rect: stickyRect)
        assertTrue(a.focusWorkspace())
        assertEquals(await runStickyTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        // --window-id can point to a hidden scratchpad window
        assertEquals(await runStickyTestCmd("sticky --window-id 1 disable").exitCode.rawValue, 0)
        assertFalse(window.isSticky)
        assertEquals(await runStickyTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(await runStickyTestCmd("workspace b").exitCode.rawValue, 0)
        assertEquals(a.floatingWindows.map(\.windowId), [1]) // Stays

        // The flag survives hide/show
        assertEquals(await runStickyTestCmd("scratchpad-show").exitCode.rawValue, 0) // Moves the window to 'b' (i3 rule 3)
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        assertEquals(await runStickyTestCmd("scratchpad-show").exitCode.rawValue, 0) // Hide
        assertEquals(await runStickyTestCmd("scratchpad-show").exitCode.rawValue, 0) // Show
        assertFalse(window.isSticky)

        assertEquals(await runStickyTestCmd("sticky toggle").exitCode.rawValue, 0)
        assertTrue(window.isSticky)
        assertEquals(await runStickyTestCmd("workspace a").exitCode.rawValue, 0)
        assertEquals(a.floatingWindows.map(\.windowId), [1])
    }

    @Test func testScratchpadStickyConfigOff() async {
        config.scratchpad.sticky = false
        let (a, b) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"))
        let window = TestWindow.new(id: 1, parent: a.rootTilingContainer, rect: stickyRect)
        assertTrue(a.focusWorkspace())
        assertEquals(await runStickyTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        assertEquals(await runStickyTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertFalse(window.isSticky)
        assertEquals(await runStickyTestCmd("workspace b").exitCode.rawValue, 0)
        assertEquals(a.floatingWindows.map(\.windowId), [1]) // The old behavior: the window stays
        assertEquals(b.floatingWindows.map(\.windowId), [])
        // 'sticky enable' still works
        assertEquals(await runStickyTestCmd("sticky --window-id 1 enable").exitCode.rawValue, 0)
        assertEquals(b.floatingWindows.map(\.windowId), [1])
    }

    @Test func testMultipleMonitors() async throws {
        testMonitorInfos = [stickyTestMonitor1, stickyTestMonitor2]
        gcMonitors()
        let (a, b) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"))
        let (x, y) = (Workspace.get(byName: "x"), Workspace.get(byName: "y"))
        for workspace in [x, y] {
            check(stickyTestMonitor2.bindWorkspace(workspace))
        }
        check(stickyTestMonitor2.setVisibleWorkspace(x))
        assertTrue(a.focusWorkspace())
        assertEquals(stickyTestMonitor1.visibleWorkspace, a)
        assertEquals(stickyTestMonitor2.visibleWorkspace, x)

        let stickyA = TestWindow.new(id: 1, parent: a.floatingWindowsContainer, rect: stickyRect)
        let stickyRectX = Rect(topLeftX: 2000, topLeftY: 100, width: 640, height: 480)
        let stickyX = TestWindow.new(id: 2, parent: x.floatingWindowsContainer, rect: stickyRectX)
        TestWindow.new(id: 3, parent: y.rootTilingContainer)
        for window in [stickyA, stickyX] {
            window.stickyOverride = true
        }
        assertTrue(stickyA.focusWindow())

        // Monitor 2 switches the workspace. The sticky window of monitor 1 doesn't jump
        assertEquals(await runStickyTestCmd("workspace y").exitCode.rawValue, 0)
        assertEquals(stickyTestMonitor2.visibleWorkspace, y)
        assertEquals(stickyTestMonitor1.visibleWorkspace, a)
        assertEquals(a.floatingWindows.map(\.windowId), [1])
        assertEquals(y.floatingWindows.map(\.windowId), [2])
        assertEquals(globalFocus.windowOrNil?.windowId, 3) // stickyA is on another monitor, it doesn't keep the focus
        try await y.layoutWorkspace()
        assertEquals(try await stickyX.getAxRect(.cancellable), stickyRectX)

        // Monitor 1 switches the workspace
        assertEquals(await runStickyTestCmd("workspace b").exitCode.rawValue, 0)
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        assertEquals(y.floatingWindows.map(\.windowId), [2])

        // The window can be moved to another monitor, it's sticky there
        assertEquals(await runStickyTestCmd("move-node-to-workspace --window-id 1 y").exitCode.rawValue, 0)
        assertEquals(y.floatingWindows.map(\.windowId), [2, 1])
        assertEquals(await runStickyTestCmd("workspace x").exitCode.rawValue, 0)
        assertEquals(x.floatingWindows.map(\.windowId), [2, 1])

        // move-workspace-to-monitor: the moved workspace becomes visible on the target monitor,
        // and takes the sticky windows of the previously visible workspace of the target monitor
        TestWindow.new(id: 4, parent: b.floatingWindowsContainer, rect: stickyRect).stickyOverride = true
        assertTrue(b.focusWorkspace())
        assertEquals(await runStickyTestCmd("move-workspace-to-monitor next").exitCode.rawValue, 0)
        assertEquals(stickyTestMonitor2.visibleWorkspace, b)
        assertEquals(b.floatingWindows.map(\.windowId), [4, 2, 1])
        assertEquals(x.floatingWindows.map(\.windowId), [])
    }

    @Test func testDecorationsFollow() async throws {
        config.decorations.enabled = true
        config.decorations.floatingBorders = true
        let (a, b) = (Workspace.get(byName: "a"), Workspace.get(byName: "b"))
        TestWindow.new(id: 1, parent: a.floatingWindowsContainer, rect: stickyRect).stickyOverride = true
        assertTrue(TestWindow.new(id: 2, parent: b.rootTilingContainer, rect: stickyRect).focusWindow())
        try await b.layoutWorkspace()
        func model() -> DecorationsModel {
            buildDecorationsModel(config.decorations, visibleWorkspaces: [globalFocus.workspace], focusedNode: focusedNode) { _ in nil }
        }
        assertEquals(model().floatingBorders.map(\.windowId), []) // 'a' isn't visible, the sticky window is on 'a'

        assertTrue(a.focusWorkspace())
        assertTrue(b.focusWorkspace())
        assertEquals(b.floatingWindows.map(\.windowId), [1])
        try await b.layoutWorkspace()
        assertEquals(model().floatingBorders.map(\.windowId), [1])
        assertEquals(model().floatingBorders.first?.inner, stickyRect)
    }

    @Test func testFocusParent() async {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TilingContainer(parent: $0, adaptiveWeight: 1, .v, .tiles, index: INDEX_BIND_LAST).apply {
                TestWindow.new(id: 1, parent: $0)
                TestWindow.new(id: 2, parent: $0)
            }
            TestWindow.new(id: 3, parent: $0)
        }
        assertTrue(Window.get(byId: 1)!.focusWindow())
        assertEquals(await runStickyTestCmd("focus parent").exitCode.rawValue, 0)
        let result = await runStickyTestCmd("sticky enable")
        assertEquals(result.exitCode.rawValue, 2)
        assertEquals(result.stderr, ["Containers can't be sticky. Use 'focus child' to select a window"])
    }

    @Test func testFormat() async {
        let workspace = Workspace.get(byName: "a")
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        assertEquals(await runStickyTestCmd("sticky --window-id 1 enable").exitCode.rawValue, 0)
        assertEquals(
            await runStickyTestCmd("list-windows --all --format '%{window-id} %{window-is-sticky}'").stdout.sorted(),
            ["1 true", "2 false"],
        )
    }

    @Test func testConfig() {
        assertEquals(defaultConfig.scratchpad.sticky, true)
        let result = parseConfig("scratchpad.sticky = false")
        assertEquals(result.strErrors, [])
        assertEquals(result.config.scratchpad.sticky, false)
    }
}

private struct StickyTestMonitorInfo: MonitorInfo {
    let monitorAppKitNsScreenScreensId: Int
    let name: String
    var displayId: UInt32? { UInt32(monitorAppKitNsScreenScreensId) }
    let rect: Rect
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
    var isMain: Bool { monitorAppKitNsScreenScreensId == 1 }
}

private let stickyTestMonitor1 = StickyTestMonitorInfo(
    monitorAppKitNsScreenScreensId: 1,
    name: "Monitor 1",
    rect: Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080),
)
private let stickyTestMonitor2 = StickyTestMonitorInfo(
    monitorAppKitNsScreenScreensId: 2,
    name: "Monitor 2",
    rect: Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080),
)

private func runStickyTestCmd(_ command: String) async -> CmdResult {
    await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
}
