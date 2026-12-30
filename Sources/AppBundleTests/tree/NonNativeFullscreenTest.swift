@testable import AppBundle
import AppKit
import Common
import Testing

@MainActor @Suite(.serializedGlobally) struct NonNativeFullscreenTest {
    private typealias Shape = NonNativeFullscreenTracker.Shape
    private typealias Update = NonNativeFullscreenTracker.Update

    init() { setUpWorkspacesForTests() }

    @Test func testShape() {
        func shape(_ isStandard: Bool, _ hasCloseButton: Bool, _ width: CGFloat) -> Shape {
            Shape(
                hasStandardSubrole: isStandard,
                hasCloseButton: hasCloseButton,
                size: CGSize(width: width, height: 1169),
                monitorSizes: [CGSize(width: 1800, height: 1169)],
            )
        }
        assertEquals(shape(true, true, 1800), .standard)
        assertEquals(shape(false, false, 1800), .fullscreen)
        assertEquals(shape(false, false, 300), .other) // Tooltip
        assertEquals(shape(false, true, 1800), .other)
    }

    @Test func testEnterAndExit() {
        var tracker = NonNativeFullscreenTracker()
        assertEquals(tracker.update([1: .standard, 2: .standard], mayBeIncomplete: false, now: .now), Update())
        assertEquals(
            tracker.update([3: .fullscreen, 2: .standard], mayBeIncomplete: false, now: .now),
            Update(replacement: .init(old: 1, new: 3)),
        )
        assertTrue(tracker.isFullscreen(3))
        assertEquals(
            tracker.update([4: .standard, 2: .standard], mayBeIncomplete: false, now: .now),
            Update(replacement: .init(old: 3, new: 4)),
        )
        assertEquals(tracker.isFullscreen(4), false)
    }

    @Test func testReplacementIsReportedLater() {
        var tracker = NonNativeFullscreenTracker()
        let now = Date.now
        _ = tracker.update([1: .standard], mayBeIncomplete: false, now: now)
        assertEquals(tracker.update([:], mayBeIncomplete: true, now: now), Update(held: [1]))
        // The new window is reported, but it isn't ready
        assertEquals(tracker.update([2: nil], mayBeIncomplete: true, now: now + 0.01), Update(held: [1]))
        assertEquals(
            tracker.update([2: .fullscreen], mayBeIncomplete: false, now: now + 0.02),
            Update(replacement: .init(old: 1, new: 2)),
        )
    }

    @Test func testDestroyedWindowIsStillReported() {
        var tracker = NonNativeFullscreenTracker()
        _ = tracker.update([1: .standard], mayBeIncomplete: false, now: .now)
        assertEquals(
            tracker.update([1: nil, 2: .fullscreen], mayBeIncomplete: false, now: .now),
            Update(replacement: .init(old: 1, new: 2)),
        )
    }

    @Test func testClosedWindowIsNotHeldForever() {
        var tracker = NonNativeFullscreenTracker()
        let now = Date.now
        _ = tracker.update([1: .standard, 2: .standard], mayBeIncomplete: false, now: now)
        assertEquals(tracker.update([2: .standard], mayBeIncomplete: false, now: now), Update())
        assertEquals(tracker.update([:], mayBeIncomplete: true, now: now), Update(held: [2]))
        assertEquals(tracker.update([:], mayBeIncomplete: true, now: now + 2), Update())
        assertEquals(tracker.update([3: .fullscreen], mayBeIncomplete: false, now: now + 3), Update())
    }

    @Test func testUnrelatedWindowsAreNotReplacements() {
        var tracker = NonNativeFullscreenTracker()
        _ = tracker.update([1: .standard], mayBeIncomplete: false, now: .now)
        assertEquals(tracker.update([2: .standard], mayBeIncomplete: false, now: .now), Update())
        assertEquals(tracker.update([3: .other], mayBeIncomplete: false, now: .now), Update())
    }

    @Test func testFullscreenWindowSurvivesResolutionChange() {
        var tracker = NonNativeFullscreenTracker()
        _ = tracker.update([1: .standard], mayBeIncomplete: false, now: .now)
        _ = tracker.update([2: .fullscreen], mayBeIncomplete: false, now: .now)
        _ = tracker.update([2: .other], mayBeIncomplete: false, now: .now)
        assertTrue(tracker.isFullscreen(2))
    }

    @Test func testFullscreenWindowCoversMonitorAndKeepsItsPlace() async throws {
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        let root = workspace.rootTilingContainer
        TestWindow.new(id: 1, parent: root)
        let window = TestWindow.new(id: 2, parent: root)
        TestWindow.new(id: 3, parent: root)
        try await workspace.layoutWorkspace()
        let tiledRect = try await window.getAxRect(.cancellable)

        window.isNonNativeFullscreen = true
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.cancellable)?.size, workspace.workspaceMonitorInfo.rect.size)

        window.isNonNativeFullscreen = false
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.cancellable)?.size, tiledRect?.size)
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(2), .window(3)]))
    }
}
