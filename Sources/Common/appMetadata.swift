public let stableHydroSpaceAppId: String = "io.github.seabertyuan.hydrospace"
#if DEBUG
    public let hydroSpaceAppId: String = "io.github.seabertyuan.hydrospace.debug"
    public let hydroSpaceAppName: String = "HydroSpace-Debug"
#else
    public let hydroSpaceAppId: String = stableHydroSpaceAppId
    public let hydroSpaceAppName: String = "HydroSpace"
#endif
