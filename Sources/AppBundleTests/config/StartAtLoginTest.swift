@testable import AppBundle
import Testing

struct StartAtLoginTest {
    @Test func testIsStartedByNixOrLaunchd() {
        let app = "/Applications/HydroSpace.app"
        let nixApp = "/nix/store/0123456789abcdfghijklmnpqrsvwxyz-hydrospace-0.1.0/Applications/HydroSpace.app"
        assertEquals(isStartedByNixOrLaunchd(env: [:], bundlePath: app), false)
        assertEquals(isStartedByNixOrLaunchd(env: ["HYDROSPACE_LAUNCHD": "0"], bundlePath: app), false)
        assertEquals(isStartedByNixOrLaunchd(env: ["HYDROSPACE_LAUNCHD": "1"], bundlePath: app), true)
        assertEquals(isStartedByNixOrLaunchd(env: [:], bundlePath: nixApp), true)
    }
}
