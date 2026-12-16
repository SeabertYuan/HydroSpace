import AppKit
import Common
import Foundation
import os

let signposter = OSSignposter(subsystem: hydroSpaceAppId, category: .pointsOfInterest)

let myPid = NSRunningApplication.current.processIdentifier
let lockScreenAppBundleId = "com.apple.loginwindow"

@MainActor private var terminationSignalSources: [any DispatchSourceSignal] = []

/// Run the termination handler (persist the layout, move hidden windows back on screen) before exiting on `_signal`.
/// The signal is delivered to a dispatch source on the main queue instead of a signal handler, so that the handler
/// doesn't have to be async-signal-safe
@MainActor
func interceptTermination(_ _signal: Int32) {
    signal(_signal, SIG_IGN) // Otherwise, the default action (terminate) wins over the dispatch source
    let source = DispatchSource.makeSignalSource(signal: _signal, queue: .main)
    source.setEventHandler {
        MainActor.assumeIsolated {
            terminationHandler?.beforeTermination()
        }
        exit(_signal)
    }
    source.resume()
    terminationSignalSources.append(source)
}

@MainActor
func initTerminationHandler() {
    unsafe _terminationHandler = AppServerTerminationHandler()
}

private struct AppServerTerminationHandler: TerminationHandler {
    @MainActor
    func beforeTermination() {
        var rects: [OpaqueWindowId: Rect] = [:]
        for window in MacWindow.allWindowsMap.values {
            rects[window.windowId] = window.macApp.getAxRectForTermination(window.windowId)
        }
        // HydroSpace: save the layout before the windows are moved. Not if we die because of a bug: the tree may be
        // inconsistent, and restoring it could crash again. Then, the last periodic save is used
        if !isTerminatingBecauseOfFatalError {
            saveLayoutOnTermination(floatingRects: rects)
        }
        // Make all windows fullscreen before Quit
        for window in MacWindow.allWindowsMap.values {
            // makeAllWindowsVisibleAndRestoreSize may be invoked when something went wrong (e.g. some windows are unbound)
            // that's why it's not allowed to use `.parent` call in here
            let monitor = rects[window.windowId]?.center.monitorApproximation ?? mainMonitorInfo
            let monitorVisibleRect = monitor.visibleRect
            let windowSize = window.lastFloatingSize ?? CGSize(width: monitorVisibleRect.width, height: monitorVisibleRect.height)
            // Center the window on its monitor (not on the main monitor)
            let point = Point(
                x: monitorVisibleRect.topLeftX + (monitorVisibleRect.width - windowSize.width) / 2,
                y: monitorVisibleRect.topLeftY + (monitorVisibleRect.height - windowSize.height) / 2,
            )
            window.macApp.setAxFrameForTermination(window.windowId, point, windowSize)
        }
        if isDebug {
            let semaphore = DispatchSemaphore(value: 0)
            // Use Task.detached to avoid inheriting @MainActor.
            // If @MainActor was inherited, it would cause a deadlock
            Task.detached {
                await toggleReleaseServerIfDebug(.on)
                semaphore.signal()
            }
            semaphore.wait()
        }
    }
}

@MainActor
func terminateApp() -> Never {
    NSApplication.shared.terminate(nil)
    die("Unreachable code")
}

extension String {
    func copyToClipboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString(self, forType: .string)
    }
}

func - (a: Point, b: Point) -> Point {
    Point(x: a.x - b.x, y: a.y - b.y)
}

func + (a: Point, b: Point) -> Point {
    Point(x: a.x + b.x, y: a.y + b.y)
}

extension Point {
    func distance(toOuterFrame rect: Rect) -> CGFloat {
        // Subtract 1 from maxX/maxY because the right/bottom bounds are
        // exclusive.
        let dx = max(rect.minX - x, 0, x - (rect.maxX - 1))
        let dy = max(rect.minY - y, 0, y - (rect.maxY - 1))
        return Point(x: dx, y: dy).vectorLength
    }

    func coerce(in rect: Rect) -> Point? {
        guard let xRange = rect.minX.until(incl: rect.maxX - 1) else { return nil }
        guard let yRange = rect.minY.until(incl: rect.maxY - 1) else { return nil }
        return Point(x: x.coerce(in: xRange), y: y.coerce(in: yRange))
    }

    func addingXOffset(_ offset: CGFloat) -> Point { Point(x: x + offset, y: y) }
    func addingYOffset(_ offset: CGFloat) -> Point { Point(x: x, y: y + offset) }
    func addingOffset(_ orientation: Orientation, _ offset: CGFloat) -> Point { orientation == .h ? addingXOffset(offset) : addingYOffset(offset) }

    func getProjection(_ orientation: Orientation) -> Double { orientation == .h ? x : y }

    var vectorLength: CGFloat { sqrt(x * x + y * y) }

    // NSScreen.screens can be empty during display reconfiguration
    var monitorApproximation: MonitorInfo { globalUnsortedMonitorInfos.minBy { distance(toOuterFrame: $0.rect) } ?? mainMonitorInfo }
}

extension CGFloat {
    func div(_ denominator: Int) -> CGFloat? {
        denominator == 0 ? nil : self / CGFloat(denominator)
    }

    func coerce(in range: ClosedRange<CGFloat>) -> CGFloat {
        switch true {
            case self > range.upperBound: range.upperBound
            case self < range.lowerBound: range.lowerBound
            default: self
        }
    }
}

#if DEBUG
    let isDebug = true
#else
    let isDebug = false
#endif
