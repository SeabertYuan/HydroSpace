@testable import AppBundle
import AppKit
import Common
import Testing

private let app = "io.github.seabertyuan.hydrospace.test-app" // TestApp name

@MainActor
@Suite(.serializedGlobally)
struct DecorationsTest {
    init() { setUpWorkspacesForTests() }

    private func enableDecorations(_ body: (inout DecorationsConfig) -> Void = { _ in }) {
        config.decorations.enabled = true
        body(&config.decorations)
    }

    private func model(focusedNode: TreeNode? = decorationsFocusedNode(), titles: [OpaqueWindowId: String] = [:]) -> DecorationsModel {
        buildDecorationsModel(config.decorations, visibleWorkspaces: [focus.workspace], focusedNode: focusedNode) { titles[$0.windowId] }
    }

    private var focus: LiveFocus { globalFocus }

    // Test monitor is 1920x1080. layoutWorkspace subtracts 1 pixel from the height
    private let fullHeight: CGFloat = 1079

    @Test func testLayoutIsUnchangedWhenDisabled() async throws {
        let workspace = Workspace.get(byName: name)
        var w1: TestWindow!
        var w2: TestWindow!
        workspace.rootTilingContainer.apply {
            w1 = TestWindow.new(id: 1, parent: $0)
            w2 = TestWindow.new(id: 2, parent: $0)
        }
        try await workspace.layoutWorkspace()
        assertEquals(try await w1.getAxRect(.nonCancellable), Rect(topLeftX: 0, topLeftY: 0, width: 960, height: fullHeight))
        assertEquals(try await w2.getAxRect(.nonCancellable), Rect(topLeftX: 960, topLeftY: 0, width: 960, height: fullHeight))
        assertEquals(model(), .empty)
    }

    @Test func testPixelBorders() async throws {
        enableDecorations()
        let workspace = Workspace.get(byName: name)
        var w1: TestWindow!
        var w2: TestWindow!
        workspace.rootTilingContainer.apply {
            w1 = TestWindow.new(id: 1, parent: $0)
            w2 = TestWindow.new(id: 2, parent: $0)
        }
        assertEquals(w2.focusWindow(), true)
        try await workspace.layoutWorkspace()
        assertEquals(try await w1.getAxRect(.nonCancellable), Rect(topLeftX: 2, topLeftY: 2, width: 956, height: fullHeight - 4))
        assertEquals(try await w2.getAxRect(.nonCancellable), Rect(topLeftX: 962, topLeftY: 2, width: 956, height: fullHeight - 4))
        // Mouse resize relies on lastAppliedLayoutPhysicalRect being the actual window frame
        assertEquals(w1.lastAppliedLayoutPhysicalRect, Rect(topLeftX: 2, topLeftY: 2, width: 956, height: fullHeight - 4))

        assertEquals(model().workspaces.singleOrNil()?.borders, [
            WindowBorderDecoration(
                windowId: 1,
                outer: Rect(topLeftX: 0, topLeftY: 0, width: 960, height: fullHeight),
                inner: Rect(topLeftX: 2, topLeftY: 2, width: 956, height: fullHeight - 4),
                colorClass: .unfocused,
                indicator: .right,
            ),
            WindowBorderDecoration(
                windowId: 2,
                outer: Rect(topLeftX: 960, topLeftY: 0, width: 960, height: fullHeight),
                inner: Rect(topLeftX: 962, topLeftY: 2, width: 956, height: fullHeight - 4),
                colorClass: .focused,
                indicator: .right,
            ),
        ])
        assertEquals(model().workspaces.singleOrNil()?.titles, [])
    }

