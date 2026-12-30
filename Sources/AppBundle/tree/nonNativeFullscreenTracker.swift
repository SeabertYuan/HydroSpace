import Common
import CoreGraphics
import Foundation

/// HydroSpace: Firefox with `full-screen-api.macos-native-full-screen = false` destroys its window and creates a new one
/// every time it enters or exits fullscreen. The new window has a new native window id, so it would be treated as a newly
/// opened window, and the place in the tree would be lost. The tracker finds which window replaces which
struct NonNativeFullscreenTracker {
    enum Shape: Equatable {
        case standard
        case fullscreen
        /// Picture in Picture, dialogs, tooltips, etc.
        case other

        init(hasStandardSubrole: Bool, hasCloseButton: Bool, size: CGSize, monitorSizes: [CGSize]) {
            self = switch true {
                case hasStandardSubrole && hasCloseButton: .standard
                // Only the size is checked, because windows of invisible workspaces are moved to the corner of the monitor
                case !hasStandardSubrole && !hasCloseButton && monitorSizes.contains(size): .fullscreen
                default: .other
            }
        }
    }

    struct Replacement: Equatable {
        let old: UInt32
        let new: UInt32
    }

    struct Update: Equatable {
        var replacement: Replacement? = nil
        /// Windows that are gone, but their replacement might not be reported yet
        var held: Set<UInt32> = []
    }

    /// The replacement is normally reported within milliseconds
    private static let maxHoldDuration: TimeInterval = 1

    private var shapes: [UInt32: Shape] = [:]
    private var goneSince: [UInt32: Date] = [:]

    func isFullscreen(_ id: UInt32) -> Bool { shapes[id] == .fullscreen }

    /// - Parameters:
    ///   - reported: nil shape means that the attributes of the window can't be read (e.g. the window is being destroyed)
    ///   - mayBeIncomplete: the app is in the middle of re-creating its windows
    mutating func update(_ reported: [UInt32: Shape?], mayBeIncomplete: Bool, now: Date) -> Update {
        var result = Update()
        let unreadable = Set(shapes.keys.filter { reported[$0] == .some(nil) })
        let gone = Set(shapes.keys.filter { reported[$0] == nil })
        let appeared = reported.compactMapValues { $0 }.filter { shapes[$0.key] == nil }

        func replacement(from oldShape: Shape, to newShape: Shape) -> Replacement? {
            guard let old = gone.union(unreadable).filter({ shapes[$0] == oldShape }).singleOrNil(),
                  let new = appeared.filter({ $0.value == newShape }).singleOrNil()?.key else { return nil }
            return Replacement(old: old, new: new)
        }
        result.replacement = replacement(from: .standard, to: .fullscreen) ?? replacement(from: .fullscreen, to: .standard)

        for id in gone where id != result.replacement?.old && shapes[id] != .other {
            let since = goneSince[id] ?? now
            goneSince[id] = since
            if mayBeIncomplete && now.timeIntervalSince(since) < Self.maxHoldDuration { result.held.insert(id) }
        }
        shapes = shapes.filter { (id, _) in id != result.replacement?.old && (!gone.contains(id) || result.held.contains(id)) }
        for (id, shape) in reported {
            guard let shape, id != result.replacement?.old else { continue }
            // The resolution of the monitor may change while the window is fullscreen
            if shapes[id] == .fullscreen && shape != .standard { continue }
            shapes[id] = shape
        }
        goneSince = goneSince.filter { result.held.contains($0.key) }
        return result
    }
}
