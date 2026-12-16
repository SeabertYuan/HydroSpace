import AppKit
import Common

// HydroSpace: thin AppKit layer that renders DecorationsModel. See dev-docs/hydrospace-borders.md
//
// - Tiling decorations (borders, title bars, tab/stack bars) of every visible workspace are drawn into ONE
//   click-through, transparent overlay panel per monitor. The panel sits one level *below* normal windows, so it
//   never covers any window. Decorations are only visible because the layout reserves space for them
//   (see layoutRecursive.swift). Floating windows naturally cover the tiling decorations below them.
// - Floating windows don't have reserved space. Their border is drawn in a small per-window panel that is ordered
//   right below the floating window.
// - Panels and layers are pooled and diff-updated. Nothing is re-created on every refresh.
// - Title bars and tabs are clickable. The overlay itself stays click-through (it would swallow desktop clicks),
//   instead every title cell gets a tiny transparent click-target panel right above the overlay.

@MainActor
func refreshDecorations() {
    DecorationsController.shared.refresh()
}

/// Same as refreshDecorations, but also fetches window titles that aren't known yet
@MainActor
func refreshDecorationsFetchingTitles(_ cm: CancellationMode) async throws {
    try await DecorationsController.shared.fetchTitles(cm)
    DecorationsController.shared.refresh()
}

/// kAXTitleChangedNotification handler
func titleChangedObs(_: AXObserver, ax: AXUIElement, _: CFString, _: UnsafeMutableRawPointer?) {
    let nativeWindowId = ax.containingNativeWindowId()
    let pid = ax.pid
    Task.startUnstructured { @MainActor in
        guard config.decorations.enabled, TrayMenuModel.shared.isEnabled else { return }
        guard let nativeWindowId, let pid, let window = Window.get(byNativeId: nativeWindowId, pid: pid) else { return }
        DecorationsController.shared.titleChanged(window)
    }
}

@MainActor
final class DecorationsController {
    static let shared = DecorationsController()

    private var titles: [OpaqueWindowId: String] = [:]
    private var lastModel: DecorationsModel = .empty
    private var lastConfig: DecorationsConfig? = nil
    /// AppKit frames of the panels depend on the main monitor height (see appKitFrame)
    private var lastMainMonitorHeight: CGFloat? = nil
    private var monitorPanels: [DecorationsOverlayPanel] = []
    private var floatingPanels: [OpaqueWindowId: FloatingBorderPanel] = [:]
    private var clickPanels: [TitleClickPanel] = []
    private var pendingTitleRefresh: Set<OpaqueWindowId> = []
    private var titleRefreshTask: Task<(), Never>? = nil
    private var visibilityTask: Task<(), Never>? = nil
    private var lastOnScreenWindowIds: Set<UInt32>? = nil

    private init() {}

    private var visibleWorkspaces: [Workspace] {
        globalSortedMonitorInfos.map(\.visibleWorkspace)
    }

    private var needsTitles: Bool {
        let d = config.decorations
        return d.enabled && (d.titleBar == .normal || d.drawsAccordionBars)
    }

    func refresh() {
        if isUnitTest { return }
        let enabled = TrayMenuModel.shared.isEnabled && config.decorations.enabled
        if enabled {
            startVisibilityUpdatesIfNeeded()
        } else {
            visibilityTask?.cancel()
            visibilityTask = nil
        }
        refresh(onScreenWindowIds: enabled ? onScreenWindowIds() : nil)
    }

    private func refresh(onScreenWindowIds: Set<UInt32>?) {
        lastOnScreenWindowIds = onScreenWindowIds
        let d = config.decorations
        let model = TrayMenuModel.shared.isEnabled && d.enabled
            ? buildDecorationsModel(
                d,
                visibleWorkspaces: visibleWorkspaces,
                focusedNode: decorationsFocusedNode(),
                isWindowVisible: { window in
                    // A failed WindowServer query must not permanently suppress decorations.
                    guard let onScreenWindowIds else { return true }
                    guard let window = window as? MacWindow,
                          let nativeId = window.macApp.nativeWindowId(of: window.windowId) else { return false }
                    return onScreenWindowIds.contains(nativeId)
                },
            ) { [titles] in titles[$0.windowId] }
            : .empty
        render(model, d)
    }

