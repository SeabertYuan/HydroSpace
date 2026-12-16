@testable import AppBundle
import AppKit
import Common
import Testing

private let testAppBundleId = "io.github.seabertyuan.hydrospace.test-app"

@MainActor
@Suite(.serializedGlobally)
struct ScratchpadCommandTest {
    init() { setUpWorkspacesForTests() }

    @Test func testParse() {
        testParseSingleCommandSucc("move-node-to-scratchpad", MoveNodeToScratchpadCmdArgs(rawArgs: []))
        assertNil(parseCommand("move-node-to-scratchpad --window-id 1").errorOrNil)
        assertNotNil(parseCommand("move-node-to-scratchpad foo").errorOrNil)

        testParseSingleCommandSucc("scratchpad-show", ScratchpadShowCmdArgs(rawArgs: []))
        testParseSingleCommandSucc(
            "scratchpad-show --app-bundle-id com.example",
            ScratchpadShowCmdArgs(rawArgs: []).with(\.appBundleId, "com.example"),
        )
        assertNil(parseCommand("scratchpad-show --window-id 1").errorOrNil)
        testParseCommandFail(
            "scratchpad-show --window-id 1 --app-bundle-id com.example",
            msg: "ERROR: Conflicting flags: --app-bundle-id, --window-id",
            exitCode: 2,
        )

        assertNil(parseCommand("list-windows --scratchpad").errorOrNil)
        assertNil(parseCommand("list-windows --scratchpad --app-bundle-id com.example --count").errorOrNil)
        assertEquals(parseCommand("list-windows --scratchpad --all").errorOrNil, "ERROR: Conflicting flags: --all, --scratchpad")
        assertEquals(parseCommand("list-windows --scratchpad --workspace focused").errorOrNil, "ERROR: Conflicting flags: --scratchpad, --workspace")
    }

    @Test func testMoveToScratchpad() async {
        let workspace = Workspace.get(byName: name)
        let window1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer, rect: testRect)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        assertTrue(window1.focusWindow())

        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad").exitCode.rawValue, 0)
        assertEquals(workspace.layoutDescription, .workspace([.h_tiles([.window(2)])]))
        assertEquals(scratchpadWindowsContainer.layoutDescription, .scratchpad([.window(1)]))
        assertEquals(window1.scratchpadState, .fresh)
        assertTrue(window1.isHiddenInScratchpad)
        assertTrue(window1.isScratchpadWindow)
        assertTrue(window1.isFloating)
        assertEquals(window1.lastFloatingSize, CGSize(width: testRect.width, height: testRect.height))
        assertEquals(globalFocus.windowOrNil?.windowId, 2)
        assertEquals(globalFocus.workspace, workspace)
        assertTrue(Window.get(byId: 1) === window1) // --window-id must work for hidden windows

        // The scratchpad isn't a workspace
        assertFalse(Workspace.all.contains { $0.allLeafWindowsRecursive.contains(window1) })
        assertNil(window1.nodeWorkspace)
        assertNil(window1.toLiveFocusOrNil())

