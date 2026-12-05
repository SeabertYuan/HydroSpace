@testable import AppBundle
import AppKit
import Common
import Testing

struct TestMonitorInfo: MonitorInfo {
    var monitorAppKitNsScreenScreensId: Int = 1
    let name: String
    let rect: Rect
    let visibleRect: Rect
    var isMain: Bool { rect.topLeftCorner == Point(x: 0, y: 0) }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }

    init(_ name: String, _ rect: Rect, menuBarHeight: CGFloat = 0, id: Int = 1) {
        self.monitorAppKitNsScreenScreensId = id
        self.name = name
        self.rect = rect
        self.visibleRect = Rect(topLeftX: rect.topLeftX, topLeftY: rect.topLeftY + menuBarHeight, width: rect.width, height: rect.height - menuBarHeight)
    }
}

private let builtInDisplay = TestMonitorInfo("Built-in Retina Display", Rect(topLeftX: 0, topLeftY: 0, width: 1728, height: 1117), menuBarHeight: 33)
private let studioDisplay = TestMonitorInfo("Studio Display", Rect(topLeftX: 0, topLeftY: 0, width: 2560, height: 1440), menuBarHeight: 30)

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

    @Test func testSmallerDisplayIsReplacedByBiggerDisplayAtTheSameOrigin() async throws {
        changeMonitors([builtInDisplay])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(builtInDisplay))

        // Both displays have the top-left corner at (0, 0), and the number of monitors stays the same
        changeMonitors([studioDisplay])
        assertEquals(workspace.workspaceMonitorInfo.rect, studioDisplay.rect)
        assertEquals(workspace.workspaceMonitorInfo.visibleRect, studioDisplay.visibleRect)
        assertEquals(workspace.workspaceMonitorInfo.name, studioDisplay.name)
        #expect(workspace.isVisible)
        #expect(mainMonitorInfo.visibleWorkspace === workspace)
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(studioDisplay))

        // And back
        changeMonitors([builtInDisplay])
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(builtInDisplay))
    }

    @Test func testDecorationsFollowTheMonitorChange() async throws {
        config.decorations.enabled = true
        config.decorations.titleBar = .normal
        changeMonitors([builtInDisplay])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

        changeMonitors([studioDisplay])
        try await workspace.layoutWorkspace()
        let model = buildDecorationsModel(config.decorations, visibleWorkspaces: [workspace], focusedNode: decorationsFocusedNode()) { _ in nil }
        assertEquals(model.workspaces.map(\.monitorRect), [studioDisplay.rect])
        assertEquals(model.workspaces.flatMap(\.titles).map(\.rect.width), [studioDisplay.width])
    }

    @Test func testVisibleRectChangeOfTheSameDisplay() async throws { // E.g. the Dock is shown/hidden, or the menu bar auto-hides
        let noMenuBar = TestMonitorInfo(builtInDisplay.name, builtInDisplay.rect)
        changeMonitors([builtInDisplay])
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

        changeMonitors([noMenuBar])
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(noMenuBar))
    }

    @Test func testExternalDisplayBecomesTheOnlyDisplay() async throws { // E.g. closing the lid of the laptop (clamshell mode)
        let external = TestMonitorInfo(studioDisplay.name, Rect(topLeftX: 1728, topLeftY: -323, width: 2560, height: 1440), id: 2)
        changeMonitors([builtInDisplay, external])
        let workspace = Workspace.get(byName: name)
        check(external.setVisibleWorkspace(workspace))
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        assertEquals(workspace.workspaceMonitorInfo.rect, external.rect)

        changeMonitors([studioDisplay])
        assertEquals(workspace.workspaceMonitorInfo.rect, studioDisplay.rect)
        check(workspace.focusWorkspace())
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), fullRect(studioDisplay))
        assertEquals(Monitor.all.count, 1)
    }
}
