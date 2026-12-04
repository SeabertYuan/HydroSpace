@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct ConfigMergeTest {
    private let hydro = [URL(filePath: "/home/.hydrospace.toml"), URL(filePath: "/xdg/hydrospace/hydrospace.toml")]
    private let aero = [URL(filePath: "/home/.aerospace.toml"), URL(filePath: "/xdg/aerospace/aerospace.toml")]

    private func resolve(existing: Set<URL>) -> ConfigFile {
        resolveConfigFile(primaryCandidates: hydro, legacyCandidates: aero, fileExists: { existing.contains($0) })
    }

    @Test func testResolveConfigFile() {
        assertEquals(resolve(existing: []), .noCustomConfigExists)
        assertEquals(resolve(existing: [hydro[0]]), .file(hydro[0]))
        assertEquals(resolve(existing: [aero[1]]), .file(aero[1]))
        assertEquals(resolve(existing: [hydro[1], aero[0]]), .merged(primary: hydro[1], legacy: aero[0]))
        assertEquals(resolve(existing: [hydro[0], hydro[1], aero[0]]), .ambiguousConfigError(hydro))
        assertEquals(resolve(existing: [hydro[0], aero[0], aero[1]]), .ambiguousConfigError(aero))
    }

    @Test func testMergedConfigFileUrls() {
        let file: ConfigFile = .merged(primary: hydro[0], legacy: aero[0])
        assertEquals(file.urlOrNil, hydro[0])
        assertEquals(file.allUrls, [hydro[0], aero[0]])
    }

    @Test func testHydroSpaceConfigTakesPriority() {
        let result = parseConfig(layers: [
            ConfigLayer(
                path: "/home/.aerospace.toml",
                toml: """
                    config-version = 2
                    accordion-padding = 10
                    start-at-login = true
                    [gaps]
                        inner.horizontal = 5
                        inner.vertical = 5
                    [mode.main.binding]
                        alt-h = 'focus left'
                        alt-l = 'focus right'
                    """,
            ),
            ConfigLayer(
                path: "/home/.hydrospace.toml",
                toml: """
                    accordion-padding = 0
                    [gaps]
                        inner.vertical = 7
                    [mode.main.binding]
                        alt-l = 'focus down'
                        ctrl-a = 'focus parent'
                    """,
            ),
        ])
        assertEquals(result.errors, [])
        assertEquals(result.warnings, [])
        assertEquals(result.config.configVersion, ._2) // from AeroSpace config
        assertEquals(result.config.startAtLogin, true) // from AeroSpace config
        assertEquals(result.config.accordionPadding, 0) // HydroSpace overrides
        // Nested tables are merged key by key
        assertEquals(result.config.gaps.inner.horizontal, .constant(5))
        assertEquals(result.config.gaps.inner.vertical, .constant(7))
        let bindings = result.config.modes[mainModeId]?.bindings ?? [:]
        func commands(_ key: String) -> [String]? {
            bindings.values.first(where: { $0.descriptionWithKeyCode == key })?.commands.flatten().map { cmd in cmd.args.description }
        }
        assertEquals(bindings.count, 3)
        assertEquals(commands("alt-h"), ["focus left"])
        assertEquals(commands("alt-l"), ["focus down"]) // HydroSpace overrides
        assertEquals(commands("ctrl-a"), ["focus parent"]) // HydroSpace adds
    }

    @Test func testArraysAreReplacedNotConcatenated() {
        let result = parseConfig(layers: [
            ConfigLayer(path: nil, toml: "config-version = 2\nexec-on-workspace-change = ['a', 'b']"),
            ConfigLayer(path: nil, toml: "exec-on-workspace-change = ['c']"),
        ])
        assertEquals(result.errors, [])
        assertEquals(result.config.execOnWorkspaceChange, ["c"])
    }

    @Test func testTomlSyntaxErrorMentionsFileWhenMerging() {
        let result = parseConfig(layers: [
            ConfigLayer(path: "/home/.aerospace.toml", toml: "config-version = 2"),
            ConfigLayer(path: "/home/.hydrospace.toml", toml: "accordion-padding = = 1"),
        ])
        assertEquals(result.errors.count, 1)
        assertTrue(result.strErrors.first?.contains("'/home/.hydrospace.toml': ") == true)
        assertFalse(result.allowReloadConfig)
    }

    @Test func testMergeConfigTables() {
        let base: OrderedJson.JsonDict = ["a": .int(1), "t": .dict(["x": .int(1), "y": .int(2)]), "arr": .array([.int(1)])]
        let override: OrderedJson.JsonDict = ["b": .int(2), "t": .dict(["y": .int(3)]), "arr": .array([.int(2)])]
        assertEquals(
            mergeConfigTables(base, overriddenBy: override),
            ["a": .int(1), "t": .dict(["x": .int(1), "y": .int(3)]), "arr": .array([.int(2)]), "b": .int(2)],
        )
        // A table replaces a scalar and vice versa
        assertEquals(mergeConfigTables(["k": .int(1)], overriddenBy: ["k": .dict([:])]), ["k": .dict([:])])
        assertEquals(mergeConfigTables(["k": .dict([:])], overriddenBy: ["k": .int(1)]), ["k": .int(1)])
    }
}
