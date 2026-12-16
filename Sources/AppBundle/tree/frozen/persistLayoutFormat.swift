import AppKit
import Common

// HydroSpace: the on-disk format of persist-layout. See dev-docs/hydrospace-persist-layout.md

/// The content of layout.json
struct PersistedLayout: Sendable, Equatable {
    static let currentVersion = 1

    // periphery:ignore - Codable
    var version: Int = currentVersion
    /// kern.boottime. Window ids and pids are only meaningful within the same boot
    var bootTime: Int?
    // periphery:ignore - Codable
    var savedAt: Date
    /// "termination" or "periodic". Informational
    var reason: String
    /// Informational
    // periphery:ignore - Codable
    var hydrospaceVersion: String = "\(hydroSpaceAppVersion) \(gitHash)"
    var apps: [PersistedApp]
    /// Maps the window ids of ``world`` (OpaqueWindowId of the session that saved the file) to native window ids
    var windows: [PersistedWindowRef]
    var world: FrozenWorld

    /// The layout without the informational fields. Used to skip writing an unchanged layout
    var content: PersistedLayout {
        var result = self
        result.savedAt = .distantPast
        result.reason = ""
        return result
    }
}

struct PersistedApp: Codable, Sendable, Equatable {
    let pid: Int32
    let bundleId: String?
    /// NSRunningApplication.launchDate (seconds since 1970). Protects against pid reuse
    let launchDate: Double?
}

struct PersistedWindowRef: Codable, Sendable, Equatable {
    /// The OpaqueWindowId in ``PersistedLayout/world``
    let id: OpaqueWindowId
    let pid: Int32
    /// CGWindowID
    let windowId: UInt32
}

enum PersistedLayoutDecodingError: Error, CustomStringConvertible {
    case unsupportedVersion(Int?)
    case corrupt(String)

    var description: String {
        switch self {
            case .unsupportedVersion(let version): "unsupported version \(version.map(String.init) ?? "nil") (supported: \(PersistedLayout.currentVersion))"
            case .corrupt(let message): "corrupt file: \(message)"
        }
    }
}

func encodePersistedLayout(_ layout: PersistedLayout) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return try encoder.encode(layout)
}

func decodePersistedLayout(_ data: Data) -> Result<PersistedLayout, PersistedLayoutDecodingError> {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    // Check the version first, so that a future format is reported as such and not as a corrupt file
    struct Header: Decodable { let version: Int? }
    guard let header = try? decoder.decode(Header.self, from: data) else {
        return .failure(.corrupt("not a JSON object"))
    }
    guard header.version == PersistedLayout.currentVersion else {
        return .failure(.unsupportedVersion(header.version))
    }
    do {
        return .success(try decoder.decode(PersistedLayout.self, from: data))
    } catch {
        return .failure(.corrupt("\(error)"))
    }
}

extension PersistedLayout: Codable {}

// MARK: - FrozenWorld

extension FrozenWorld: Codable {
    private enum CodingKeys: String, CodingKey {
        case monitors, scratchpad, macosMinimized, focusedWorkspace, focusedWindow, prevFocusedWorkspace
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let monitors = try c.decode([FrozenMonitor].self, forKey: .monitors)
        let hiddenScratchpadWindows = try c.decodeIfPresent([FrozenWindow].self, forKey: .scratchpad) ?? []
        let macosMinimizedWindows = try c.decodeIfPresent([FrozenWindow].self, forKey: .macosMinimized) ?? []
        let windowIds = monitors.flatMap(\.workspaces).flatMap(\.allWindows) + hiddenScratchpadWindows + macosMinimizedWindows
        self.init(monitors: monitors, windowIds: windowIds.map(\.id).toSet())
        self.hiddenScratchpadWindows = hiddenScratchpadWindows
        self.macosMinimizedWindows = macosMinimizedWindows
        focusedWorkspace = try c.decodeIfPresent(String.self, forKey: .focusedWorkspace)
        focusedWindow = try c.decodeIfPresent(OpaqueWindowId.self, forKey: .focusedWindow)
        prevFocusedWorkspace = try c.decodeIfPresent(String.self, forKey: .prevFocusedWorkspace)
    }