        // Idempotent
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        assertEquals(scratchpadWindowsContainer.layoutDescription, .scratchpad([.window(1)]))
    }

    @Test func testMoveToScratchpadWindowId() async {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer)
        assertTrue(Window.get(byId: 1)!.focusWindow())

        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 2").exitCode.rawValue, 0)
        assertEquals(scratchpadWindowsContainer.layoutDescription, .scratchpad([.window(2)]))
        assertEquals(globalFocus.windowOrNil?.windowId, 1)

        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 42").exitCode.rawValue, 2)
    }

    @Test func testShowHideToggle() async throws {
        let workspace = Workspace.get(byName: name)
        let window1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer, rect: testRect)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        assertTrue(window1.focusWindow())
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad").exitCode.rawValue, 0)

        // Show
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(workspace.layoutDescription, .workspace([.h_tiles([.window(2)]), .floatingWindowsContainer([.window(1)])]))
        assertEquals(scratchpadWindowsContainer.children.count, 0)
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(window1.scratchpadState, .changed)
        assertTrue(window1.isShownScratchpadWindow)
        // Fresh window is resized to 50%x75% of the 1920x1080 monitor and centered
        assertEquals(try await window1.getAxRect(.cancellable).map(\.components), [480, 135, 960, 810])

        // Hide
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(workspace.layoutDescription, .workspace([.h_tiles([.window(2)]), .floatingWindowsContainer([])]))
        assertEquals(scratchpadWindowsContainer.layoutDescription, .scratchpad([.window(1)]))
        assertEquals(globalFocus.windowOrNil?.windowId, 2)

        // Show again. The window keeps its size and position
        window1.setAxFrame(Point(x: 10, y: 20), CGSize(width: 300, height: 400))
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(try await window1.getAxRect(.cancellable).map(\.components), [10, 20, 300, 400])
    }

    @Test(arguments: [Orientation.h, .v], [false, true])
    func testHideRestoresNonFirstTabOrStack(orientation: Orientation, nested: Bool) async {
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        if nested { TestWindow.new(id: 5, parent: root) }
        let container = nested
            ? TilingContainer(parent: root, adaptiveWeight: 1, .v, .tiles, index: INDEX_BIND_LAST)
            : root
        container.layout = .accordion
        container.changeOrientation(orientation)
        TestWindow.new(id: 1, parent: container)
        let active = TestWindow.new(id: 2, parent: container)
        TestWindow.new(id: 3, parent: container)
        TestWindow.new(id: 4, parent: scratchpadWindowsContainer)
        assertTrue(active.focusWindow())

        for hide in ["scratchpad-show", "scratchpad-show --window-id 4", "scratchpad-show --app-bundle-id \(testAppBundleId)"] {
            assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
            assertEquals(globalFocus.windowOrNil?.windowId, 4)
            assertEquals(await runScratchpadTestCmd(hide).exitCode.rawValue, 0)
            assertEquals(globalFocus.windowOrNil, active)
            assertEquals(container.mostRecentWindowRecursive, active)
            assertEquals(globalFocus.workspace, workspace)
        }
    }

    @Test(arguments: [false, true])
    func testHideRestoresLastActiveAcrossFloatingAndTiling(floatingWasActive: Bool) async {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let tiling = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        let floating = TestWindow.new(id: 3, parent: workspace.floatingWindowsContainer)
        TestWindow.new(id: 4, parent: scratchpadWindowsContainer)
        let active = floatingWasActive ? floating : tiling
        assertTrue(active.focusWindow())
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil, active)
    }

    @Test func testCriteriaHideDoesNotOverrideIntentionalFocus() async {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let active = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        let next = TestWindow.new(id: 3, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 4, parent: scratchpadWindowsContainer)
        assertTrue(active.focusWindow())
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertTrue(next.focusWindow())
        assertEquals(await runScratchpadTestCmd("scratchpad-show --window-id 4").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil, next)

        // Focusing an already shown scratchpad should remember the newly active window, not the original one.
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertTrue(active.focusWindow())
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil, active)
    }

    @Test(arguments: ["close", "move", "minimize", "dead", "invisible"])
    func testHideFallsBackWhenPriorFocusIsNoLongerAvailable(change: String) async {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let fallback = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        let prior = TestWindow.new(id: 3, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 4, parent: scratchpadWindowsContainer)
        assertTrue(fallback.focusWindow())
        assertTrue(prior.focusWindow())
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        defer {
            if prior.parent === macosMinimizedWindowsContainer { prior.unbindFromParent() }
        }
        switch change {
            case "close": prior.closeAxWindow()
            case "move": prior.bindAsFloatingWindow(to: Workspace.get(byName: "other"))
            case "dead": prior.lifeStatus = .dead
            case "invisible": prior.lifeStatus = .invisible
            default: prior.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
        }
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil, fallback)
        assertEquals(globalFocus.workspace, workspace)
    }

    @Test func testAppCriteriaHidesMultipleOverlaysBackToUnderlyingWindow() async {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let active = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 3, parent: workspace.floatingWindowsContainer)
        TestWindow.new(id: 4, parent: scratchpadWindowsContainer)
        TestWindow.new(id: 5, parent: scratchpadWindowsContainer)
        assertTrue(active.focusWindow())
        let command = "scratchpad-show --app-bundle-id \(testAppBundleId)"
        assertEquals(await runScratchpadTestCmd(command).exitCode.rawValue, 0)
        assertEquals(workspace.floatingWindows.map(\.windowId), [3, 4, 5])
        assertEquals(await runScratchpadTestCmd(command).exitCode.rawValue, 0)
        assertEquals(workspace.floatingWindows.map(\.windowId), [3])
        assertEquals(globalFocus.windowOrNil, active)
    }

    @Test func testShowRemembersActualFocusRatherThanLastBoundWindow() async {
        let workspace = Workspace.get(byName: name)
        let active = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        assertTrue(active.focusWindow())
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer) // Binding raises MRU but doesn't focus.
        TestWindow.new(id: 3, parent: scratchpadWindowsContainer)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil, active)
    }

    @Test func testHideOnEmptyWorkspace() async {
        let workspace = Workspace.get(byName: name)
        assertTrue(workspace.focusWorkspace())
        TestWindow.new(id: 1, parent: scratchpadWindowsContainer)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertNil(globalFocus.windowOrNil)
        assertEquals(globalFocus.workspace, workspace)
    }

    @Test func testStickyScratchpadRestoresEachWorkspacesOwnFocus() async {
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let activeA = TestWindow.new(id: 2, parent: a.rootTilingContainer)
        TestWindow.new(id: 3, parent: b.rootTilingContainer)
        let activeB = TestWindow.new(id: 4, parent: b.rootTilingContainer)
        TestWindow.new(id: 5, parent: b.floatingWindowsContainer)
        TestWindow.new(id: 6, parent: scratchpadWindowsContainer)
        assertTrue(activeB.focusWindow())
        assertTrue(activeA.focusWindow())
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("workspace b").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil?.windowId, 6)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil, activeB)
        assertEquals(globalFocus.workspace, b)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("workspace a").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil, activeA)
        assertEquals(globalFocus.workspace, a)
    }

    @Test func testMoveShownWindowToScratchpadKeepsNormalFallback() async {
        let workspace = Workspace.get(byName: name)
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let active = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 3, parent: scratchpadWindowsContainer)
        assertTrue(active.focusWindow())
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil, first) // Only scratchpad-show's hide restores the underlying focus.
    }

    @Test func testShowFocusesUnfocusedScratchpadWindow() async {
        let workspace = Workspace.get(byName: name)
        let window1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let window2 = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        assertTrue(window1.focusWindow())
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil?.windowId, 1)

        assertTrue(window2.focusWindow())
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil?.windowId, 1) // Focused, not hidden
        assertTrue(window1.isShownScratchpadWindow)
    }

    @Test func testCycling() async {
        let workspace = Workspace.get(byName: name)
        for id: OpaqueWindowId in [1, 2, 3] {
            TestWindow.new(id: id, parent: workspace.rootTilingContainer)
        }
        assertTrue(TestWindow.new(id: 4, parent: workspace.rootTilingContainer).focusWindow())
        for id: OpaqueWindowId in [1, 2, 3] {
            assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id \(id)").exitCode.rawValue, 0)
        }
        assertEquals(scratchpadWindowsContainer.layoutDescription, .scratchpad([.window(1), .window(2), .window(3)]))

        var shown: [OpaqueWindowId] = []
        for _ in 1 ... 4 {
            assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0) // show
            shown.append(globalFocus.windowOrNil!.windowId)
            assertEquals(workspace.floatingWindows.map(\.windowId), [shown.last!])
            assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0) // hide
            assertEquals(workspace.floatingWindows.map(\.windowId), [])
        }
        assertEquals(shown, [1, 2, 3, 1])
    }

    @Test func testShowEmptyScratchpadFails() async {
        TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        let result = await runScratchpadTestCmd("scratchpad-show")
        assertEquals(result.exitCode.rawValue, 2)
        assertTrue(result.stderr.first?.contains("The scratchpad is empty") == true)
    }

    @Test func testShowWindowIdCriterion() async {
        let workspace = Workspace.get(byName: name)
        let window1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        assertTrue(TestWindow.new(id: 3, parent: workspace.rootTilingContainer).focusWindow())
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 2").exitCode.rawValue, 0)

        assertEquals(await runScratchpadTestCmd("scratchpad-show --window-id 2").exitCode.rawValue, 0)
        assertEquals(workspace.floatingWindows.map(\.windowId), [2])
        assertEquals(globalFocus.windowOrNil?.windowId, 2)

        // Toggles only the matching window, even if another scratchpad window is focused
        assertEquals(await runScratchpadTestCmd("scratchpad-show --window-id 1").exitCode.rawValue, 0)
        assertEquals(workspace.floatingWindows.map(\.windowId), [2, 1])
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(await runScratchpadTestCmd("scratchpad-show --window-id 2").exitCode.rawValue, 0)
        assertEquals(workspace.floatingWindows.map(\.windowId), [1])
        assertTrue(window1.isShownScratchpadWindow)

        // Not a scratchpad window
        let result = await runScratchpadTestCmd("scratchpad-show --window-id 3")
        assertEquals(result.exitCode.rawValue, 2)
        assertTrue(result.stderr.first?.contains("is not a scratchpad window") == true)
        assertEquals(await runScratchpadTestCmd("scratchpad-show --window-id 42").exitCode.rawValue, 2)
    }

    @Test func testShowAppBundleIdCriterion() async {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        assertTrue(TestWindow.new(id: 2, parent: workspace.rootTilingContainer).focusWindow())
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)

        assertEquals(await runScratchpadTestCmd("scratchpad-show --app-bundle-id \(testAppBundleId)").exitCode.rawValue, 0)
        assertEquals(workspace.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(await runScratchpadTestCmd("scratchpad-show --app-bundle-id \(testAppBundleId)").exitCode.rawValue, 0)
        assertEquals(workspace.floatingWindows.map(\.windowId), [])
        assertEquals(scratchpadWindowsContainer.layoutDescription, .scratchpad([.window(1)]))

        let result = await runScratchpadTestCmd("scratchpad-show --app-bundle-id com.example.unknown")
        assertEquals(result.exitCode.rawValue, 2)
        assertTrue(result.stderr.first?.contains("No scratchpad windows") == true)
    }

    @Test func testShowMovesWindowFromAnotherWorkspace() async {
        config.scratchpad.sticky = false // Sticky windows follow without 'scratchpad-show'. See StickyCommandTest
        let workspaceA = Workspace.get(byName: "a")
        TestWindow.new(id: 1, parent: workspaceA.rootTilingContainer)
        assertTrue(workspaceA.focusWorkspace())
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(workspaceA.floatingWindows.map(\.windowId), [1])

        // Like in i3, the window shown on another (even invisible) workspace is moved to the focused workspace
        let workspaceB = Workspace.get(byName: "b")
        assertTrue(workspaceB.focusWorkspace())
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(workspaceA.floatingWindows.map(\.windowId), [])
        assertEquals(workspaceB.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(globalFocus.workspace, workspaceB)

        // With criteria, the window is moved to the focused workspace as well
        let workspaceC = Workspace.get(byName: "c")
        assertTrue(workspaceC.focusWorkspace())
        assertEquals(await runScratchpadTestCmd("scratchpad-show --window-id 1").exitCode.rawValue, 0)
        assertEquals(workspaceB.floatingWindows.map(\.windowId), [])
        assertEquals(workspaceC.floatingWindows.map(\.windowId), [1])
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(globalFocus.workspace, workspaceC)
    }

    @Test func testShowPrefersMovingShownWindowOverShowingHiddenOne() async {
        config.scratchpad.sticky = false // Sticky windows follow without 'scratchpad-show'. See StickyCommandTest
        let workspaceA = Workspace.get(byName: "a")
        TestWindow.new(id: 1, parent: workspaceA.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspaceA.rootTilingContainer)
        assertTrue(workspaceA.focusWorkspace())
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 2").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0) // Shows 1 on 'a'

        let workspaceB = Workspace.get(byName: "b")
        assertTrue(workspaceB.focusWorkspace())
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(workspaceB.floatingWindows.map(\.windowId), [1]) // Window 1 followed, window 2 is still hidden
        assertEquals(hiddenScratchpadWindows.map(\.windowId), [2])
    }

    @Test func testTilingRemovesFromScratchpad() async {
        let workspace = Workspace.get(byName: name)
        let window1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        assertTrue(TestWindow.new(id: 2, parent: workspace.rootTilingContainer).focusWindow())
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)

        assertEquals(await runScratchpadTestCmd("layout floating tiling").exitCode.rawValue, 0) // i3: 'floating toggle'
        assertEquals(workspace.layoutDescription, .workspace([.h_tiles([.window(2), .window(1)]), .floatingWindowsContainer([])]))
        assertNil(window1.scratchpadState)
        assertFalse(window1.isScratchpadWindow)

        // Making it floating again doesn't return it to the scratchpad
        assertEquals(await runScratchpadTestCmd("layout floating").exitCode.rawValue, 0)
        assertFalse(window1.isScratchpadWindow)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 2) // The scratchpad is empty
        assertEquals(workspace.floatingWindows.map(\.windowId), [1]) // Not hidden
    }

    @Test func testLayoutOfHiddenWindowFails() async {
        TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        // Hidden scratchpad windows can't be targeted by other commands
        for command in ["layout --window-id 1 tiling", "move-node-to-workspace --window-id 1 a", "focus --window-id 1"] {
            let result = await runScratchpadTestCmd(command)
            assertEquals(result.exitCode.rawValue, 2, additionalMsg: command)
            assertEquals(result.stderr, ["Window 1 is hidden in the scratchpad. Use 'scratchpad-show --window-id 1' first"], additionalMsg: command)
        }
        assertTrue(Window.get(byId: 1)!.isHiddenInScratchpad)
    }

    @Test func testMoveShownWindowToWorkspace() async {
        config.scratchpad.sticky = false // Sticky windows can't be moved to another workspace of the same monitor
        let window1 = TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        assertTrue(window1.focusWindow())
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("move-node-to-workspace a").exitCode.rawValue, 0)
        // Scratchpad windows stay floating scratchpad windows
        assertEquals(Workspace.get(byName: "a").floatingWindows.map(\.windowId), [1])
        assertTrue(window1.isShownScratchpadWindow)
    }

    @Test func testFocusParent() async {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            TilingContainer(parent: $0, adaptiveWeight: 1, .v, .tiles, index: INDEX_BIND_LAST).apply {
                TestWindow.new(id: 2, parent: $0)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        assertTrue(Window.get(byId: 2)!.focusWindow())
        assertEquals(await runScratchpadTestCmd("focus parent").exitCode.rawValue, 0)
        // Moving containers to the scratchpad isn't supported
        let result = await runScratchpadTestCmd("move-node-to-scratchpad")
        assertEquals(result.exitCode.rawValue, 2)
        assertEquals(result.stderr, ["Containers can't be moved to the scratchpad. Use 'focus child' to select a window"])
        assertTrue(scratchpadWindowsContainer.children.isEmpty)

        assertEquals(await runScratchpadTestCmd("focus child").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil?.windowId, 2)
        // Shown scratchpad windows are floating windows, they don't have parent containers
        assertEquals(await runScratchpadTestCmd("focus parent").exitCode.rawValue, 2)
    }

    @Test func testDecorations() async throws {
        config.decorations.enabled = true
        config.decorations.borderWidth = 2
        config.decorations.floatingBorders = true
        let workspace = Workspace.get(byName: name)
        let window1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer, rect: testRect)
        let window2 = TestWindow.new(id: 2, parent: workspace.rootTilingContainer, rect: testRect)
        assertTrue(window2.focusWindow())
        func model() -> DecorationsModel {
            buildDecorationsModel(config.decorations, visibleWorkspaces: [workspace], focusedNode: focusedNode) { _ in nil }
        }

        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        try await workspace.layoutWorkspace()
        // Hidden scratchpad windows don't get any decorations
        assertEquals(model().workspaces.flatMap(\.borders).map(\.windowId), [2])
        assertEquals(model().floatingBorders, [])

        // Shown scratchpad windows are floating: border only
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        try await workspace.layoutWorkspace()
        assertEquals(model().workspaces.flatMap(\.borders).map(\.windowId), [2])
        assertEquals(model().workspaces.flatMap(\.titles).count, 0)
        assertEquals(model().floatingBorders.map(\.windowId), [1])
        assertEquals(model().floatingBorders.first?.inner, try await window1.getAxRect(.cancellable))
    }

    @Test func testClosedWindowsAreRemovedFromScratchpad() async {
        let workspace = Workspace.get(byName: name)
        let window1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 2").exitCode.rawValue, 0)

        window1.closeAxWindow()
        assertEquals(scratchpadWindowsContainer.layoutDescription, .scratchpad([.window(2)]))
        assertNil(Window.get(byId: 1))
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 0)
        assertEquals(globalFocus.windowOrNil?.windowId, 2)

        assertEquals(await runScratchpadTestCmd("close --window-id 2").exitCode.rawValue, 0)
        assertTrue(allScratchpadWindows.isEmpty)
        assertEquals(await runScratchpadTestCmd("scratchpad-show").exitCode.rawValue, 2)
    }

    @Test func testListWindows() async {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        assertTrue(TestWindow.new(id: 3, parent: workspace.rootTilingContainer).focusWindow())
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 1").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("move-node-to-scratchpad --window-id 2").exitCode.rawValue, 0)
        assertEquals(await runScratchpadTestCmd("scratchpad-show --window-id 2").exitCode.rawValue, 0)

        assertEquals(
            await runScratchpadTestCmd("list-windows --scratchpad --format '%{window-id} %{window-layout} %{workspace}'").stdout.sorted(),
            ["1 scratchpad NULL-WORKSPACE", "2 floating \(name)"],
        )
        assertEquals(await runScratchpadTestCmd("list-windows --scratchpad --count").stdout, ["2"])
        assertEquals(await runScratchpadTestCmd("list-windows --scratchpad --app-bundle-id com.example --count").stdout, ["0"])
        // Hidden scratchpad windows don't belong to any workspace
        assertEquals(await runScratchpadTestCmd("list-windows --all --format %{window-id}").stdout.sorted(), ["2", "3"])
    }

    @Test func testConfig() {
        assertEquals(defaultConfig.scratchpad, ScratchpadConfig(windowWidthPercent: 50, windowHeightPercent: 75, sticky: true))
        let result = parseConfig(
            """
            scratchpad.window-width-percent = 0
            scratchpad.window-height-percent = 101
            [[on-window-detected]]
                if.app-id = 'com.example'
                run = 'move-node-to-scratchpad'
            """,
        )
        assertEquals(result.strErrors, ["[ERROR] scratchpad.window-height-percent: Must be in [0, 100] range"])
        assertEquals(result.config.scratchpad.windowWidthPercent, 0)
        assertEquals(result.config.onWindowDetected.count, 1)
    }

    @Test func testFreshWindowSize() {
        let monitor = Rect(topLeftX: 0, topLeftY: 0, width: 1000, height: 800)
        assertEquals(freshScratchpadWindowSize(monitorRect: monitor, windowSize: nil), CGSize(width: 500, height: 600))

        config.scratchpad = ScratchpadConfig(windowWidthPercent: 0, windowHeightPercent: 0)
        assertEquals(freshScratchpadWindowSize(monitorRect: monitor, windowSize: CGSize(width: 300, height: 2000)), CGSize(width: 300, height: 800))
        assertEquals(freshScratchpadWindowSize(monitorRect: monitor, windowSize: nil), CGSize(width: 500, height: 400))
    }

    @Test func testOnWindowDetected() async {
        config.onWindowDetected = parseConfig(
            """
            [[on-window-detected]]
                if.app-id = '\(testAppBundleId)'
                run = 'move-node-to-scratchpad'
            """,
        ).config.onWindowDetected
        let window1 = TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        _ = await onWindowDetected(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut, window1)
        assertTrue(window1.isHiddenInScratchpad)
    }
}

extension Rect {
    fileprivate var components: [CGFloat] { [topLeftX, topLeftY, width, height] }
}

private let testRect = Rect(topLeftX: 100, topLeftY: 100, width: 640, height: 480)

@MainActor
private func runScratchpadTestCmd(_ command: String) async -> CmdResult {
    await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
}
