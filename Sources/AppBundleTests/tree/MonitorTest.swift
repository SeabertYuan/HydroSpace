@testable import AppBundle
import AppKit
import Common
import Testing

struct TestMonitorInfo: MonitorInfo {
    let monitorAppKitNsScreenScreensId: Int = 1
    let name: String
    let displayId: UInt32?
    let rect: Rect
    let visibleRect: Rect
    var isMain: Bool { rect.topLeftCorner == Point(x: 0, y: 0) }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }

    init(_ name: String, id: UInt32?, _ rect: Rect, menuBarHeight: CGFloat = 0) {
        self.name = name
        self.displayId = id
        self.rect = rect
        self.visibleRect = Rect(topLeftX: rect.topLeftX, topLeftY: rect.topLeftY + menuBarHeight, width: rect.width, height: rect.height - menuBarHeight)
    }
}

private func builtIn(x: CGFloat = 0, y: CGFloat = 0) -> TestMonitorInfo {
    TestMonitorInfo("Built-in Retina Display", id: 1, Rect(topLeftX: x, topLeftY: y, width: 1728, height: 1117), menuBarHeight: 33)
}
private func studio(x: CGFloat = 0, y: CGFloat = 0) -> TestMonitorInfo {
    TestMonitorInfo("Studio Display", id: 2, Rect(topLeftX: x, topLeftY: y, width: 2560, height: 1440), menuBarHeight: 30)
}

/// The built-in display is the only display
private let laptop = builtIn()
/// The external display is the only display (clamshell mode)
private let clamshell = studio()
/// The external display is on the right. The built-in display is the main one
private let deskBuiltIn = builtIn()
private let deskStudio = studio(x: 1728, y: -323)
/// The external display is the main one. The built-in display is on the right
private let deskMainStudio = studio()
private let deskSideBuiltIn = builtIn(x: 2560, y: 300)

@MainActor
@Suite(.serializedGlobally)
struct MonitorTest {
    init() { setUpWorkspacesForTests() }

    /// Simulates a monitor configuration change, as observed by the next refresh session
    private func changeMonitors(_ monitors: [MonitorInfo]) {
        testMonitorInfos = monitors
        gcMonitors()
    }

    /// layoutWorkspace subtracts 1 pixel from the height
    private func fullRect(_ monitor: MonitorInfo) -> Rect {
        let it = monitor.visibleRect
        return Rect(topLeftX: it.topLeftX, topLeftY: it.topLeftY, width: it.width, height: it.height - 1)
    }

    private func workspaceWithWindow(_ name: String, windowId: OpaqueWindowId, on monitor: MonitorInfo) -> (Workspace, TestWindow) {
        let workspace = Workspace.get(byName: name)
        check(monitor.bindWorkspace(workspace))
        return (workspace, TestWindow.new(id: windowId, parent: workspace.rootTilingContainer))
    }

    @Test func testSmallerDisplayIsReplacedByBiggerDisplayAtTheSameOrigin() async throws {
        changeMonitors([laptop])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(laptop))

