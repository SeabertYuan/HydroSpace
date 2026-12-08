import AppKit
import Common

@MainActor private var pointToMonitor: [Point: Monitor] = [:]

final class Monitor: TreeNode, NonLeafTreeNodeObject {
    fileprivate var _info: MonitorInfo
    var info: MonitorInfo { _info }

    @MainActor fileprivate init(_ info: MonitorInfo) {
        self._info = info
        super.init(parent: NilTreeNode.instance, adaptiveWeight: 0, index: 0)
    }

    override func getWeight(_ targetOrientation: Orientation) -> CGFloat {
        info.visibleRectPaddedByOuterGaps.getDimension(targetOrientation)
    }

    override func setWeight(_ targetOrientation: Orientation, _ newValue: CGFloat) {
        die("It's not possible to change weight of Monitor")
    }

    @MainActor static var all: [Monitor] { Array(pointToMonitor.values) }
}

/// Set by ``rearrangeMonitors``, consumed by ``gcMonitors``
@MainActor private var monitorsWereRearranged = false
/// See ``isMonitorConfigurationChangedRecently``
@MainActor private var lastMonitorConfigurationChange: ContinuousClock.Instant? = nil

/// Floating windows that end up off-screen right after a monitor configuration change (e.g. their display was
/// unplugged, or the resolution became smaller) are moved back on-screen. Like i3's `floating_fix_coordinates`.
/// It's limited in time, because some apps hide their windows by moving them off-screen on purpose
@MainActor var isMonitorConfigurationChangedRecently: Bool {
    guard let lastMonitorConfigurationChange else { return false }
    return ContinuousClock.now - lastMonitorConfigurationChange < .seconds(10)
}

@MainActor func resetMonitorConfigurationChangeForTests() {
    check(isUnitTest)
    lastMonitorConfigurationChange = nil
}

extension [MonitorInfo] {
    /// Monitors are identified by their top-left corner. In theory, NSScreen.screens never contains two screens with
    /// the same top-left corner, but transient states during display reconfiguration are weird. Don't crash on them
    fileprivate func uniqueByTopLeftCorner() -> [MonitorInfo] {
        var seen: Set<Point> = []
        return filter { seen.insert($0.rect.topLeftCorner).inserted }
    }
}

/// Matches the existing `Monitor` nodes (and thus their workspaces) with the new monitor configuration:
/// 1. The same physical display (``MonitorInfo/displayId``), even if it moved (e.g. it isn't the main display anymore)
/// 2. Monitors at the closest positions (e.g. the built-in display at (0, 0) is replaced by an external one at (0, 0))
/// 3. The rest. Workspaces of removed monitors are moved to the main monitor
@MainActor private func rearrangeMonitors(_ _monitorInfos: [MonitorInfo]) {
    let monitorInfos = _monitorInfos.uniqueByTopLeftCorner()
    check(!monitorInfos.isEmpty)
    if !pointToMonitor.isEmpty { monitorsWereRearranged = true } // Not the initial arrangement
    var newMonitorPoints = monitorInfos.grouped(by: { $0.rect.topLeftCorner }).mapValues { $0.singleOrNil().orDie() }

    var oldPointToMonitor = pointToMonitor
    pointToMonitor = [:]

    // 1. The same physical display
    for (newPoint, info) in newMonitorPoints {
        guard let displayId = info.displayId,
              let oldPoint = oldPointToMonitor.first(where: { $0.value.info.displayId == displayId })?.key else { continue }
        let monitor = oldPointToMonitor.removeValue(forKey: oldPoint).orDie()
        monitor._info = newMonitorPoints.removeValue(forKey: newPoint).orDie()
        pointToMonitor[newPoint] = monitor
    }

    // 2. Closest positions
    var newPointToClosestOldPoint = [Point: Point]()
    var oldPointToClosestNewPoint = [Point: Point]()

    for point in newMonitorPoints.keys {
        newPointToClosestOldPoint[point] = oldPointToMonitor.keys.minBy { ($0 - point).vectorLength }
    }

    for point in oldPointToMonitor.keys {
        oldPointToClosestNewPoint[point] = newMonitorPoints.keys.minBy { ($0 - point).vectorLength }
    }

    for (newPoint, closestOldPoint) in newPointToClosestOldPoint {
        if oldPointToClosestNewPoint[closestOldPoint] == newPoint { // Closest points of each other
            pointToMonitor[newPoint] = oldPointToMonitor.removeValue(forKey: closestOldPoint)
            pointToMonitor[newPoint].orDie()._info = newMonitorPoints.removeValue(forKey: newPoint).orDie()
        }
    }

    // 3. The rest
    let monitors = oldPointToMonitor.values.sortedBy { $0.info.rect.topLeftCorner.vectorLength } // [Monitor]
    let restInfos = newMonitorPoints.values.sortedBy { $0.rect.topLeftCorner.vectorLength } // [MonitorInfo]

    for (monitor, info) in zip(monitors, restInfos) {
        monitor._info = info
        pointToMonitor[info.rect.topLeftCorner] = monitor
    }
    for info in restInfos.dropFirst(monitors.count) {
        pointToMonitor[info.rect.topLeftCorner] = Monitor(info)
    }

    let mainMonitor = pointToMonitor[Point(x: 0, y: 0)] ?? pointToMonitor.values.minByOrDie { $0.info.rect.topLeftCorner.vectorLength }
    for monitor in monitors.dropFirst(restInfos.count) { // Removed monitors
        for child in monitor.children {
            switch child.nodeCases {
                case .floatingWindowsContainer,
                     .macosFullscreenWindowsContainer,
                     .macosHiddenAppsWindowsContainer,
                     .macosMinimizedWindowsContainer,
                     .macosPopupWindowsContainer,
                     .scratchpadWindowsContainer,
                     .monitor,
                     .tilingContainer,
                     .window,
                     .workspace: illegalChildParentRelation(child: child, parent: monitor)
                case .workspacesContainer(let it):
                    for workspace in it.children {
                        workspace.bind(to: mainMonitor.getWorkspacesContainerOrCreate(), adaptiveWeight: 1, index: INDEX_BIND_LAST)
                    }
            }
        }
    }
}

