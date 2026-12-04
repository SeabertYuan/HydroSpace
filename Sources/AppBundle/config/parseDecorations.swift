import AppKit
import Common

// HydroSpace: i3/sway-style window decorations (borders, title bars, tab/stack bars).
// See dev-docs/hydrospace-borders.md for the design.

struct DecorationsConfig: Withable, Equatable, Sendable {
    var enabled: Bool = false
    /// i3 `default_border pixel N`. 0 means no border
    var borderWidth: Int = 2
    /// i3 `default_border normal` (title bar on every tiled window) vs `pixel`
    var titleBar: DecorationsTitleBarMode = .none
    var titleBarHeight: Int = 22
    var fontSize: Int = 12
    /// Empty string means the system font
    var font: String = ""
    /// Draw i3-style tab bars (h_accordion) and stack bars (v_accordion)
    var tabbedStackedBars: Bool = true
    /// i3-style container labels, e.g. "H[firefox kitty]"
    var showContainerLayoutInTitles: Bool = true
    /// i3 `smart_borders on`: no border and no title bar when the window is the only tiling window on the workspace
    var smartBorders: Bool = false
    var floatingBorders: Bool = true
    var colors: DecorationColors = DecorationColors()
}

enum DecorationsTitleBarMode: String, Sendable, Equatable {
    case none, normal
}

/// i3 `client.<class> border background text indicator child_border`
struct DecorationColorSet: Withable, Equatable, Sendable {
    var border: DecorationColor
    var background: DecorationColor
    var text: DecorationColor
    var indicator: DecorationColor
    /// nil means "same as background" (i3 semantics)
    var _childBorder: DecorationColor?

    var childBorder: DecorationColor { _childBorder ?? background }

    init(border: DecorationColor, background: DecorationColor, text: DecorationColor, indicator: DecorationColor, childBorder: DecorationColor? = nil) {
        self.border = border
        self.background = background
        self.text = text
        self.indicator = indicator
        self._childBorder = childBorder
    }

    // i3 defaults
    static let i3Focused = DecorationColorSet(border: "#4c7899", background: "#285577", text: "#ffffff", indicator: "#2e9ef4", childBorder: "#285577")
    static let i3FocusedInactive = DecorationColorSet(border: "#333333", background: "#5f676a", text: "#ffffff", indicator: "#484e50", childBorder: "#5f676a")
    static let i3Unfocused = DecorationColorSet(border: "#333333", background: "#222222", text: "#888888", indicator: "#292d2e", childBorder: "#222222")
    static let i3Urgent = DecorationColorSet(border: "#2f343a", background: "#900000", text: "#ffffff", indicator: "#900000", childBorder: "#900000")
}

struct DecorationColors: Withable, Equatable, Sendable {
    var focused: DecorationColorSet = .i3Focused
    var focusedInactive: DecorationColorSet = .i3FocusedInactive
    /// i3 `client.focused_tab_title`. nil means "use focusedInactive"
    var focusedTabTitle: DecorationColorSet? = nil
    var unfocused: DecorationColorSet = .i3Unfocused
    var urgent: DecorationColorSet = .i3Urgent

    func get(_ colorClass: DecorationColorClass) -> DecorationColorSet {
        switch colorClass {
            case .focused: focused
            case .focusedInactive: focusedInactive
            case .focusedTabTitle: focusedTabTitle ?? focusedInactive
            case .unfocused: unfocused
            case .urgent: urgent
        }
    }
}

/// i3 `client.*` color classes
enum DecorationColorClass: Equatable, Sendable, CustomStringConvertible {
    case focused
    case focusedInactive
    /// Tab of a container child whose descendant is focused (i3 `client.focused_tab_title`)
    case focusedTabTitle
    case unfocused
    case urgent

    var description: String {
        switch self {
            case .focused: "focused"
            case .focusedInactive: "focused-inactive"
            case .focusedTabTitle: "focused-tab-title"
            case .unfocused: "unfocused"
            case .urgent: "urgent"
        }
    }
}

struct DecorationColor: Equatable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let alpha: UInt8

    init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(stringLiteral value: String) {
        self = DecorationColor(hex: value) ?? dieT("Invalid color literal: \(value)")
    }

    /// Accepts '#rrggbb' and '#rrggbbaa'
    init?(hex raw: String) {
        guard raw.first == "#" else { return nil }
        let hex = raw.dropFirst()
        guard hex.count == 6 || hex.count == 8, hex.allSatisfy(\.isHexDigit), let value = UInt32(hex, radix: 16) else { return nil }
        let full: UInt32 = hex.count == 6 ? (value << 8) | 0xFF : value
        self.init(
            red: UInt8((full >> 24) & 0xFF),
            green: UInt8((full >> 16) & 0xFF),
            blue: UInt8((full >> 8) & 0xFF),
            alpha: UInt8(full & 0xFF),
        )
    }

    var description: String {
        let components = alpha == 255 ? [red, green, blue] : [red, green, blue, alpha]
        return "#" + components.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: CGFloat(alpha) / 255)
    }
}

