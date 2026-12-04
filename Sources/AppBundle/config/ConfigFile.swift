import Common
import Foundation

// HydroSpace reads its own config first, but stays compatible with AeroSpace configs.
// If both a HydroSpace and an AeroSpace config exist, they are merged and the HydroSpace config takes priority.
// See mergeConfigTables
let configDotfileName = ".hydrospace.toml"
let legacyConfigDotfileName = ".aerospace.toml"

func findCustomConfigUrl() -> ConfigFile {
    let xdgConfigHome = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(filePath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/")
    let home = FileManager.default.homeDirectoryForCurrentUser
    if let configLocation = serverArgs.configLocation {
        return resolveConfigFile(primaryCandidates: [URL(filePath: configLocation)], legacyCandidates: [])
    }
    return resolveConfigFile(
        primaryCandidates: [
            home.appending(path: configDotfileName),
            xdgConfigHome.appending(path: "hydrospace").appending(path: "hydrospace.toml"),
        ],
        legacyCandidates: [
            home.appending(path: legacyConfigDotfileName),
            xdgConfigHome.appending(path: "aerospace").appending(path: "aerospace.toml"),
        ],
    )
}

func resolveConfigFile(
    primaryCandidates: [URL],
    legacyCandidates: [URL],
    fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
) -> ConfigFile {
    let primary = primaryCandidates.filter(fileExists)
    let legacy = legacyCandidates.filter(fileExists)
    if primary.count > 1 || legacy.count > 1 {
        return .ambiguousConfigError((primary.count > 1 ? primary : []) + (legacy.count > 1 ? legacy : []))
    }
    return switch (primary.first, legacy.first) {
        case (let primary?, let legacy?): .merged(primary: primary, legacy: legacy)
        case (let primary?, nil): .file(primary)
        case (nil, let legacy?): .file(legacy)
        case (nil, nil): .noCustomConfigExists
    }
}

enum ConfigFile: Equatable {
    case file(URL)
    /// HydroSpace config (`primary`) merged on top of an AeroSpace config (`legacy`). `primary` wins
    case merged(primary: URL, legacy: URL)
    case ambiguousConfigError(_ candidates: [URL])
    case noCustomConfigExists

    var urlOrNil: URL? {
        return switch self {
            case .file(let url): url
            case .merged(let primary, _): primary
            case .ambiguousConfigError, .noCustomConfigExists: nil
        }
    }

    var allUrls: [URL] {
        return switch self {
            case .file(let url): [url]
            case .merged(let primary, let legacy): [primary, legacy]
            case .ambiguousConfigError, .noCustomConfigExists: []
        }
    }
}

/// Deep merge of two TOML tables. Nested tables are merged key by key (e.g. `[mode.main.binding]`
/// entries from both files are kept). For any other value (scalars and arrays, e.g. `on-window-detected`)
/// the value from `override` replaces the one from `base`
func mergeConfigTables(_ base: OrderedJson.JsonDict, overriddenBy override: OrderedJson.JsonDict) -> OrderedJson.JsonDict {
    var result = base
    for (key, value) in override {
        if case .dict(let baseDict)? = result[key], case .dict(let overrideDict) = value {
            result[key] = .dict(mergeConfigTables(baseDict, overriddenBy: overrideDict))
        } else {
            result[key] = value
        }
    }
    return result
}
