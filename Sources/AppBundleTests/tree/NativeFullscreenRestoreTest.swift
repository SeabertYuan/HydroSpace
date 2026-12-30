@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct NativeFullscreenRestoreTest {
    let workspace: Workspace
    var root: TilingContainer { workspace.rootTilingContainer }

    init() {
        setUpWorkspacesForTests()
        config.enableNormalizationFlattenContainers = true
        config.enableNormalizationOppositeOrientationForNestedContainers = true
        config.automaticallyUnhideMacosHiddenApps = true // Hidden apps can only be detected for real apps
        workspace = globalFocus.workspace
    }

    private func setFullscreen(_ window: TestWindow, _ value: Bool) async throws {
        window.isMacosFullscreenForTest = value
        try await normalizeLayoutReason()
        workspace.normalizeContainers()
    }

    @Test func testMiddleOfRoot_restoresIndexAndWeights() async throws {
        TestWindow.new(id: 1, parent: root, adaptiveWeight: 100)
        let w2 = TestWindow.new(id: 2, parent: root, adaptiveWeight: 200)
        let w3 = TestWindow.new(id: 3, parent: root, adaptiveWeight: 300)

        try await setFullscreen(w2, true)
        assertTrue(w2.parent === workspace.macOsNativeFullscreenWindowsContainer)
        for child in root.children { child.setWeight(.h, child.getWeight(.h) + 100) } // What layoutTiles does
        assertTrue(w3.focusWindow())
        try await setFullscreen(w2, false)

        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(2), .window(3)]))
        assertEquals(root.children.map { $0.getWeight(.h) }, [100, 200, 300])
        assertNil(w2.placementBeforeNativeFullscreen)
    }

    @Test func testFlattenedParentIsRecreated() async throws {
        TestWindow.new(id: 1, parent: root)
        let accordion = TilingContainer(parent: root, adaptiveWeight: 3, .v, .accordion, index: INDEX_BIND_LAST)
        let w2 = TestWindow.new(id: 2, parent: accordion)
        TestWindow.new(id: 3, parent: accordion)
        TestWindow.new(id: 4, parent: root)
        let before = root.layoutDescription

        try await setFullscreen(w2, true)
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(3), .window(4)]))
        try await setFullscreen(w2, false)

        assertEquals(root.layoutDescription, before)
        assertEquals(root.children.map { $0.getWeight(.h) }, [1, 3, 1])
    }

    @Test func testSiblingAbsorbedByRootIsRecreated() async throws {
        let w1 = TestWindow.new(id: 1, parent: root)
        let v = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        let w2 = TestWindow.new(id: 2, parent: v)
        TestWindow.new(id: 3, parent: v)
        let before = root.layoutDescription

        try await setFullscreen(w1, true)
        assertEquals(root.layoutDescription, .v_tiles([.window(2), .window(3)]))
        try await setFullscreen(w2, true)
        try await setFullscreen(w1, false)
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(3)]))
        try await setFullscreen(w2, false)

        assertEquals(root.layoutDescription, before)
    }

    @Test func testLayoutChangedWhileFullscreen() async throws {
        let w1 = TestWindow.new(id: 1, parent: root)
        let w2 = TestWindow.new(id: 2, parent: root)
        TestWindow.new(id: 3, parent: root)

        try await setFullscreen(w2, true)
        w1.unbindFromParent()
        TestWindow.new(id: 4, parent: root)
        try await setFullscreen(w2, false)

        assertEquals(root.layoutDescription, .h_tiles([.window(2), .window(3), .window(4)]))
    }

    @Test func testEnteredByCommandBeforeMacosReportsTheState() async throws {
        let w1 = TestWindow.new(id: 1, parent: root)
        TestWindow.new(id: 2, parent: root)
        TestWindow.new(id: 3, parent: root)

        w1.bindAsMacosNativeFullscreenWindow(to: workspace) // What macos-native-fullscreen does
        try await normalizeLayoutReason()
        assertTrue(w1.parent === workspace.macOsNativeFullscreenWindowsContainer)
        try await setFullscreen(w1, true)
        assertEquals(w1.layoutReason, .macos(prevParentKind: .tilingContainer))
        try await setFullscreen(w1, false)

        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(2), .window(3)]))
    }

    @Test func testFallbackIfNeighborsAreGone() async throws {
        let w1 = TestWindow.new(id: 1, parent: root)
        let w2 = TestWindow.new(id: 2, parent: root)

        try await setFullscreen(w1, true)
        w2.unbindFromParent()
        TestWindow.new(id: 3, parent: root)
        try await setFullscreen(w1, false)

        assertEquals(root.layoutDescription, .h_tiles([.window(3), .window(1)]))
    }

    @Test func testFloatingWindowStaysFloating() async throws {
        let w1 = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)
        w1.bindAsMacosNativeFullscreenWindow(to: workspace)
        try await setFullscreen(w1, true)
        try await setFullscreen(w1, false)
        assertTrue(w1.isFloating)
    }

    /// macOS doesn't report windows of the desktop while the fullscreen Space is active
    private func setFullscreenOnSeparateSpace(_ window: TestWindow, _ value: Bool) async throws {
        workspace.normalizeContainers()
        if value {
            try await setFullscreen(window, true)
            for sibling in root.allLeafWindowsRecursive { sibling.lifeStatus = .invisible }
            workspace.normalizeContainers()
            try await workspace.layoutWorkspace()
        } else {
            window.isMacosFullscreenForTest = false
            try await normalizeLayoutReason()
            try await workspace.layoutWorkspace() // The desktop isn't active yet
            for sibling in root.allLeafWindowsRecursive { sibling.lifeStatus = .alive }
            workspace.normalizeContainers()
            try await workspace.layoutWorkspace()
        }
    }

    @Test(arguments: [true, false])
    func testInvisibleSiblings(flatten: Bool) async throws {
        config.enableNormalizationFlattenContainers = flatten
        config.enableNormalizationOppositeOrientationForNestedContainers = flatten
        let w1 = TestWindow.new(id: 1, parent: root)
        let v = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        let w2 = TestWindow.new(id: 2, parent: v)
        let w3 = TestWindow.new(id: 3, parent: v)
        let w4 = TestWindow.new(id: 4, parent: v)
        let accordion = TilingContainer(parent: root, adaptiveWeight: 1, .v, .accordion, index: INDEX_BIND_LAST)
        let w5 = TestWindow.new(id: 5, parent: accordion)
        let w6 = TestWindow.new(id: 6, parent: accordion)
        workspace.normalizeContainers()
        try await workspace.layoutWorkspace()
        let before = root.layoutDescription
        let hWeights = root.children.map { $0.getWeight(.h) }
        let vWeights = [w2, w3, w4].map { $0.getWeight(.v) }

        for window in [w1, w2, w3, w4, w5, w6] {
            try await setFullscreenOnSeparateSpace(window, true)
            assertTrue(window.parent === workspace.macOsNativeFullscreenWindowsContainer)
            try await setFullscreenOnSeparateSpace(window, false)
            assertEquals(root.layoutDescription, before)
            assertEquals(root.children.map { $0.getWeight(.h).rounded() }, hWeights.map { $0.rounded() })
            assertEquals([w2, w3, w4].map { $0.getWeight(.v).rounded() }, vWeights.map { $0.rounded() })
        }
    }

    @Test(arguments: [true, false])
    func testLonelyWindowInNestedContainer(hasNeighbor: Bool) async throws {
        config.enableNormalizationFlattenContainers = false
        config.enableNormalizationOppositeOrientationForNestedContainers = false
        if hasNeighbor { TestWindow.new(id: 1, parent: root) }
        let accordion = TilingContainer(parent: root, adaptiveWeight: 1, .v, .accordion, index: INDEX_BIND_LAST)
        let w2 = TestWindow.new(id: 2, parent: accordion)
        let before = root.layoutDescription

        try await setFullscreenOnSeparateSpace(w2, true)
        try await setFullscreenOnSeparateSpace(w2, false)

        assertEquals(root.layoutDescription, before)
    }
}