private let decorationsParser: [String: any ParserProtocol<DecorationsConfig>] = [
    "enabled": Parser(\.enabled, parseBool),
    "border-width": Parser(\.borderWidth, parseNonNegativeInt),
    "title-bar": Parser(\.titleBar, parseTitleBarMode),
    "title-bar-height": Parser(\.titleBarHeight, parsePositiveInt),
    "font-size": Parser(\.fontSize, parsePositiveInt),
    "font": Parser(\.font, parseString),
    "tabbed-stacked-bars": Parser(\.tabbedStackedBars, parseBool),
    "show-container-layout-in-titles": Parser(\.showContainerLayoutInTitles, parseBool),
    "smart-borders": Parser(\.smartBorders, parseBool),
    "floating-borders": Parser(\.floatingBorders, parseBool),
    "colors": Parser(\.colors, parseDecorationColors),
]

private let decorationColorsParser: [String: any ParserProtocol<DecorationColors>] = [
    "focused": Parser(\.focused, colorSetParser(default: .i3Focused)),
    "focused-inactive": Parser(\.focusedInactive, colorSetParser(default: .i3FocusedInactive)),
    "focused-tab-title": Parser(\.focusedTabTitle) { raw, backtrace, c in
        // i3: focused_tab_title has no indicator/child_border, they are irrelevant for tabs
        Optional(parseDecorationColorSet(raw, .i3FocusedInactive, backtrace, &c))
    },
    "unfocused": Parser(\.unfocused, colorSetParser(default: .i3Unfocused)),
    "urgent": Parser(\.urgent, colorSetParser(default: .i3Urgent)),
]

private let decorationColorSetParser: [String: any ParserProtocol<DecorationColorSet>] = [
    "border": Parser(\.border, parseDecorationColor),
    "background": Parser(\.background, parseDecorationColor),
    "text": Parser(\.text, parseDecorationColor),
    "indicator": Parser(\.indicator, parseDecorationColor),
    "child-border": Parser(\._childBorder) { raw, backtrace in parseDecorationColor(raw, backtrace).map(Optional.some) },
]

func parseDecorations(_ raw: OrderedJson, _ backtrace: ConfigBacktrace, _ c: inout ConfigParserContext) -> DecorationsConfig {
    parseNonEmptyTable(raw, DecorationsConfig(), decorationsParser, backtrace, &c)
}

private func parseDecorationColors(_ raw: OrderedJson, _ backtrace: ConfigBacktrace, _ c: inout ConfigParserContext) -> DecorationColors {
    parseNonEmptyTable(raw, DecorationColors(), decorationColorsParser, backtrace, &c)
}

private func colorSetParser(default initial: DecorationColorSet) -> @Sendable (OrderedJson, ConfigBacktrace, inout ConfigParserContext) -> DecorationColorSet {
    { raw, backtrace, c in parseDecorationColorSet(raw, initial, backtrace, &c) }
}

/// Unspecified keys fall back to i3 defaults of the corresponding class.
/// Like in i3, unspecified 'child-border' falls back to 'background'
private func parseDecorationColorSet(
    _ raw: OrderedJson,
    _ initial: DecorationColorSet,
    _ backtrace: ConfigBacktrace,
    _ c: inout ConfigParserContext,
) -> DecorationColorSet {
    var initial = initial
    if raw.asDictOrNil?["background"] != nil && raw.asDictOrNil?["child-border"] == nil {
        initial._childBorder = nil
    }
    return parseNonEmptyTable(raw, initial, decorationColorSetParser, backtrace, &c)
}

private func parseDecorationColor(_ raw: OrderedJson, _ backtrace: ConfigBacktrace) -> ResOrConfigParseDiagnostic<DecorationColor> {
    parseString(raw, backtrace).flatMap {
        DecorationColor(hex: $0)
            .toResult(.init(backtrace, "Can't parse color '\($0)'. Expected format: '#rrggbb' or '#rrggbbaa'"))
    }
}

private func parseTitleBarMode(_ raw: OrderedJson, _ backtrace: ConfigBacktrace) -> ResOrConfigParseDiagnostic<DecorationsTitleBarMode> {
    parseString(raw, backtrace).flatMap {
        DecorationsTitleBarMode(rawValue: $0)
            .toResult(.init(backtrace, "Can't parse title-bar '\($0)'. Possible values: none|normal"))
    }
}

private func parseNonNegativeInt(_ raw: OrderedJson, _ backtrace: ConfigBacktrace) -> ResOrConfigParseDiagnostic<Int> {
    parseInt(raw, backtrace).filter(.init(backtrace, "Must be a non-negative number")) { $0 >= 0 }
}

private func parsePositiveInt(_ raw: OrderedJson, _ backtrace: ConfigBacktrace) -> ResOrConfigParseDiagnostic<Int> {
    parseInt(raw, backtrace).filter(.init(backtrace, "Must be a positive number")) { $0 > 0 }
}
