import Common
import Darwin
import Foundation

let cliClientVersionAndHash: String = "\(hydroSpaceAppVersion) \(gitHash)"

func hasStdin() -> Bool {
    isatty(STDIN_FILENO) != 1
}
