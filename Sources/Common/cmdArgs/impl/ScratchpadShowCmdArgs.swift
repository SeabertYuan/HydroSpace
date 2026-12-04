public struct ScratchpadShowCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .scratchpadShow,
        help: scratchpad_show_help_generated,
        flags: [
            // Unlike in other commands, --window-id is a criterion (like in i3 '[con_id=...] scratchpad show').
            // It doesn't override the focus
            "--window-id": windowIdSubArgParser(),
            "--app-bundle-id": singleValueSubArgParser(\.appBundleId, "<app-bundle-id>", Result.success),
        ],
        posArgs: [],
        conflictingFlags: [
            ["--window-id", "--app-bundle-id"],
        ],
    )

    public var appBundleId: String? = nil
}
