import AppKit
import Common

// HydroSpace: the decorations *model*. A pure function of the tree (+ last applied layout rects) that describes
// what should be drawn. The AppKit layer (DecorationsController) only renders the model.
// See dev-docs/hydrospace-borders.md

/// Border around a window (i3 `child_border`). The ring between `outer` and `inner`
struct WindowBorderDecoration: Equatable {
    let windowId: OpaqueWindowId
    let outer: Rect
    /// The window frame
    let inner: Rect
    let colorClass: DecorationColorClass
    let indicator: DecorationIndicatorEdge?
}

/// A title bar of a single window, or a single tab/row of an accordion (i3 tabbed/stacking) bar
struct TitleDecoration: Equatable {
    enum Kind: Equatable {
        /// i3 `default_border normal` title bar of a tiled window
        case titleBar
        /// A tab of a horizontal accordion (i3 tabbed)
        case tab
        /// A row of a vertical accordion (i3 stacking)
        case stackRow
    }

    let kind: Kind
    let rect: Rect
    let label: String
    let colorClass: DecorationColorClass
    /// The tab/row of the child that is currently shown in the accordion. Always true for title bars
    let isActive: Bool
    /// The window that gets focused when the title is clicked (like in i3, clicking a container's tab focuses the
    /// most recently focused window inside it)
    var clickTarget: OpaqueWindowId? = nil
}

struct WorkspaceDecorations: Equatable {
    let monitorRect: Rect
    var borders: [WindowBorderDecoration] = []
    var titles: [TitleDecoration] = []

    var isEmpty: Bool { borders.isEmpty && titles.isEmpty }
}

struct DecorationsModel: Equatable {
    /// Decorations of tiling windows and containers. One entry per visible workspace (thus, per monitor)
    var workspaces: [WorkspaceDecorations] = []
    var floatingBorders: [WindowBorderDecoration] = []

    static let empty = DecorationsModel()
}

/// The single source of truth for "what is focused" for decorations.
/// When a container is focused, i3 draws all the windows (and tabs) inside it with the `focused` color
/// (the container selected by `focus parent`, see `focusedNode` in focus.swift)
@MainActor func decorationsFocusedNode() -> TreeNode? { focusedNode }

@MainActor
func buildDecorationsModel(
    _ d: DecorationsConfig,
    visibleWorkspaces: [Workspace],
    focusedNode: TreeNode?,
    isWindowVisible: @escaping (Window) -> Bool = { _ in true },
    title: @escaping (Window) -> String?,
) -> DecorationsModel {
    guard d.enabled else { return .empty }
    let builder = DecorationsModelBuilder(d: d, focusedNode: focusedNode, isWindowVisible: isWindowVisible, title: title)
    var result = DecorationsModel()
    for workspace in visibleWorkspaces {
        var ws = WorkspaceDecorations(monitorRect: workspace.workspaceMonitorInfo.rect)
        // Like in i3, nothing but the fullscreen window is visible
        let mostRecentWindow = workspace.rootTilingContainer.mostRecentWindowRecursive
        let isFullscreen = mostRecentWindow?.isFullscreen == true || mostRecentWindow?.isNonNativeFullscreen == true
        if !isFullscreen {
            builder.visit(workspace.rootTilingContainer, &ws)
        }
        if !ws.isEmpty { result.workspaces.append(ws) }
        if d.floatingBorders && d.borderWidth > 0 {
            for window in workspace.floatingWindowsContainer.children.filterIsInstance(of: Window.self) where window.lifeStatus.isInhabited {
                guard isWindowVisible(window), let rect = window.lastKnownFloatingRect else { continue }
                result.floatingBorders.append(WindowBorderDecoration(
                    windowId: window.windowId,
                    outer: rect.outset(by: .all(CGFloat(d.borderWidth))),
                    inner: rect,
                    colorClass: builder.colorClass(window),
                    indicator: nil,
                ))
            }
        }
    }
    return result
}

private struct DecorationsModelBuilder {
    let d: DecorationsConfig
    let focusedNode: TreeNode?
    let isWindowVisible: (Window) -> Bool
    let title: (Window) -> String?

