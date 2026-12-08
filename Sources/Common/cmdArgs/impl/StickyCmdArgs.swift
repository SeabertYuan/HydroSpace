public struct StickyCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .sticky,
        help: sticky_help_generated,
        flags: [
            "--window-id": windowIdSubArgParser(),
        ],
        posArgs: [newMandatoryPosArgParser(\.action, parseStickyAction, placeholder: StickyCmdArgs.Action.unionLiteral)],
    )

    public var action: Lateinit<Action> = .uninitialized

    public init(rawArgs: [String], action: Action) {
        self.commonState = .init(rawArgs.slice)
        self.action = .initialized(action)
    }

    /// i3: `sticky enable|disable|toggle`
    public enum Action: String, CaseIterable, Equatable, Sendable {
        case enable, disable, toggle
    }
}

private func parseStickyAction(i: PosArgParserInput) -> ParsedCliArgs<StickyCmdArgs.Action> {
    .init(parseEnum(i.arg, StickyCmdArgs.Action.self), advanceBy: 1)
}
