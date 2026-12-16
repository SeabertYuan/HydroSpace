@testable import AppBundle
import Common
import Testing

/// Commands that honour the i3-like `focus parent` selection. See dev-docs/hydrospace-focus-parent.md
@MainActor
@Suite(.serializedGlobally)
struct FocusParentCommandsActOnContainerTest {
    init() { setUpWorkspacesForTests() }

    /// root h_tiles [1, v_tiles [2 (focused), 3], 4]
    @discardableResult
    private func setUpTree(_ layout: Layout = .tiles) -> (root: TilingContainer, container: TilingContainer) {
        var container: TilingContainer!
        var window2: Window!
        let root = Workspace.get(byName: name).rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            container = TilingContainer(parent: $0, adaptiveWeight: 1, .v, layout, index: INDEX_BIND_LAST).apply {
                window2 = TestWindow.new(id: 2, parent: $0)
                TestWindow.new(id: 3, parent: $0)
            }
            TestWindow.new(id: 4, parent: $0)
        }
        assertEquals(window2.focusWindow(), true)
        return (root, container)
    }

    @Test func testFocusDirectionStartsFromTheContainer() async {
        let (_, container) = setUpTree()
        await runCmd("focus parent")
        assertEquals(focusedNode, container)
        // Without the selection, 'focus down' would focus window 3. With selection, there is nothing below the container
        await runCmd("focus down")
        assertEquals(focusedNode, container)
        assertEquals(globalFocus.windowOrNil?.windowId, 2)

        await runCmd("focus right")
        assertEquals((focusedNode as? Window)?.windowId, 4)
        assertNil(globalFocus.selectedContainerOrNil)

        await runCmd("focus left")
        assertEquals((focusedNode as? Window)?.windowId, 2) // mru window of the container
        await runCmd("focus parent")
        await runCmd("focus left")
        assertEquals((focusedNode as? Window)?.windowId, 1)
    }

    @Test func testFocusDirectionInsideAccordion() async {
        // root h_tiles [1, h_accordion [2, 3 (focused)], 4]
        var container: TilingContainer!
        Workspace.get(byName: name).rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            container = TilingContainer(parent: $0, adaptiveWeight: 1, .h, .accordion, index: INDEX_BIND_LAST).apply {
                TestWindow.new(id: 2, parent: $0)
                assertEquals(TestWindow.new(id: 3, parent: $0).focusWindow(), true)
            }
            TestWindow.new(id: 4, parent: $0)
        }
        // Without the selection, 'focus left' cycles inside the tabs
        await runCmd("focus left")
        assertEquals(globalFocus.windowOrNil?.windowId, 2)
        await runCmd("focus right")
        assertEquals(globalFocus.windowOrNil?.windowId, 3)

        // With the selection, 'focus left' navigates out of the tabs
        await runCmd("focus parent")
        assertEquals(focusedNode, container)
        await runCmd("focus left")
        assertEquals((focusedNode as? Window)?.windowId, 1)
        await runCmd("focus right")
        // Entering the h_accordion from the left lands on its leftmost window (regular HydroSpace behavior)
        assertEquals((focusedNode as? Window)?.windowId, 2)
        await runCmd("focus parent")
        await runCmd("focus right")
        assertEquals((focusedNode as? Window)?.windowId, 4)
    }

    @Test func testFocusDfsJumpsOverTheContainer() async {
        setUpTree()
        await runCmd("focus parent")
        await runCmd("focus dfs-next")
        assertEquals((focusedNode as? Window)?.windowId, 4)

        await runCmd("focus --window-id 3")
        await runCmd("focus parent")
        await runCmd("focus dfs-prev")
        assertEquals((focusedNode as? Window)?.windowId, 1)
    }

    @Test func testMoveMovesTheContainer() async {
        let (root, container) = setUpTree()
        await runCmd("focus parent")
        await runCmd("move right")
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(4), .v_tiles([.window(2), .window(3)])]))
        assertEquals(focusedNode, container) // The container stays selected
        assertEquals(globalFocus.windowOrNil?.windowId, 2)

        await runCmd("move left")
        await runCmd("move left")
        assertEquals(root.layoutDescription, .h_tiles([.v_tiles([.window(2), .window(3)]), .window(1), .window(4)]))
        assertEquals(focusedNode, container)

        // Moving out of the workspace boundaries creates an implicit container (like for windows)
        await runCmd("move --boundaries-action create-implicit-container up")
        assertEquals(
            Workspace.get(byName: name).rootTilingContainer.layoutDescription,
            .v_tiles([.v_tiles([.window(2), .window(3)]), .h_tiles([.window(1), .window(4)])]),
        )
        assertEquals(focusedNode, container)
    }

    @Test func testMoveContainerIntoAnotherContainer() async {
        // root h_tiles [v_tiles [1, 2 (focused)], h_tiles [3, 4], 5]
        var source: TilingContainer!
        let root = Workspace.get(byName: name).rootTilingContainer.apply {
            TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 1, parent: $0)
                source = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                    assertEquals(TestWindow.new(id: 2, parent: $0).focusWindow(), true)
                    TestWindow.new(id: 3, parent: $0)
                }
            }
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 4, parent: $0)
                TestWindow.new(id: 5, parent: $0)
            }
        }
        await runCmd("focus parent")
        assertEquals(focusedNode, source)
        await runCmd("move right") // Out of the parent h_tiles (just like windows)
        assertEquals(
            root.layoutDescription,
            .h_tiles([
                .h_tiles([.window(1)]),
                .v_tiles([.window(2), .window(3)]),
                .v_tiles([.window(4), .window(5)]),
            ]),
        )
        assertEquals(focusedNode, source)
        await runCmd("move right") // Into the sibling v_tiles (deep move in, next to its mru window)
        assertEquals(
            root.layoutDescription,
            .h_tiles([
                .h_tiles([.window(1)]),
                .v_tiles([.window(4), .window(5), .v_tiles([.window(2), .window(3)])]),
            ]),
        )
        assertEquals(focusedNode, source)
    }

    @Test func testMoveNodeToWorkspaceMovesTheContainer() async {
        let (root, container) = setUpTree()
        await runCmd("focus parent")
        await runCmd("move-node-to-workspace b")
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(4)]))
        assertEquals(Workspace.get(byName: "b").rootTilingContainer.layoutDescription, .h_tiles([.v_tiles([.window(2), .window(3)])]))
        assertEquals(globalFocus.workspace.name, name)
        assertNil(globalFocus.selectedContainerOrNil)
        #expect(globalFocus.windowOrNil?.windowId != 2)

        await runCmd("workspace b")
        assertEquals(globalFocus.windowOrNil?.windowId, 2)
        await runCmd("focus parent")
        assertEquals(focusedNode, container)
        await runCmd("move-node-to-workspace --focus-follows-window '\(name)'")
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(4), .v_tiles([.window(2), .window(3)])]))
        assertEquals(globalFocus.workspace.name, name)
        assertEquals(globalFocus.windowOrNil?.windowId, 2)
        assertEquals(focusedNode, container) // Still selected
    }

    @Test func testLayoutChangesTheParentOfTheContainer() async {
        let (root, container) = setUpTree(.accordion)
        await runCmd("focus parent")
        await runCmd("layout v_accordion")
        // Like in i3, layout is applied to the parent of the selected container
        assertEquals(root.layoutDescription, .v_accordion([.window(1), .v_accordion([.window(2), .window(3)]), .window(4)]))
        assertEquals(focusedNode, container)

        let result = await runCmd("layout floating")
        assertEquals(result.exitCode, 2)
        assertEquals(focusedNode, container)
        assertEquals(root.layoutDescription, .v_accordion([.window(1), .v_accordion([.window(2), .window(3)]), .window(4)]))

        await runCmd("focus child")
        await runCmd("layout h_tiles")
        assertEquals(root.layoutDescription, .v_accordion([.window(1), .h_tiles([.window(2), .window(3)]), .window(4)]))
    }

    @Test func testSplitWrapsTheContainer() async {
        let (root, container) = setUpTree()
        await runCmd("focus parent")
        await runCmd("split vertical")
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .v_tiles([.v_tiles([.window(2), .window(3)])]), .window(4)]))
        assertEquals(focusedNode, container)
    }

    @Test func testJoinWithJoinsTheContainer() async {
        let (root, container) = setUpTree()
        await runCmd("focus parent")
        await runCmd("join-with right")
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .v_tiles([.v_tiles([.window(2), .window(3)]), .window(4)])]))
        assertEquals(focusedNode, container)
    }

    @Test func testResizeResizesTheContainer() async {
        let (root, container) = setUpTree()
        for child in root.children { child.hWeight = 4 }
        await runCmd("focus parent")
        await runCmd("resize width +2")
        assertEquals(container.hWeight, 6)
        assertEquals(root.children.map(\.hWeight), [3, 6, 3])
        assertEquals(focusedNode, container)
    }

    @Test func testSwapSwapsTheContainer() async {
        let (root, container) = setUpTree()
        await runCmd("focus parent")
        await runCmd("swap left")
        assertEquals(root.layoutDescription, .h_tiles([.v_tiles([.window(2), .window(3)]), .window(1), .window(4)]))
        assertEquals(focusedNode, container)

        await runCmd("swap dfs-next")
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .v_tiles([.window(2), .window(3)]), .window(4)]))
        assertEquals(focusedNode, container)

        await runCmd("move right")
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(4), .v_tiles([.window(2), .window(3)])]))
        await runCmd("swap --wrap-around dfs-next") // Wraps around to window 1
        assertEquals(root.layoutDescription, .h_tiles([.v_tiles([.window(2), .window(3)]), .window(4), .window(1)]))
        assertEquals(focusedNode, container)
    }

    @Test func testSwapCantSwapTheContainerWithItsOwnWindow() async {
        var container: TilingContainer!
        let root = Workspace.get(byName: name).rootTilingContainer.apply {
            container = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 1, parent: $0)
                assertEquals(TestWindow.new(id: 2, parent: $0).focusWindow(), true)
            }
        }
        await runCmd("focus parent")
        assertEquals(focusedNode, container)
        let result = await runCmd("swap --wrap-around dfs-next")
        assertEquals(result.exitCode, 2)
        assertEquals(result.stderr, ["Can't swap the selected container with its own window"])
        assertEquals(root.layoutDescription, .h_tiles([.v_tiles([.window(1), .window(2)])]))
    }

    @Test func testFullscreenActsOnTheWindow() async {
        let (_, container) = setUpTree()
        await runCmd("focus parent")
        await runCmd("fullscreen")
        assertEquals(container.children.map { ($0 as! Window).isFullscreen }, [true, false])
        assertEquals(globalFocus.windowOrNil?.windowId, 2)
    }

    @Test func testCloseClosesTheWindowAndResetsTheSelection() async {
        let (root, _) = setUpTree()
        await runCmd("focus parent")
        await runCmd("close")
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .v_tiles([.window(3)]), .window(4)]))
        // The selection was made for window 2. It doesn't survive the change of the focused window
        assertNil(globalFocus.selectedContainerOrNil)
        assertEquals((focusedNode as? Window)?.windowId, globalFocus.windowOrNil?.windowId)
    }
}
