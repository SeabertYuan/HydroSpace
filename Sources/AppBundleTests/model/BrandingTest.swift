import Common
import Foundation
import Testing

struct BrandingTest {
    @Test func testAppAndSocketIdentities() {
        assertEquals(stableHydroSpaceAppId, "io.github.seabertyuan.hydrospace")
        #if DEBUG
            assertEquals(hydroSpaceAppId, "io.github.seabertyuan.hydrospace.debug")
            assertEquals(hydroSpaceAppName, "HydroSpace-Debug")
        #else
            assertEquals(hydroSpaceAppId, stableHydroSpaceAppId)
            assertEquals(hydroSpaceAppName, "HydroSpace")
        #endif
        assertEquals(socketPath, "/tmp/\(hydroSpaceAppId)-\(NSUserName()).sock")
    }

    @Test func testCallbackEnvironmentNames() {
        assertEquals(HYDROSPACE_WINDOW_ID, "HYDROSPACE_WINDOW_ID")
        assertEquals(HYDROSPACE_WORKSPACE, "HYDROSPACE_WORKSPACE")
        assertEquals(HYDROSPACE_FOCUSED_WORKSPACE, "HYDROSPACE_FOCUSED_WORKSPACE")
        assertEquals(HYDROSPACE_PREV_WORKSPACE, "HYDROSPACE_PREV_WORKSPACE")
    }
}
