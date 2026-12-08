@testable import AppBundle
import AppKit
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct FirefoxExtensionWindowsTest {
    init() { setUpWorkspacesForTests() }

    // Detection-time classification is covered by axDumps/firefox_extension_popup_window_bitwarden.json5
    @Test func testTitle() {
        assertTrue(isFirefoxExtensionWindowTitle("Extension: (Bitwarden Password Manager) - Bitwarden"))
        assertFalse(isFirefoxExtensionWindowTitle("Mozilla Firefox"))
        assertFalse(isFirefoxExtensionWindowTitle(""))
        assertFalse(isFirefoxExtensionWindowTitle(nil))
        assertFalse(isFirefoxExtensionWindowTitle("Bitwarden Extension: (foo)"))
    }

    @Test func testFloatsOnceWhenTitleRevealsPopup() async throws {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer, rect: Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        window.lastFloatingSize = CGSize(width: 480, height: 570) // The size of the popup when it was detected
        window.floatsWhenTitleRevealsPopup = true

        // The title isn't known yet
        assertFalse(window.shouldFloatOnTitleChange("Mozilla Firefox"))
        assertTrue(window.floatsWhenTitleRevealsPopup)

        assertTrue(window.shouldFloatOnTitleChange("Extension: (Bitwarden Password Manager) - Bitwarden"))
        window.floatDetectedPopup()
        assertTrue(window.isFloating)
        assertEquals(workspace.floatingWindows.map(\.windowId), [1])
        // Centered on the monitor with its original size
        let rect = workspace.workspaceMonitorInfo.visibleRect
        assertEquals(
            try await window.getAxRect(.nonCancellable),
            Rect(topLeftX: rect.topLeftX + ((rect.width - 480) / 2).rounded(), topLeftY: rect.topLeftY + ((rect.height - 570) / 2).rounded(), width: 480, height: 570),
        )

        // Once. If the user tiles it back, it stays tiled
        assertFalse(window.shouldFloatOnTitleChange("Extension: (Bitwarden Password Manager) - Bitwarden"))
    }

    @Test func testLayoutCommandDisarms() async {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        assertTrue(window.focusWindow())
        window.floatsWhenTitleRevealsPopup = true
        _ = await parseCommand("layout tiling").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertFalse(window.floatsWhenTitleRevealsPopup)
        assertFalse(window.shouldFloatOnTitleChange("Extension: (Bitwarden Password Manager) - Bitwarden"))
    }

    @Test func testNotArmedForNonFirefoxOrFloatingWindows() async {
        let workspace = Workspace.get(byName: name)
        let tiled = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        await tiled.armFloatingByTitleIfNeeded(isFirefox: false)
        assertFalse(tiled.floatsWhenTitleRevealsPopup)

        let floating = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer)
        await floating.armFloatingByTitleIfNeeded(isFirefox: true)
        assertFalse(floating.floatsWhenTitleRevealsPopup)

        await tiled.armFloatingByTitleIfNeeded(isFirefox: true)
        assertTrue(tiled.floatsWhenTitleRevealsPopup)
    }

    @Test func testNotArmedWhenOnWindowDetectedRuleMatches() async {
        config.onWindowDetected = parseConfig(
            """
            [[on-window-detected]]
            if.app-id = 'bobko.AeroSpace.test-app'
            run = 'layout tiling'
            """,
        ).config.onWindowDetected
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        await window.armFloatingByTitleIfNeeded(isFirefox: true)
        assertFalse(window.floatsWhenTitleRevealsPopup)
    }
}
