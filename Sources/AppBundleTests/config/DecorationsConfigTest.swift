@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct DecorationsConfigTest {
    @Test func testDisabledByDefault() {
        assertEquals(defaultConfig.decorations, DecorationsConfig())
        assertEquals(defaultConfig.decorations.enabled, false)
        assertEquals(parseConfig("").config.decorations, DecorationsConfig())
    }

    @Test func testParseFullTable() {
        let result = parseConfig(
            """
            [decorations]
                enabled = true
                border-width = 3
                title-bar = 'normal'
                title-bar-height = 20
                font-size = 11
                font = 'Menlo'
                tabbed-stacked-bars = false
                show-container-layout-in-titles = false
                smart-borders = true
                floating-borders = false
            [decorations.colors]
                focused = { border = '#111111', background = '#222222', text = '#333333', indicator = '#444444', child-border = '#55555580' }
                unfocused = { background = '#123456' }
                focused-tab-title = { background = '#abcdef' }
            """,
        )
        assertEquals(result.errors, [])
        let d = result.config.decorations
        assertEquals(d.enabled, true)
        assertEquals(d.borderWidth, 3)
        assertEquals(d.titleBar, .normal)
        assertEquals(d.titleBarHeight, 20)
        assertEquals(d.fontSize, 11)
        assertEquals(d.font, "Menlo")
        assertEquals(d.tabbedStackedBars, false)
        assertEquals(d.showContainerLayoutInTitles, false)
        assertEquals(d.smartBorders, true)
        assertEquals(d.floatingBorders, false)
        assertEquals(
            d.colors.focused,
            DecorationColorSet(border: "#111111", background: "#222222", text: "#333333", indicator: "#444444", childBorder: "#55555580"),
        )
        // Unspecified keys fall back to i3 defaults. child-border follows background like in i3
        assertEquals(d.colors.unfocused.background, "#123456")
        assertEquals(d.colors.unfocused.childBorder, "#123456")
        assertEquals(d.colors.unfocused.text, DecorationColorSet.i3Unfocused.text)
        assertEquals(d.colors.focusedInactive, .i3FocusedInactive)
        assertEquals(d.colors.get(.focusedTabTitle).background, "#abcdef")
        assertEquals(DecorationColors().get(.focusedTabTitle), .i3FocusedInactive)
    }

    @Test func testDottedKeys() {
        let result = parseConfig(
            """
            decorations.enabled = true
            decorations.colors.focused.child-border = '#ff0000'
            """,
        )
        assertEquals(result.errors, [])
        assertEquals(result.config.decorations.enabled, true)
        assertEquals(result.config.decorations.colors.focused.childBorder, "#ff0000")
        assertEquals(result.config.decorations.colors.focused.background, DecorationColorSet.i3Focused.background)
    }

    @Test func testErrors() {
        let result = parseConfig(
            """
            [decorations]
                border-width = -1
                title-bar = 'pixel'
                title-bar-height = 0
                foo = 1
            [decorations.colors]
                focused = { border = 'red', text = '#12345' }
                bar = { border = '#ffffff' }
            """,
        )
        assertEquals(result.strErrors.sorted(), [
            "[ERROR] decorations.border-width: Must be a non-negative number",
            "[ERROR] decorations.colors.bar: Unknown key",
            "[ERROR] decorations.colors.focused.border: Can't parse color 'red'. Expected format: '#rrggbb' or '#rrggbbaa'",
            "[ERROR] decorations.colors.focused.text: Can't parse color '#12345'. Expected format: '#rrggbb' or '#rrggbbaa'",
            "[ERROR] decorations.foo: Unknown key",
            "[ERROR] decorations.title-bar-height: Must be a positive number",
            "[ERROR] decorations.title-bar: Can't parse title-bar 'pixel'. Possible values: none|normal",
        ])
    }

    @Test func testColorParsing() {
        assertEquals(DecorationColor(hex: "#ff8000"), DecorationColor(red: 255, green: 128, blue: 0, alpha: 255))
        assertEquals(DecorationColor(hex: "#FF800040"), DecorationColor(red: 255, green: 128, blue: 0, alpha: 64))
        assertNil(DecorationColor(hex: "ff8000"))
        assertNil(DecorationColor(hex: "#ff800"))
        assertNil(DecorationColor(hex: "#gg8000"))
        assertNil(DecorationColor(hex: "#+f8000"))
        assertEquals(DecorationColor(hex: "#0a0b0c")?.description, "#0a0b0c")
        assertEquals(DecorationColor(hex: "#0a0b0c0d")?.description, "#0a0b0c0d")
    }
}