    @Test func testNormalTitleBars() async throws {
        enableDecorations { $0.titleBar = .normal }
        let workspace = Workspace.get(byName: name)
        var w1: TestWindow!
        workspace.rootTilingContainer.apply {
            w1 = TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0)
        }
        assertEquals(w1.focusWindow(), true)
        try await workspace.layoutWorkspace()
        assertEquals(try await w1.getAxRect(.nonCancellable), Rect(topLeftX: 2, topLeftY: 22, width: 956, height: fullHeight - 24))
        assertEquals(model(titles: [1: "Firefox"]).workspaces.singleOrNil()?.titles, [
            TitleDecoration(kind: .titleBar, rect: Rect(topLeftX: 0, topLeftY: 0, width: 960, height: 22), label: "Firefox", colorClass: .focused, isActive: true, clickTarget: 1),
            TitleDecoration(kind: .titleBar, rect: Rect(topLeftX: 960, topLeftY: 0, width: 960, height: 22), label: app, colorClass: .unfocused, isActive: true, clickTarget: 2),
        ])
    }

    @Test func testTabClickTargetIsTheMostRecentWindowOfTheContainer() async throws {
        enableDecorations()
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.layout = .accordion
        var w1: TestWindow!
        var w3: TestWindow!
        workspace.rootTilingContainer.apply {
            w1 = TestWindow.new(id: 1, parent: $0)
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1, index: INDEX_BIND_LAST).apply {
                TestWindow.new(id: 2, parent: $0)
                w3 = TestWindow.new(id: 3, parent: $0)
            }
        }
        // Like in i3, clicking a container's tab focuses the window that was focused in it the last time
        assertEquals(w3.focusWindow(), true)
        assertEquals(w1.focusWindow(), true)
        try await workspace.layoutWorkspace()
        assertEquals(model().workspaces.singleOrNil()?.titles.map(\.clickTarget), [1, 3])
    }

    @Test func testSmartBorders() async throws {
        enableDecorations {
            $0.smartBorders = true
            $0.titleBar = .normal
        }
        let workspace = Workspace.get(byName: name)
        let w1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        try await workspace.layoutWorkspace()
        assertEquals(try await w1.getAxRect(.nonCancellable), Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: fullHeight))
        assertEquals(model(), .empty)

        let w2 = TestWindow.new(id: 2, parent: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO)
        try await workspace.layoutWorkspace()
        assertEquals(try await w2.getAxRect(.nonCancellable), Rect(topLeftX: 962, topLeftY: 22, width: 956, height: fullHeight - 24))
    }

    @Test func testTabbed() async throws {
        enableDecorations()
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.layout = .accordion
        var w1: TestWindow!
        var w2: TestWindow!
        var w3: TestWindow!
        var vTiles: TilingContainer!
        workspace.rootTilingContainer.apply {
            w1 = TestWindow.new(id: 1, parent: $0)
            vTiles = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1, index: INDEX_BIND_LAST).apply {
                w2 = TestWindow.new(id: 2, parent: $0)
                w3 = TestWindow.new(id: 3, parent: $0)
            }
        }
        assertEquals(w1.focusWindow(), true)
        try await workspace.layoutWorkspace()
        // All children fully overlap below the tab bar
        let frame = Rect(topLeftX: 2, topLeftY: 22, width: 1916, height: fullHeight - 22 - 2)
        assertEquals(try await w1.getAxRect(.nonCancellable), frame)
        assertEquals(vTiles.lastAppliedLayoutPhysicalRect, Rect(topLeftX: 0, topLeftY: 22, width: 1920, height: fullHeight - 22))

        var ws = model(titles: [1: "Firefox"]).workspaces.singleOrNil()
        assertEquals(ws?.titles, [
            TitleDecoration(kind: .tab, rect: Rect(topLeftX: 0, topLeftY: 0, width: 960, height: 22), label: "Firefox", colorClass: .focused, isActive: true, clickTarget: 1),
            TitleDecoration(kind: .tab, rect: Rect(topLeftX: 960, topLeftY: 0, width: 960, height: 22), label: "V[\(app) \(app)]", colorClass: .unfocused, isActive: false, clickTarget: vTiles.mostRecentWindowRecursive?.windowId),
        ])
        // Only the visible (active) child has the border. No indicator in tabbed containers
        assertEquals(ws?.borders, [
            WindowBorderDecoration(windowId: 1, outer: Rect(topLeftX: 0, topLeftY: 22, width: 1920, height: fullHeight - 22), inner: frame, colorClass: .focused, indicator: nil),
        ])

        assertEquals(w2.focusWindow(), true)
        try await workspace.layoutWorkspace()
        ws = model().workspaces.singleOrNil()
        assertEquals(ws?.titles.map(\.colorClass), [.unfocused, .focusedTabTitle])
        assertEquals(ws?.titles.map(\.isActive), [false, true])
        assertEquals(ws?.borders.map(\.windowId), [2, 3])
        assertEquals(ws?.borders.map(\.colorClass), [.focused, .unfocused])
        assertEquals(ws?.borders.map(\.indicator), [.bottom, .bottom])
        assertEquals(try await w3.getAxRect(.nonCancellable)?.topLeftY, 22 + (fullHeight - 22) / 2 + 2)

        // Container label without layout
        config.decorations.showContainerLayoutInTitles = false
        assertEquals(model(titles: [2: "kitty"]).workspaces.singleOrNil()?.titles.map(\.label), [app, "kitty"])
    }

    @Test func testStacking() async throws {
        enableDecorations()
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.layout = .accordion
        workspace.rootTilingContainer.changeOrientation(.v)
        var w2: TestWindow!
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            w2 = TestWindow.new(id: 2, parent: $0)
            TestWindow.new(id: 3, parent: $0)
        }
        assertEquals(w2.focusWindow(), true)
        try await workspace.layoutWorkspace()
        assertEquals(try await w2.getAxRect(.nonCancellable), Rect(topLeftX: 2, topLeftY: 66, width: 1916, height: fullHeight - 66 - 2))
        let ws = model().workspaces.singleOrNil()
        assertEquals(ws?.titles.map(\.kind), [.stackRow, .stackRow, .stackRow])
        assertEquals(ws?.titles.map(\.rect), [0, 22, 44].map { Rect(topLeftX: 0, topLeftY: $0, width: 1920, height: 22) })
        assertEquals(ws?.titles.map(\.colorClass), [.unfocused, .focused, .unfocused])
        assertEquals(ws?.borders.map(\.windowId), [2])
    }

    @Test func testAccordionWithoutBarsKeepsPadding() async throws {
        enableDecorations { $0.tabbedStackedBars = false }
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.layout = .accordion
        var w1: TestWindow!
        workspace.rootTilingContainer.apply {
            w1 = TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0)
        }
        assertEquals(w1.focusWindow(), true)
        try await workspace.layoutWorkspace()
        let padding = CGFloat(config.accordionPadding)
        assertEquals(try await w1.getAxRect(.nonCancellable), Rect(topLeftX: 2, topLeftY: 2, width: 1920 - padding - 4, height: fullHeight - 4))
        assertEquals(model().workspaces.singleOrNil()?.titles, [])
    }

    @Test func testFocusedContainer() async throws {
        enableDecorations()
        let workspace = Workspace.get(byName: name)
        var w1: TestWindow!
        var vTiles: TilingContainer!
        workspace.rootTilingContainer.apply {
            w1 = TestWindow.new(id: 1, parent: $0)
            vTiles = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1, index: INDEX_BIND_LAST).apply {
                TestWindow.new(id: 2, parent: $0)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        assertEquals(w1.focusWindow(), true)
        try await workspace.layoutWorkspace()
        // i3: when a container is focused, everything inside it is drawn with the focused color
        assertEquals(model(focusedNode: vTiles).workspaces.singleOrNil()?.borders.map(\.colorClass), [.focusedInactive, .focused, .focused])
        assertEquals(model().workspaces.singleOrNil()?.borders.map(\.colorClass), [.focused, .unfocused, .focusedInactive])
    }

    @Test func testFocusParentSelectionGetsFocusedBorder() async throws {
        enableDecorations()
        let workspace = Workspace.get(byName: name)
        var w2: TestWindow!
        var vTiles: TilingContainer!
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            vTiles = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1, index: INDEX_BIND_LAST).apply {
                w2 = TestWindow.new(id: 2, parent: $0)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        assertEquals(w2.focusWindow(), true)
        try await workspace.layoutWorkspace()
        assertEquals(model().workspaces.singleOrNil()?.borders.map(\.colorClass), [.unfocused, .focused, .unfocused])

        // The whole container selected by `focus parent` is drawn as focused (i3)
        assertEquals(await runCmd("focus parent").exitCode, 0)
        assertTrue(decorationsFocusedNode() === vTiles)
        assertEquals(model().workspaces.singleOrNil()?.borders.map(\.colorClass), [.unfocused, .focused, .focused])

        assertEquals(await runCmd("focus child").exitCode, 0)
        assertTrue(decorationsFocusedNode() === w2)
        assertEquals(model().workspaces.singleOrNil()?.borders.map(\.colorClass), [.unfocused, .focused, .unfocused])
    }

    @Test func testFullscreenHidesTilingDecorations() async throws {
        enableDecorations()
        let workspace = Workspace.get(byName: name)
        let w1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        assertEquals(w1.focusWindow(), true)
        w1.isFullscreen = true
        try await workspace.layoutWorkspace()
        assertEquals(try await w1.getAxRect(.nonCancellable), Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        assertEquals(model(), .empty)
    }

    @Test func testFloatingBorders() async throws {
        enableDecorations()
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let floating = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer, rect: Rect(topLeftX: 100, topLeftY: 100, width: 300, height: 200))
        assertEquals(floating.focusWindow(), true)
        try await workspace.layoutWorkspace()
        // Floating windows don't reserve space
        assertEquals(try await floating.getAxRect(.nonCancellable), Rect(topLeftX: 100, topLeftY: 100, width: 300, height: 200))
        assertEquals(model().floatingBorders, [
            WindowBorderDecoration(
                windowId: 2,
                outer: Rect(topLeftX: 98, topLeftY: 98, width: 304, height: 204),
                inner: Rect(topLeftX: 100, topLeftY: 100, width: 300, height: 200),
                colorClass: .focused,
                indicator: nil,
            ),
        ])
        config.decorations.floatingBorders = false
        assertEquals(model().floatingBorders, [])
    }

    @Test func testNoOrphanDecorationsOnShowDesktop() async throws {
        enableDecorations { $0.titleBar = .normal }
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.layout = .accordion
        let tiled = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 3, parent: workspace.floatingWindowsContainer, rect: Rect(topLeftX: 100, topLeftY: 100, width: 300, height: 200))
        assertTrue(tiled.focusWindow())
        try await workspace.layoutWorkspace()
        assertTrue(!model().workspaces.isEmpty)
        assertTrue(!model().floatingBorders.isEmpty)

        let hidden = buildDecorationsModel(
            config.decorations, visibleWorkspaces: [workspace], focusedNode: tiled, isWindowVisible: { _ in false },
        ) { _ in "cached title" }
        assertEquals(hidden, .empty)
        // No layout change is needed to restore decorations when the windows return.
        assertTrue(!model().workspaces.isEmpty)
        assertTrue(!model().floatingBorders.isEmpty)
    }

    @Test func testNativeVisibilityFiltersTiledBordersAndTitles() async throws {
        enableDecorations { $0.titleBar = .normal }
        let workspace = Workspace.get(byName: name)
        let visible = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        try await workspace.layoutWorkspace()
        let filtered = buildDecorationsModel(
            config.decorations, visibleWorkspaces: [workspace], focusedNode: visible, isWindowVisible: { $0 === visible },
        ) { _ in nil }
        assertEquals(filtered.workspaces.singleOrNil()?.borders.map(\.windowId), [1])
        assertEquals(filtered.workspaces.singleOrNil()?.titles.map(\.clickTarget), [1])
    }

    @Test func testNativeVisibilityKeepsInactiveTabLabels() async throws {
        enableDecorations()
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.layout = .accordion
        let active = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        assertTrue(active.focusWindow())
        try await workspace.layoutWorkspace()
        let filtered = buildDecorationsModel(
            config.decorations, visibleWorkspaces: [workspace], focusedNode: active, isWindowVisible: { $0 === active },
        ) { _ in nil }
        assertEquals(filtered.workspaces.singleOrNil()?.titles.map(\.clickTarget), [1, 2])
        assertEquals(filtered.workspaces.singleOrNil()?.borders.map(\.windowId), [1])
    }

    @Test func testEmptyWorkspaceHasNoDecorations() {
        enableDecorations()
        let workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        assertEquals(model(), .empty)
    }

    @Test func testTreeRepresentation() {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            TilingContainer(parent: $0, adaptiveWeight: 1, .h, .accordion, index: INDEX_BIND_LAST).apply {
                TestWindow.new(id: 2, parent: $0)
                TilingContainer(parent: $0, adaptiveWeight: 1, .v, .accordion, index: INDEX_BIND_LAST).apply {
                    TestWindow.new(id: 3, parent: $0)
                }
            }
        }
        assertEquals(decorationTreeRepresentation(workspace.rootTilingContainer), "H[\(app) T[\(app) S[\(app)]]]")
    }

    @Test func testGeometryHelpers() {
        assertEquals(
            accordionBarCellRects(Rect(topLeftX: 10, topLeftY: 5, width: 100, height: 22), .h, count: 3, rowHeight: 22),
            [
                Rect(topLeftX: 10, topLeftY: 5, width: 33, height: 22),
                Rect(topLeftX: 43, topLeftY: 5, width: 33, height: 22),
                Rect(topLeftX: 76, topLeftY: 5, width: 34, height: 22),
            ],
        )
        assertEquals(accordionBarCellRects(Rect(topLeftX: 0, topLeftY: 0, width: 100, height: 22), .h, count: 0, rowHeight: 22), [])

        let strips = decorationBorderStrips(
            outer: Rect(topLeftX: 0, topLeftY: 0, width: 10, height: 10),
            inner: Rect(topLeftX: 2, topLeftY: 2, width: 6, height: 6),
            indicator: .right,
        )
        assertEquals(strips.map(\.rect), [
            Rect(topLeftX: 0, topLeftY: 0, width: 10, height: 2),
            Rect(topLeftX: 0, topLeftY: 2, width: 2, height: 6),
            Rect(topLeftX: 8, topLeftY: 2, width: 2, height: 6),
            Rect(topLeftX: 0, topLeftY: 8, width: 10, height: 2),
        ])
        assertEquals(strips.map(\.isIndicator), [false, false, true, false])
        // No top border
        assertEquals(
            decorationBorderStrips(
                outer: Rect(topLeftX: 0, topLeftY: 0, width: 10, height: 10),
                inner: Rect(topLeftX: 2, topLeftY: 0, width: 6, height: 8),
                indicator: nil,
            ).count,
            3,
        )

        assertEquals(
            decorationLayerFrame(Rect(topLeftX: 110, topLeftY: 20, width: 30, height: 40), in: Rect(topLeftX: 100, topLeftY: 0, width: 100, height: 100)),
            CGRect(x: 10, y: 40, width: 30, height: 40),
        )
    }

    @Test func testLayoutI3Aliases() {
        testParseSingleCommandSucc("layout tabbed stacking", LayoutCmdArgs(rawArgs: [], toggleBetween: [.h_accordion, .v_accordion]))
        testParseSingleCommandSucc("layout splith splitv", LayoutCmdArgs(rawArgs: [], toggleBetween: [.h_tiles, .v_tiles]))
    }
}