    @MainActor
    func visit(_ node: TreeNode, _ ws: inout WorkspaceDecorations) {
        switch node.tilingTreeNodeCasesOrDie() {
            case .window(let window):
                guard window.lifeStatus.isInhabited, isWindowVisible(window),
                      let frame = window.lastAppliedLayoutPhysicalRect, let parent = window.parent as? TilingContainer else { return }
                let insets = window.decorationInsets(d)
                if insets.isZero { return }
                let outer = frame.outset(by: insets)
                let colorClass = colorClass(window)
                ws.borders.append(WindowBorderDecoration(
                    windowId: window.windowId,
                    outer: outer,
                    inner: frame,
                    colorClass: colorClass,
                    indicator: parent.layout == .tiles ? DecorationIndicatorEdge(parent.orientation) : nil,
                ))
                let isInAccordionWithBars = parent.layout == .accordion && d.drawsAccordionBars
                if d.titleBar == .normal && !isInAccordionWithBars && insets.top > 0 {
                    ws.titles.append(TitleDecoration(
                        kind: .titleBar,
                        rect: Rect(topLeftX: outer.minX, topLeftY: outer.minY, width: outer.width, height: insets.top),
                        label: windowLabel(window),
                        colorClass: colorClass,
                        isActive: true,
                        clickTarget: window.windowId,
                    ))
                }
            case .tilingContainer(let container):
                let children = container.inhabitedChildren
                guard container.layout == .accordion && d.drawsAccordionBars else {
                    for child in children { visit(child, &ws) }
                    return
                }
                // Keep all tab labels while any window in the accordion is on-screen, but don't leave an orphan
                // bar on Show Desktop or on a different native Space just because cached layout rects still exist.
                guard let rect = container.lastAppliedLayoutPhysicalRect, !children.isEmpty,
                      container.allInhabitedLeafWindowsRecursive.contains(where: isWindowVisible) else { return }
                let orientation = container.orientation
                let bar = Rect(
                    topLeftX: rect.minX,
                    topLeftY: rect.minY,
                    width: rect.width,
                    height: min(rect.height, d.accordionBarHeight(orientation, childCount: children.count)),
                )
                let active = container.mostRecentInhabitedChild
                let cells = accordionBarCellRects(bar, orientation, count: children.count, rowHeight: CGFloat(d.titleBarHeight))
                for (child, cell) in zip(children, cells) where cell.minY < bar.maxY {
                    ws.titles.append(TitleDecoration(
                        kind: orientation == .h ? .tab : .stackRow,
                        rect: cell,
                        label: label(child),
                        colorClass: colorClass(child),
                        isActive: child === active,
                        clickTarget: (child.mostRecentWindowRecursive ?? child.anyLeafWindowRecursive)?.windowId,
                    ))
                }
                // Children fully overlap. Only the active one is visible
                if let active { visit(active, &ws) }
        }
    }

    /// i3 color class resolution (see i3 x.c x_draw_decoration)
    @MainActor
    func colorClass(_ node: TreeNode) -> DecorationColorClass {
        if let focusedNode, node.parentsWithSelf.contains(where: { $0 === focusedNode }) {
            return .focused
        }
        if let parent = node.parent, parent is TilingContainer || parent is FloatingWindowsContainer,
           parent.mostRecentInhabitedChild === node
        {
            if !(node is Window), let focusedNode, focusedNode.parents.contains(where: { $0 === node }) {
                return .focusedTabTitle
            }
            return .focusedInactive
        }
        return .unfocused
    }

    @MainActor
    func label(_ node: TreeNode) -> String {
        switch node.tilingTreeNodeCasesOrDie() {
            case .window(let window):
                windowLabel(window)
            case .tilingContainer(let container):
                d.showContainerLayoutInTitles
                    ? decorationTreeRepresentation(container)
                    : container.mostRecentWindowRecursive.map(windowLabel) ?? ""
        }
    }

    @MainActor
    func windowLabel(_ window: Window) -> String {
        title(window)?.takeIf { !$0.isEmpty } ?? window.decorationAppName
    }
}

extension Window {
    var decorationAppName: String { app.name ?? app.rawAppBundleId ?? "?" }
}

/// i3-style tree representation of a container, e.g. `H[firefox V[kitty kitty]]`
/// H = h_tiles, V = v_tiles, T = h_accordion (i3 tabbed), S = v_accordion (i3 stacking)
func decorationTreeRepresentation(_ node: TreeNode) -> String {
    switch node.tilingTreeNodeCasesOrDie() {
        case .window(let window):
            return window.decorationAppName
        case .tilingContainer(let container):
            let letter = switch (container.layout, container.orientation) {
                case (.tiles, .h): "H"
                case (.tiles, .v): "V"
                case (.accordion, .h): "T"
                case (.accordion, .v): "S"
            }
            return letter + "[" + container.inhabitedChildren.map(decorationTreeRepresentation).joined(separator: " ") + "]"
    }
}

private let lastKnownFloatingRectKey = TreeNodeUserDataKey<Rect>(key: "hydrospace.lastKnownFloatingRect")

extension Window {
    /// The last known frame of a floating window, captured during the layout pass
    var lastKnownFloatingRect: Rect? {
        get { getUserData(key: lastKnownFloatingRectKey) }
        set {
            if let newValue {
                putUserData(key: lastKnownFloatingRectKey, data: newValue)
            } else {
                cleanUserData(key: lastKnownFloatingRectKey)
            }
        }
    }
}
