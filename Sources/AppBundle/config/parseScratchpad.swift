import Common

/// See dev-docs/hydrospace-scratchpad.md
struct ScratchpadConfig: Withable, Equatable {
    /// The size that a "fresh" scratchpad window gets when it's shown for the first time.
    /// In percent of the monitor's visible area. 0 means "keep the window's own size"
    var windowWidthPercent: Int = 50 // i3 default
    var windowHeightPercent: Int = 75 // i3 default
    /// Shown scratchpad windows are sticky by default (they follow the visible workspace of their monitor).
    /// i3 doesn't do it by default, but that's what i3 users configure anyway. See dev-docs/hydrospace-sticky.md
    var sticky: Bool = true
}

private let scratchpadParser: [String: any ParserProtocol<ScratchpadConfig>] = [
    "window-width-percent": Parser(\.windowWidthPercent, parsePercent),
    "window-height-percent": Parser(\.windowHeightPercent, parsePercent),
    "sticky": Parser(\.sticky, parseBool),
]

func parseScratchpad(_ raw: OrderedJson, _ backtrace: ConfigBacktrace, _ c: inout ConfigParserContext) -> ScratchpadConfig {
    parseNonEmptyTable(raw, ScratchpadConfig(), scratchpadParser, backtrace, &c)
}

private func parsePercent(_ raw: OrderedJson, _ backtrace: ConfigBacktrace) -> ResOrConfigParseDiagnostic<Int> {
    parseInt(raw, backtrace).flatMap {
        (0 ... 100).contains($0) ? .success($0) : .failure(.init(backtrace, "Must be in [0, 100] range"))
    }
}