    /// `scratchpadWindows` and `stickyOverrides` (closedWindowsCache) aren't encoded. ``FrozenWindow`` has the same info
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(monitors, forKey: .monitors)
        try c.encode(hiddenScratchpadWindows, forKey: .scratchpad)
        try c.encode(macosMinimizedWindows, forKey: .macosMinimized)
        try c.encodeIfPresent(focusedWorkspace, forKey: .focusedWorkspace)
        try c.encodeIfPresent(focusedWindow, forKey: .focusedWindow)
        try c.encodeIfPresent(prevFocusedWorkspace, forKey: .prevFocusedWorkspace)
    }
}

extension FrozenMonitor: Codable {
    private enum CodingKeys: String, CodingKey {
        case displayId, name, topLeftX, topLeftY, visibleWorkspace, workspaces
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            visibleWorkspace: try c.decode(String.self, forKey: .visibleWorkspace),
            topLeftCorner: Point(x: try c.decode(CGFloat.self, forKey: .topLeftX), y: try c.decode(CGFloat.self, forKey: .topLeftY)),
            workspaces: try c.decode([FrozenWorkspace].self, forKey: .workspaces),
            displayId: try c.decodeIfPresent(UInt32.self, forKey: .displayId),
            name: try c.decodeIfPresent(String.self, forKey: .name),
        )
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(displayId, forKey: .displayId)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(topLeftCorner.x, forKey: .topLeftX)
        try c.encode(topLeftCorner.y, forKey: .topLeftY)
        try c.encode(visibleWorkspace, forKey: .visibleWorkspace)
        try c.encode(workspaces, forKey: .workspaces)
    }
}

extension FrozenWorkspace: Codable {
    private enum CodingKeys: String, CodingKey {
        case name, root, floating, macosHiddenApp, macosFullscreen, mru
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try c.decode(String.self, forKey: .name),
            rootTilingNode: try c.decode(FrozenContainer.self, forKey: .root),
            floatingWindows: try c.decodeIfPresent([FrozenWindow].self, forKey: .floating) ?? [],
            macosHiddenAppWindows: try c.decodeIfPresent([FrozenWindow].self, forKey: .macosHiddenApp) ?? [],
            macosFullscreenWindows: try c.decodeIfPresent([FrozenWindow].self, forKey: .macosFullscreen) ?? [],
            mru: try c.decodeIfPresent([OpaqueWindowId].self, forKey: .mru) ?? [],
        )
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(rootTilingNode, forKey: .root)
        try c.encode(floatingWindows, forKey: .floating)
        try c.encode(macosHiddenAppWindows, forKey: .macosHiddenApp)
        try c.encode(macosFullscreenWindows, forKey: .macosFullscreen)
        try c.encode(mru, forKey: .mru)
    }

    var allWindows: [FrozenWindow] { rootTilingNode.allWindows + floatingWindows + macosHiddenAppWindows + macosFullscreenWindows }
}

extension FrozenContainer: Codable {
    private enum CodingKeys: String, CodingKey {
        case layout, orientation, weight, children
    }

    init(children: [FrozenTreeNode], layout: Layout, orientation: Orientation, weight: CGFloat) {
        self.children = children
        self.layout = layout
        self.orientation = orientation
        self.weight = weight
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let layoutString = try c.decode(String.self, forKey: .layout)
        guard let layout = Layout(rawValue: layoutString) else {
            throw DecodingError.dataCorruptedError(forKey: .layout, in: c, debugDescription: "Unknown layout \(layoutString)")
        }
        let orientation: Orientation = switch try c.decode(String.self, forKey: .orientation) {
            case "h": .h
            case "v": .v
            case let other: throw DecodingError.dataCorruptedError(forKey: .orientation, in: c, debugDescription: "Unknown orientation \(other)")
        }
        self.init(
            children: try c.decode([FrozenTreeNode].self, forKey: .children),
            layout: layout,
            orientation: orientation,
            weight: try c.decode(CGFloat.self, forKey: .weight),
        )
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(layout.rawValue, forKey: .layout)
        try c.encode(orientation == .h ? "h" : "v", forKey: .orientation)
        try c.encode(weight, forKey: .weight)
        try c.encode(children, forKey: .children)
    }

    var allWindows: [FrozenWindow] {
        children.flatMap { child -> [FrozenWindow] in
            switch child {
                case .window(let w): [w]
                case .container(let c): c.allWindows
            }
        }
    }
}

