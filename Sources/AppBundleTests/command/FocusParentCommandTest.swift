@testable import AppBundle
import Common
import Testing

/// i3-like `focus parent` / `focus child` (HydroSpace). See dev-docs/hydrospace-focus-parent.md
@MainActor
@Suite(.serializedGlobally)
struct FocusParentCommandTest {
    init() { setUpWorkspacesForTests() }

    @Test func testParse() {
        testParseSingleCommandSucc("focus parent", FocusCmdArgs(rawArgs: [], focusLevel: .parent))
        testParseSingleCommandSucc("focus child", FocusCmdArgs(rawArgs: [], focusLevel: .child))
        assertEquals(
            parseCommand("focus --boundaries workspace parent").errorOrNil,
            "(parent|child) is incompatible with other options",
        )
        assertEquals(parseCommand("focus --ignore-floating child").errorOrNil, "(parent|child) is incompatible with other options")
        assertEquals(parseCommand("focus --fail-if-fullscreen parent").errorOrNil, "(parent|child) is incompatible with other options")
        assertEquals(parseCommand("focus parent child").errorOrNil, "ERROR: Unknown argument 'child'")
        #expect(parseCommand("focus foo").errorOrNil?.contains("(left|down|up|right|dfs-next|dfs-prev|parent|child)") == true)
        assertEquals(
            parseCommand("focus").errorOrNil,
            "Mandatory argument is missing. (left|down|up|right|dfs-next|dfs-prev|parent|child), --window-id or --dfs-index is required",
        )
        // Regular focus is still parsed as before
        testParseSingleCommandSucc("focus left", FocusCmdArgs(rawArgs: [], cardinalOrDfsDirection: .direction(.left)))
        testParseSingleCommandSucc("focus dfs-next", FocusCmdArgs(rawArgs: [], cardinalOrDfsDirection: .dfsNextPrev(.dfsNext)))
    }