        // Both displays have the top-left corner at (0, 0), and the number of monitors stays the same
        changeMonitors([clamshell])
        assertEquals(workspace.workspaceMonitorInfo.rect, clamshell.rect)
        assertEquals(workspace.workspaceMonitorInfo.visibleRect, clamshell.visibleRect)
        assertEquals(workspace.workspaceMonitorInfo.name, clamshell.name)
        assertEquals(window.nodeMonitorInfo?.rect, clamshell.rect) // hideInCorner uses it
        #expect(workspace.isVisible)
        #expect(mainMonitorInfo.visibleWorkspace === workspace)
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(clamshell))

        // And back
        changeMonitors([laptop])
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(laptop))
    }

    @Test func testDecorationsFollowTheMonitorChange() async throws {
        config.decorations.enabled = true
        config.decorations.titleBar = .normal
        changeMonitors([laptop])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

        changeMonitors([clamshell])
        try await workspace.layoutWorkspace()
        let model = buildDecorationsModel(config.decorations, visibleWorkspaces: [workspace], focusedNode: decorationsFocusedNode()) { _ in nil }
        assertEquals(model.workspaces.map(\.monitorRect), [clamshell.rect])
        assertEquals(model.workspaces.flatMap(\.titles).map(\.rect.width), [clamshell.width])
    }

    @Test func testVisibleRectChangeOfTheSameDisplay() async throws { // E.g. the Dock is shown/hidden, or the menu bar auto-hides
        let noMenuBar = TestMonitorInfo(laptop.name, id: laptop.displayId, laptop.rect)
        changeMonitors([laptop])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

        changeMonitors([noMenuBar])
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(noMenuBar))
    }

    @Test func testExternalDisplayIsPluggedIn() async throws {
        changeMonitors([laptop])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

        changeMonitors([deskBuiltIn, deskStudio])
        assertEquals(Monitor.all.count, 2)
        assertEquals(workspace.workspaceMonitorInfo.rect, deskBuiltIn.rect)
        #expect(workspace.isVisible)
        assertEquals(globalFocus.workspace, workspace)
        let stub = deskStudio.visibleWorkspace
        #expect(stub != workspace)
        assertEquals(stub.workspaceMonitorInfo.rect, deskStudio.rect)
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(deskBuiltIn))
    }

    @Test func testExternalDisplayIsPluggedInAndBecomesTheMainDisplay() async throws {
        changeMonitors([laptop])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

        // The external display takes (0, 0) over. The workspace stays on the same physical display
        changeMonitors([deskMainStudio, deskSideBuiltIn])
        assertEquals(workspace.workspaceMonitorInfo.rect, deskSideBuiltIn.rect)
        #expect(workspace.isVisible)
        #expect(deskMainStudio.visibleWorkspace != workspace)
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(deskSideBuiltIn))
    }

    @Test func testExternalDisplayIsUnplugged() async throws {
        changeMonitors([deskBuiltIn, deskStudio])
        let (a, _) = workspaceWithWindow("a", windowId: 1, on: deskBuiltIn)
        let (b, windowB) = workspaceWithWindow("b", windowId: 2, on: deskStudio)
        let (c, windowC) = workspaceWithWindow("c", windowId: 3, on: deskStudio)
        check(a.focusWorkspace())
        check(b.focusWorkspace())
        #expect(a.isVisible && b.isVisible && !c.isVisible)

        changeMonitors([laptop])
        assertEquals(Monitor.all.count, 1)
        for workspace in [a, b, c] {
            assertEquals(workspace.workspaceMonitorInfo.rect, laptop.rect)
        }
        // Like in i3, the focused workspace stays focused, and it's shown on the remaining display
        assertEquals(globalFocus.workspace, b)
        #expect(b.isVisible)
        #expect(!a.isVisible)
        #expect(!c.isVisible)
        assertEquals(windowC.nodeMonitorInfo?.rect, laptop.rect) // Hidden in the corner of the remaining display
        try await b.layoutWorkspace()
        assertEquals(try await windowB.getAxRect(.nonCancellable), fullRect(laptop))

        check(c.focusWorkspace())
        try await c.layoutWorkspace()
        assertEquals(try await windowC.getAxRect(.nonCancellable), fullRect(laptop))
    }

    @Test func testMainExternalDisplayIsUnplugged() async throws {
        changeMonitors([deskMainStudio, deskSideBuiltIn])
        let (a, _) = workspaceWithWindow("a", windowId: 1, on: deskSideBuiltIn)
        let (b, windowB) = workspaceWithWindow("b", windowId: 2, on: deskMainStudio)
        check(a.focusWorkspace())
        check(b.focusWorkspace())
        let builtInMonitor = a.parent?.parent

        // The built-in display becomes the main one at (0, 0)
        changeMonitors([laptop])
        #expect(a.parent?.parent === builtInMonitor)
        assertEquals(globalFocus.workspace, b)
        #expect(b.isVisible)
        #expect(!a.isVisible)
        try await b.layoutWorkspace()
        assertEquals(try await windowB.getAxRect(.nonCancellable), fullRect(laptop))
    }

    @Test func testExternalDisplayBecomesTheOnlyDisplay() async throws { // E.g. closing the lid of the laptop (clamshell mode)
        changeMonitors([deskBuiltIn, deskStudio])
        let (workspace, window) = workspaceWithWindow(name, windowId: 1, on: deskStudio)
        check(workspace.focusWorkspace())

        changeMonitors([clamshell])
        assertEquals(Monitor.all.count, 1)
        assertEquals(workspace.workspaceMonitorInfo.rect, clamshell.rect)
        #expect(workspace.isVisible)
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(clamshell))

        // Open the lid again
        changeMonitors([deskBuiltIn, deskStudio])
        assertEquals(workspace.workspaceMonitorInfo.rect, deskStudio.rect)
        #expect(workspace.isVisible)
    }

    @Test func testDisplaysSwapPositions() {
        let left = TestMonitorInfo("A", id: 1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        let right = TestMonitorInfo("B", id: 2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080))
        changeMonitors([left, right])
        let (a, _) = workspaceWithWindow("a", windowId: 1, on: left)
        let (b, _) = workspaceWithWindow("b", windowId: 2, on: right)

        // Workspaces follow the physical displays
        let swappedLeft = TestMonitorInfo("B", id: 2, left.rect)
        let swappedRight = TestMonitorInfo("A", id: 1, right.rect)
        changeMonitors([swappedLeft, swappedRight])
        assertEquals(a.workspaceMonitorInfo.name, "A")
        assertEquals(a.workspaceMonitorInfo.rect, right.rect)
        assertEquals(b.workspaceMonitorInfo.name, "B")
        assertEquals(b.workspaceMonitorInfo.rect, left.rect)
    }

    @Test func testOffScreenFloatingWindowIsMovedOnScreenAfterMonitorChange() async throws {
        changeMonitors([clamshell])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        let floating = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: Rect(topLeftX: 2000, topLeftY: 1000, width: 400, height: 300))

        changeMonitors([laptop])
        try await workspace.layoutWorkspace()
        assertEquals(
            try await floating.getAxRect(.nonCancellable),
            Rect(topLeftX: laptop.rect.width - 400, topLeftY: laptop.visibleRect.maxY - 300, width: 400, height: 300),
        )
    }

    @Test func testOffScreenFloatingWindowIsntMovedWithoutMonitorChange() async throws {
        changeMonitors([laptop])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        resetMonitorConfigurationChangeForTests()
        // Some apps hide windows by moving them off-screen
        let offScreen = Rect(topLeftX: 2000, topLeftY: 1000, width: 400, height: 300)
        let floating = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: offScreen)
        try await workspace.layoutWorkspace()
        assertEquals(try await floating.getAxRect(.nonCancellable), offScreen)
    }

    @Test func testOutdatedMonitorInfoFallsBackToTheClosestMonitor() {
        changeMonitors([deskBuiltIn, deskStudio])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        changeMonitors([laptop])
        // E.g. a display was unplugged in the middle of a refresh session. Previously, it was an infinite recursion
        assertEquals(deskStudio.visibleWorkspace, workspace)
    }

    @Test func testEmptyMonitorListIsIgnored() { // NSScreen.screens can be empty during display reconfiguration
        changeMonitors([deskBuiltIn, deskStudio])
        let (workspace, _) = workspaceWithWindow(name, windowId: 1, on: deskStudio)
        changeMonitors([])
        assertEquals(Monitor.all.count, 2)
        assertEquals(workspace.workspaceMonitorInfo.rect, deskStudio.rect)
        _ = Point(x: 5000, y: 5000).monitorApproximation
    }

    @Test func testMonitorsWithTheSameTopLeftCornerDontCrash() { // Weird transient state during display reconfiguration
        changeMonitors([laptop, clamshell])
        assertEquals(Monitor.all.count, 1)
        changeMonitors([deskBuiltIn, deskStudio])
        assertEquals(Monitor.all.count, 2)
    }
}
