// HydroSpace: own bundle ids and app name, so that HydroSpace can be installed next to upstream AeroSpace.
// See dev-docs/hydrospace-nix-release.md. Keep in sync with xcode/project.yml and script/app-names.sh
public let stableAeroSpaceAppId: String = "io.github.seabertyuan.hydrospace"
#if DEBUG
    public let aeroSpaceAppId: String = "io.github.seabertyuan.hydrospace.debug"
    public let aeroSpaceAppName: String = "HydroSpace-Debug"
#else
    public let aeroSpaceAppId: String = stableAeroSpaceAppId
    public let aeroSpaceAppName: String = "HydroSpace"
#endif