    @Test func testFocusParentWalksUpAndStopsBelowRoot() async {
        var inner: TilingContainer!
        var outer: TilingContainer!
        Workspace.get(byName: name).rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            outer = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 2, parent: $0)
                inner = TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1).apply {
                    assertEquals(TestWindow.new(id: 3, parent: $0).focusWindow(), true)
                    TestWindow.new(id: 4, parent: $0)
                }
            }
        }
        assertEquals(focusedNode, globalFocus.windowOrNil)
        assertNil(globalFocus.selectedContainerOrNil)

        assertEquals(await runCmd("focus parent").exitCode, 0)
        assertEquals(focusedNode, inner)
        assertEquals(globalFocus.windowOrNil?.windowId, 3) // macOS focus stays on the leaf

        assertEquals(await runCmd("focus parent").exitCode, 0)
        assertEquals(focusedNode, outer)
        assertEquals(globalFocus.windowOrNil?.windowId, 3)

        // Can't go higher than the workspace level (the root container)
        let result = await runCmd("focus parent")
        assertEquals(result.exitCode, 2)
        assertEquals(result.stderr, ["Can't focus parent: the focused node is already a top-level node of the workspace"])
        assertEquals(focusedNode, outer)
    }

    @Test func testFocusChildWalksDownTowardsFocusedWindow() async {
        var inner: TilingContainer!
        var outer: TilingContainer!
        Workspace.get(byName: name).rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            outer = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                inner = TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1).apply {
                    TestWindow.new(id: 3, parent: $0)
                    assertEquals(TestWindow.new(id: 4, parent: $0).focusWindow(), true)
                }
                TestWindow.new(id: 2, parent: $0)
            }
        }
        assertEquals(await runCmd("focus child").exitCode, 2) // Already a window
        await runCmd("focus parent")
        await runCmd("focus parent")
        assertEquals(focusedNode, outer)

        assertEquals(await runCmd("focus child").exitCode, 0)
        assertEquals(focusedNode, inner)
        assertEquals(await runCmd("focus child").exitCode, 0)
        assertEquals((focusedNode as? Window)?.windowId, 4)
        assertNil(globalFocus.selectedContainerOrNil)

        let result = await runCmd("focus child")
        assertEquals(result.exitCode, 2)
        assertEquals(result.stderr, ["Can't focus child: a window is already focused"])
        assertEquals((focusedNode as? Window)?.windowId, 4)
    }

    @Test func testFocusParentFailsForTopLevelAndFloatingWindowsAndEmptyWorkspace() async {
        assertEquals(await runCmd("focus parent").exitCode, 2) // Empty workspace
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            assertEquals(TestWindow.new(id: 1, parent: $0).focusWindow(), true)
            TestWindow.new(id: 2, parent: $0)
        }
        assertEquals(await runCmd("focus parent").exitCode, 2) // Already top-level
        assertNil(globalFocus.selectedContainerOrNil)

        assertEquals(TestWindow.new(id: 3, parent: workspace.floatingWindowsContainer).focusWindow(), true)
        let result = await runCmd("focus parent")
        assertEquals(result.exitCode, 2)
        assertEquals(result.stderr, ["Can't focus parent: only tiling windows have parent containers"])
        assertNil(globalFocus.selectedContainerOrNil)
    }

    @Test func testFocusParentSkipsTransparentContainers() async {
        // Normalization runs after every command. It marks containers with a single inhabited child as mustBeFlattened
        config.enableNormalizationFlattenContainers = true
        var outer: TilingContainer!
        var transparent: TilingContainer!
        Workspace.get(byName: name).rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            outer = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 2, parent: $0)
                transparent = TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1).apply {
                    assertEquals(TestWindow.new(id: 3, parent: $0).focusWindow(), true)
                    TestWindow.new(id: 4, parent: $0).lifeStatus = .invisible
                    $0.lifeStatus = .mustBeFlattened
                }
            }
        }
        await runCmd("focus parent")
        assertEquals(focusedNode, outer)
        assertEquals(transparent.lifeStatus, .mustBeFlattened)
        await runCmd("focus child")
        assertEquals((focusedNode as? Window)?.windowId, 3) // Transparent container is skipped
        #expect(transparent.isBound)
    }

    @Test func testSelectionResetsOnFocusChange() async {
        var window1: Window!
        var container: TilingContainer!
        Workspace.get(byName: name).rootTilingContainer.apply {
            window1 = TestWindow.new(id: 1, parent: $0)
            container = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                assertEquals(TestWindow.new(id: 2, parent: $0).focusWindow(), true)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        await runCmd("focus parent")
        assertEquals(focusedNode, container)

        // Focusing another window (e.g. by mouse click, or by macOS when a new window appears)
        assertEquals(window1.focusWindow(), true)
        assertEquals(focusedNode, window1)
        // Coming back to the window doesn't restore the selection
        await runCmd("focus --window-id 2")
        assertNil(globalFocus.selectedContainerOrNil)

        // Re-focusing the already focused window doesn't reset the selection (macOS focus sync is lazy)
        await runCmd("focus parent")
        assertEquals(globalFocus.windowOrNil?.focusWindow(), true)
        assertEquals(focusedNode, container)
        // But an explicit focus command does
        await runCmd("focus --window-id 2")
        assertEquals((focusedNode as? Window)?.windowId, 2)

        // Workspace switch
        await runCmd("focus parent")
        assertEquals(focusedNode, container)
        await runCmd("workspace other")
        assertNil(globalFocus.selectedContainerOrNil)
        await runCmd("workspace '\(name)'")
        assertNil(globalFocus.selectedContainerOrNil)
        assertEquals(globalFocus.windowOrNil?.windowId, 2)

        // Explicit reset (e.g. mouse click)
        await runCmd("focus parent")
        assertEquals(setSelectedContainer(nil), true)
        assertEquals((focusedNode as? Window)?.windowId, 2)
    }

    @Test func testSelectionIsDroppedWhenContainerIsDestroyedOrWindowLeavesIt() async {
        var container: TilingContainer!
        var window2: Window!
        let root = Workspace.get(byName: name).rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            container = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                window2 = TestWindow.new(id: 2, parent: $0)
                assertEquals(window2.focusWindow(), true)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        await runCmd("focus parent")
        assertEquals(focusedNode, container)

        // The focused window is moved out of the container by somebody else
        window2.bind(to: root, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        assertNil(globalFocus.selectedContainerOrNil)
        assertEquals(focusedNode, window2)
        // Container can't be selected if it doesn't contain the focused window
        assertEquals(setSelectedContainer(container), false)
        assertNil(globalFocus.selectedContainerOrNil)
    }

    @Test func testSelectionIsDroppedWhenNormalizationFlattensTheContainer() async {
        config.enableNormalizationFlattenContainers = true
        var container: TilingContainer!
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            container = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                assertEquals(TestWindow.new(id: 2, parent: $0).focusWindow(), true)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        await runCmd("focus parent")
        assertEquals(focusedNode, container)
        workspace.normalizeContainers()
        assertEquals(focusedNode, container) // Normalization doesn't touch containers with 2 children

        (container.children.last as! Window).unbindFromParent() // Window 3 is closed
        workspace.normalizeContainers()
        #expect(!container.isBound)
        assertNil(globalFocus.selectedContainerOrNil)
        assertEquals((focusedNode as? Window)?.windowId, 2)
        assertEquals(workspace.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(2)]))
    }

    @Test func testListWindowsFocusedReturnsTheLeafWindow() async {
        Workspace.get(byName: name).rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                assertEquals(TestWindow.new(id: 2, parent: $0).focusWindow(), true)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        await runCmd("focus parent")
        let result = await runCmd("list-windows --focused --format %{window-id}")
        assertEquals(result.stdout, ["2"])
    }

    @Test func testFocusParentFromEnvWindowId() async {
        var container: TilingContainer!
        Workspace.get(byName: name).rootTilingContainer.apply {
            assertEquals(TestWindow.new(id: 1, parent: $0).focusWindow(), true)
            container = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 2, parent: $0)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        assertEquals(await parseCommand("focus parent").cmdOrDie.run(CmdEnv(windowId: 3), .emptyStdin).exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil?.windowId, 3)
        assertEquals(focusedNode, container)
    }
}

@MainActor
@discardableResult
func runCmd(_ command: String) async -> (exitCode: Int32, stdout: [String], stderr: [String]) {
    let result = await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
    return (result.exitCode.rawValue, result.stdout, result.stderr)
}
