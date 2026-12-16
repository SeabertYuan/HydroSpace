@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WorkspaceTest {
    init() { setUpWorkspacesForTests() }

    @Test func testGarbageCollectedWorkspaceIsUnbound() {
        let garbage = Workspace.get(byName: "a")
        Workspace.garbageCollectUnusedWorkspaces()
        #expect(garbage.parent == nil)
        #expect(Workspace.get(byName: "a") !== garbage)
    }

    @Test func testHideLoopSurvivesWorkspaceGarbageCollectionDuringSuspension() async throws {
        let first = Workspace.get(byName: "a")
        let garbage = Workspace.get(byName: "b")
        let window = TestWindow.new(id: 1, parent: first.rootTilingContainer)
        var hidden: [Window] = []
        try await hideInvisibleWorkspaceWindows(monitorToOptimalHideCorner: [:]) { window, _ in
            // A refresh can run while hideInCorner awaits AX. The outer loop still holds its Workspace.all snapshot.
            await Task.yield()
            Workspace.garbageCollectUnusedWorkspaces()
            hidden.append(window)
        }
        #expect(hidden.count == 1)
        #expect(hidden.first === window)
        #expect(garbage.parent == nil)
    }

    @Test func testHideLoopDoesNotHideWorkspaceMadeVisibleDuringSuspension() async throws {
        let workspace = Workspace.get(byName: "a")
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        var hidden: [Window] = []
        try await hideInvisibleWorkspaceWindows(monitorToOptimalHideCorner: [:]) { window, _ in
            await Task.yield()
            #expect(workspace.focusWorkspace())
            hidden.append(window)
        }
        #expect(hidden.count == 1)
        #expect(hidden.first === first)
    }

    @Test func testHideLoopDoesNotHideWindowMovedDuringSuspension() async throws {
        let workspace = Workspace.get(byName: "a")
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let moved = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        var hidden: [Window] = []
        try await hideInvisibleWorkspaceWindows(monitorToOptimalHideCorner: [:]) { window, _ in
            await Task.yield()
            moved.bind(to: globalFocus.workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            hidden.append(window)
        }
        #expect(hidden.count == 1)
        #expect(hidden.first === first)
    }

    @Test func testCancelledHideLoopDoesNotContinueWithStaleSnapshot() async throws {
        let workspace = Workspace.get(byName: "a")
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        let task = Task.startUnstructured { @MainActor in
            var hidden = 0
            do {
                try await hideInvisibleWorkspaceWindows(monitorToOptimalHideCorner: [:]) { _, _ in
                    hidden += 1
                    // A hotkey cancels a heavy refresh while an AX call is suspended.
                    unsafe withUnsafeCurrentTask { unsafe $0?.cancel() }
                    await Task.yield()
                }
                Issue.record("The stale refresh must stop after cancellation")
            } catch is CancellationError {
                #expect(hidden == 1)
            }
        }
        try await task.value
    }

    @Test func testGarbageCollectAndForceAssignDontDuplicateWorkspaces() {
        config.workspaceToMonitorForceAssignment = ["a": [.main]]
        for _ in 1 ... 3 {
            Workspace.garbageCollectUnusedWorkspaces()
            Workspace.forceAssignWorkspaces()
        }
        let container = mainMonitorInfo.toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate()
        #expect(container.children.filterIsInstance(of: Workspace.self).count { $0.name == "a" } == 1)
    }

    @Test func testUpdateTrayTextAfterGarbageCollection() {
        _ = Workspace.get(byName: "a")
        Workspace.garbageCollectUnusedWorkspaces()
        #expect(Workspace.get(byName: "a").focusWorkspace())
        updateTrayText()
        #expect(mainMonitorInfo.visibleWorkspace === globalFocus.workspace)
    }
}