extension FrozenTreeNode: Codable {
    private enum CodingKeys: String, CodingKey {
        case window, container
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let window = try c.decodeIfPresent(FrozenWindow.self, forKey: .window) {
            self = .window(window)
        } else if let container = try c.decodeIfPresent(FrozenContainer.self, forKey: .container) {
            self = .container(container)
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Expected 'window' or 'container'"))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
            case .window(let window): try c.encode(window, forKey: .window)
            case .container(let container): try c.encode(container, forKey: .container)
        }
    }
}

extension FrozenWindow: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, weight, lastFloatingSize, floatingGeometry, fullscreen, noOuterGapsInFullscreen, scratchpad, sticky, macosPrevParent
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(OpaqueWindowId.self, forKey: .id), weight: try c.decodeIfPresent(CGFloat.self, forKey: .weight) ?? 1)
        lastFloatingSize = try c.decodeIfPresent(PersistedSize.self, forKey: .lastFloatingSize)?.cgSize
        floatingGeometry = try c.decodeIfPresent(FrozenFloatingGeometry.self, forKey: .floatingGeometry)
        isFullscreen = try c.decodeIfPresent(Bool.self, forKey: .fullscreen) ?? false
        noOuterGapsInFullscreen = try c.decodeIfPresent(Bool.self, forKey: .noOuterGapsInFullscreen) ?? false
        scratchpadState = switch try c.decodeIfPresent(String.self, forKey: .scratchpad) {
            case "fresh": .fresh
            case "changed": .changed
            case nil: nil
            case let other?: throw DecodingError.dataCorruptedError(forKey: .scratchpad, in: c, debugDescription: "Unknown scratchpad state \(other)")
        }
        stickyOverride = try c.decodeIfPresent(Bool.self, forKey: .sticky)
        macosPrevParentKind = try c.decodeIfPresent(String.self, forKey: .macosPrevParent).flatMap(WindowParentCases.Kind.init(persistedName:))
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(weight, forKey: .weight)
        try c.encodeIfPresent(lastFloatingSize.map(PersistedSize.init), forKey: .lastFloatingSize)
        try c.encodeIfPresent(floatingGeometry, forKey: .floatingGeometry)
        if isFullscreen { try c.encode(true, forKey: .fullscreen) }
        if noOuterGapsInFullscreen { try c.encode(true, forKey: .noOuterGapsInFullscreen) }
        try c.encodeIfPresent(scratchpadState.map { $0 == .fresh ? "fresh" : "changed" }, forKey: .scratchpad)
        try c.encodeIfPresent(stickyOverride, forKey: .sticky)
        try c.encodeIfPresent(macosPrevParentKind?.persistedName, forKey: .macosPrevParent)
    }
}

extension FrozenFloatingGeometry: Codable {
    private enum CodingKeys: String, CodingKey {
        case x, y, width, height
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let width = try c.decodeIfPresent(CGFloat.self, forKey: .width)
        let height = try c.decodeIfPresent(CGFloat.self, forKey: .height)
        self.init(
            x: try c.decode(CGFloat.self, forKey: .x),
            y: try c.decode(CGFloat.self, forKey: .y),
            size: width.flatMap { width in height.map { CGSize(width: width, height: $0) } },
        )
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encodeIfPresent(size?.width, forKey: .width)
        try c.encodeIfPresent(size?.height, forKey: .height)
    }
}

private struct PersistedSize: Codable {
    let width: CGFloat
    let height: CGFloat

    init(_ size: CGSize) {
        width = size.width
        height = size.height
    }

    var cgSize: CGSize { CGSize(width: width, height: height) }
}

extension WindowParentCases.Kind {
    fileprivate var persistedName: String {
        switch self {
            case .tilingContainer: "tiling"
            case .floatingWindowsContainer: "floating"
            case .macosMinimizedWindowsContainer: "macosMinimized"
            case .macosHiddenAppsWindowsContainer: "macosHiddenApp"
            case .macosFullscreenWindowsContainer: "macosFullscreen"
            case .macosPopupWindowsContainer: "macosPopup"
            case .scratchpadWindowsContainer: "scratchpad"
        }
    }

    fileprivate init?(persistedName: String) {
        switch persistedName {
            case "tiling": self = .tilingContainer
            case "floating": self = .floatingWindowsContainer
            case "macosMinimized": self = .macosMinimizedWindowsContainer
            case "macosHiddenApp": self = .macosHiddenAppsWindowsContainer
            case "macosFullscreen": self = .macosFullscreenWindowsContainer
            case "macosPopup": self = .macosPopupWindowsContainer
            case "scratchpad": self = .scratchpadWindowsContainer
            default: return nil
        }
    }
}