extension MonitorInfo {
    @MainActor var visibleWorkspace: Workspace { // todo revisit this API
        let monitor = toMonitorOrRearrangeMonitors()
        return monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor)
    }

    @MainActor func toMonitorOrRearrangeMonitors() -> Monitor {
        let point = rect.topLeftCorner
        if let existing = pointToMonitor[point] {
            return existing
        }
        // The monitor configuration changed
        let monitorInfos = globalUnsortedMonitorInfos
        if !monitorInfos.isEmpty {
            rearrangeMonitors(monitorInfos)
        } else if pointToMonitor.isEmpty { // NSScreen.screens can be empty during display reconfiguration
            rearrangeMonitors([self])
        }
        if let existing = pointToMonitor[point] {
            return existing
        }
        // `self` is outdated. The monitor configuration changed after `self` was obtained (e.g. a display was
        // unplugged in the middle of a refresh session). Previously, it was an infinite recursion
        return pointToMonitor.minByOrDie { ($0.key - point).vectorLength }.value
    }

    @MainActor func setVisibleWorkspace(_ workspace: Workspace) -> Bool { // todo revisit this API (new name: setVisibleWorkspace)
        let container = toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate()
        return container.setVisibleWorkspace(workspace)
    }

    @MainActor func bindWorkspace(_ workspace: Workspace) -> Bool {
        return toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate().bindWorkspace(workspace)
    }
}

/// Syncs the `Monitor` tree nodes with the actual monitor configuration. Must be called before layout
///
/// `Monitor` caches a ``MonitorInfo`` snapshot, and monitors are identified by their top-left corner. Some configuration
/// changes keep the same set of top-left corners, so lookups by the top-left corner don't notice them:
/// - a smaller display at (0, 0) is replaced by a bigger one at (0, 0) (e.g. switching from the built-in display to an
///   external one)
/// - a resolution change of the same display
/// - a Dock/menu bar change (``MonitorInfo/visibleRect`` changes)
/// - two displays swap their positions
///
/// The cached snapshots must be refreshed in such cases. Otherwise, layout and window hiding keep using the old rects
@MainActor func gcMonitors(_ _monitorInfos: [MonitorInfo] = globalUnsortedMonitorInfos) {
    let monitorInfos = _monitorInfos.uniqueByTopLeftCorner()
    // NSScreen.screens can be empty during display reconfiguration. Keep the old configuration until the next refresh
    if monitorInfos.isEmpty { return }
    let pointToInfo = Dictionary(uniqueKeysWithValues: monitorInfos.map { ($0.rect.topLeftCorner, $0) })
    let isSameSetOfMonitors = pointToMonitor.count == monitorInfos.count && pointToMonitor.allSatisfy { point, monitor in
        guard let info = pointToInfo[point] else { return false }
        return info.displayId == nil || monitor.info.displayId == nil || info.displayId == monitor.info.displayId
    }
    if isSameSetOfMonitors {
        for (point, monitor) in pointToMonitor {
            let info = pointToInfo[point].orDie()
            if monitor.info.rect != info.rect || monitor.info.visibleRect != info.visibleRect {
                lastMonitorConfigurationChange = .now
            }
            monitor._info = info
        }
    } else {
        rearrangeMonitors(monitorInfos)
    }
    if monitorsWereRearranged {
        monitorsWereRearranged = false
        lastMonitorConfigurationChange = .now
        // Like in i3, if the monitor of the focused workspace is gone, the workspace stays focused, and it's shown on
        // the monitor where it was moved to (instead of being hidden there)
        let focused = globalFocus.workspace
        if !focused.isVisible {
            _ = focused.workspaceMonitorInfo.setVisibleWorkspace(focused)
        }
    }
}