    /// Show Desktop doesn't reliably send AX or active-Space notifications. Observe native visibility independently
    /// of layout so cached frames cannot leave borders and clickable tabs behind (and restoring windows restores them).
    private func startVisibilityUpdatesIfNeeded() {
        guard visibilityTask == nil else { return }
        visibilityTask = Task.startUnstructured { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self else { return }
                let ids = self.onScreenWindowIds()
                if ids != self.lastOnScreenWindowIds { self.refresh(onScreenWindowIds: ids) }
            }
        }
    }

    private func onScreenWindowIds() -> Set<UInt32>? {
        // On-screen includes occluded windows: covering a tiled window must not remove its border or tab label.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        return Set(windows.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    func fetchTitles(_ cm: CancellationMode) async throws {
        if isUnitTest || !needsTitles { return }
        // Titles are kept up to date by kAXTitleChangedNotification. The focused window is always re-fetched,
        // just in case the app doesn't send the notification
        let focused = globalFocus.windowOrNil
        let windows = visibleWorkspaces
            .flatMap { $0.rootTilingContainer.allInhabitedLeafWindowsRecursive }
            .filter { titles[$0.windowId] == nil || $0 === focused }
        let fetched = try await windows.mapConcurrentlyOnMain(cm) { try await $0.getTitle(cm) }
        for (window, title) in zip(windows, fetched) {
            titles[window.windowId] = title
        }
        titles = titles.filter { MacWindow.allWindowsMap[$0.key] != nil }
    }

    func titleChanged(_ window: Window) {
        if !needsTitles { return }
        pendingTitleRefresh.insert(window.windowId)
        if titleRefreshTask != nil { return }
        titleRefreshTask = Task.startUnstructured { @MainActor in
            while let windowId = self.pendingTitleRefresh.popFirst() {
                guard let window = Window.get(byId: windowId),
                      let title = try? await window.getTitle(.cancellable) else { continue }
                self.titles[windowId] = title
            }
            self.titleRefreshTask = nil
            self.refresh()
        }
    }

    /// The monitor configuration might have changed. Re-render everything on the next refresh (e.g. macOS may move the
    /// panels by itself when a display is removed)
    func invalidate() {
        lastConfig = nil
    }

    private func render(_ model: DecorationsModel, _ d: DecorationsConfig) {
        let mainMonitorHeight = mainMonitorInfo.height
        defer {
            lastModel = model
            lastConfig = d
            lastMainMonitorHeight = mainMonitorHeight
        }
        renderFloatingBorders(model.floatingBorders, d) // Always re-order relative to the target windows
        if model == lastModel && d == lastConfig && mainMonitorHeight == lastMainMonitorHeight { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let font = decorationsFont(d)
        for (index, workspace) in model.workspaces.enumerated() {
            if index == monitorPanels.count { monitorPanels.append(DecorationsOverlayPanel()) }
            monitorPanels[index].render(workspace, d, font)
        }
        for panel in monitorPanels.dropFirst(model.workspaces.count) where panel.isVisible {
            panel.orderOut(nil)
        }
        renderClickTargets(model)
    }

    private func renderClickTargets(_ model: DecorationsModel) {
        var count = 0
        for (index, ws) in model.workspaces.enumerated() {
            for title in ws.titles {
                guard let target = title.clickTarget else { continue }
                if count == clickPanels.count { clickPanels.append(TitleClickPanel()) }
                clickPanels[count].render(appKitFrame(title.rect), target: target, above: monitorPanels[index])
                count += 1
            }
        }
        for panel in clickPanels.dropFirst(count) where panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func renderFloatingBorders(_ borders: [WindowBorderDecoration], _ d: DecorationsConfig) {
        let alive = borders.map(\.windowId).toSet()
        for (windowId, panel) in floatingPanels where !alive.contains(windowId) {
            panel.orderOut(nil)
            floatingPanels.removeValue(forKey: windowId)
        }
        for border in borders {
            let panel: FloatingBorderPanel
            if let existing = floatingPanels[border.windowId] {
                panel = existing
            } else {
                panel = FloatingBorderPanel()
                floatingPanels[border.windowId] = panel
            }
            let nativeWindowId = (Window.get(byId: border.windowId) as? MacWindow)
                .flatMap { $0.macApp.nativeWindowId(of: $0.windowId) }
            panel.render(border, d, below: nativeWindowId)
        }
    }
}

@MainActor
private func decorationsFont(_ d: DecorationsConfig) -> NSFont {
    let size = CGFloat(d.fontSize)
    return d.font.isEmpty ? NSFont.systemFont(ofSize: size) : NSFont(name: d.font, size: size) ?? NSFont.systemFont(ofSize: size)
}

/// HydroSpace global rect (top-left origin) -> AppKit screen frame (bottom-left origin of the main monitor)
@MainActor
private func appKitFrame(_ rect: Rect) -> CGRect {
    decorationLayerFrame(rect, in: Rect(topLeftX: 0, topLeftY: 0, width: 0, height: mainMonitorInfo.height))
}

@MainActor
private func configureOverlayPanel(_ panel: NSPanel) {
    panel.ignoresMouseEvents = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.isMovable = false
    panel.animationBehavior = .none
    // Participate in Show Desktop and native Spaces like the windows being decorated. Transient panels can stay
    // behind on the wallpaper when macOS moves normal windows away. Don't include overlays in cmd-` cycling.
    panel.collectionBehavior = [.managed, .ignoresCycle]
    let view = NSView()
    view.wantsLayer = true
    panel.contentView = view
}

/// Monitor-sized overlay for decorations of tiling windows. Lives right below the normal windows level
private final class DecorationsOverlayPanel: NSPanel {
    private let strips = CALayer()
    private let titles = CALayer()
    private var stripLayers: [CALayer] = []
    private var titleLayers: [DecorationTitleLayer] = []

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        configureOverlayPanel(self)
        level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        contentView?.layer?.addSublayer(strips)
        contentView?.layer?.addSublayer(titles) // Titles are drawn above borders
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func render(_ ws: WorkspaceDecorations, _ d: DecorationsConfig, _ font: NSFont) {
        let frame = appKitFrame(ws.monitorRect)
        if self.frame != frame { setFrame(frame, display: false) }
        let bounds = CGRect(origin: .zero, size: frame.size)
        strips.frame = bounds
        titles.frame = bounds
        let scale = backingScaleFactor

        var stripCount = 0
        for border in ws.borders {
            let colors = d.colors.get(border.colorClass)
            for (rect, isIndicator) in decorationBorderStrips(outer: border.outer, inner: border.inner, indicator: border.indicator) {
                if stripCount == stripLayers.count {
                    let layer = CALayer()
                    strips.addSublayer(layer)
                    stripLayers.append(layer)
                }
                let layer = stripLayers[stripCount]
                layer.frame = decorationLayerFrame(rect, in: ws.monitorRect)
                layer.backgroundColor = (isIndicator ? colors.indicator : colors.childBorder).cgColor
                layer.isHidden = false
                stripCount += 1
            }
        }
        for layer in stripLayers.dropFirst(stripCount) { layer.isHidden = true }

        for (index, title) in ws.titles.enumerated() {
            if index == titleLayers.count {
                let layer = DecorationTitleLayer()
                titles.addSublayer(layer)
                titleLayers.append(layer)
            }
            titleLayers[index].configure(
                frame: decorationLayerFrame(title.rect, in: ws.monitorRect),
                label: title.label,
                colors: d.colors.get(title.colorClass),
                font: font,
                scale: scale,
            )
            titleLayers[index].isHidden = false
        }
        for layer in titleLayers.dropFirst(ws.titles.count) { layer.isHidden = true }

        if !isVisible { orderFrontRegardless() }
    }
}

/// i3-style title cell: background, 1px border, left-aligned truncated text
private final class DecorationTitleLayer: CALayer {
    private let textLayer = CATextLayer()

    override init() {
        super.init()
        borderWidth = 1
        textLayer.truncationMode = .end
        textLayer.isWrapped = false
        textLayer.alignmentMode = .left
        addSublayer(textLayer)
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { die("Not implemented") }

    func configure(frame: CGRect, label: String, colors: DecorationColorSet, font: NSFont, scale: CGFloat) {
        self.frame = frame
        backgroundColor = colors.background.cgColor
        borderColor = colors.border.cgColor
        textLayer.contentsScale = scale
        textLayer.font = font
        textLayer.fontSize = font.pointSize
        textLayer.foregroundColor = colors.text.cgColor
        textLayer.string = label
        let lineHeight = (font.ascender - font.descender + font.leading).rounded(.up)
        let padding: CGFloat = 5
        textLayer.frame = CGRect(
            x: padding,
            y: ((frame.height - lineHeight) / 2).rounded(.down),
            width: max(0, frame.width - 2 * padding),
            height: lineHeight,
        )
    }
}

/// Like in i3, clicking a title bar or a tab focuses the window (for containers, the most recent window inside)
@MainActor
private func onTitleClicked(_ windowId: OpaqueWindowId) {
    guard let token: RunSessionGuard = .isServerEnabled else { return }
    Task.startUnstructured { @MainActor in
        guard let window = Window.get(byId: windowId) else { return }
        try await runLightSession(.decorationClick, token) {
            _ = setSelectedContainer(nil) // A click focuses the window, not the container selected by `focus parent`
            _ = window.focusWindow()
        }
    }
}

/// Invisible click target on top of a single title cell. Lives at the overlay level, right above the overlay, so
/// windows (including floating windows over the tab bar) still cover it
private final class TitleClickPanel: NSPanel {
    private var target: OpaqueWindowId? = nil

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        configureOverlayPanel(self)
        // Explicitly false: fully transparent windows would otherwise let clicks through
        ignoresMouseEvents = false
        level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        contentView = TitleClickView { [weak self] in
            if let target = self?.target { onTitleClicked(target) }
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func render(_ frame: CGRect, target: OpaqueWindowId, above overlay: NSWindow) {
        self.target = target
        if self.frame != frame { setFrame(frame, display: false) }
        order(.above, relativeTo: overlay.windowNumber)
    }
}

private final class TitleClickView: NSView {
    private let onClick: @MainActor () -> Void

    init(onClick: @escaping @MainActor () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { die("Not implemented") }

    // The click must work even though HydroSpace is never the active app
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func mouseDown(with _: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
}

/// Border of a single floating window. Ordered right below the floating window
private final class FloatingBorderPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        configureOverlayPanel(self)
        level = .normal
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func render(_ border: WindowBorderDecoration, _ d: DecorationsConfig, below nativeWindowId: UInt32?) {
        let frame = appKitFrame(border.outer)
        if self.frame != frame { setFrame(frame, display: false) }
        if let layer = contentView?.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.borderWidth = CGFloat(d.borderWidth)
            layer.borderColor = d.colors.get(border.colorClass).childBorder.cgColor
            CATransaction.commit()
        }
        if let nativeWindowId {
            order(.below, relativeTo: Int(nativeWindowId))
        } else {
            // Never display an orphan ring when its target window no longer exists.
            orderOut(nil)
        }
    }
}
