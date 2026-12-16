import Common
import Darwin
import Foundation

/// Holds an advisory lock for the process lifetime. Unlike the socket, this file must never be unlinked while a
/// server is running: replacing it would let another process lock a different inode at the same path.
final class ServerInstanceLock: Sendable {
    private let descriptor: Int32

    init(path: String) throws {
        let fd = path.withCString { unsafe Darwin.open($0, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR) }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(fd)
            throw error
        }
        descriptor = fd
    }

    deinit { close(descriptor) }
}

/// Keep the pre-rename fork's lock too: changing the bundle/socket identity must not let an older HydroSpace
/// process keep its overlays alive beside the renamed app. These are locks only; never remove or take over sockets.
func serverInstanceLockPaths(directory: URL, user: String) -> [String] {
    let legacyAppId = isDebug ? "bobko.aerospace.debug" : "bobko.aerospace"
    return [hydroSpaceAppId, legacyAppId].map { directory.appending(component: "\($0)-\(user).sock.lock").path }
}

@MainActor private var serverInstanceLocks: [ServerInstanceLock] = []

/// Run before installing termination handlers or touching windows, config, hotkeys or the socket. A rejected second
/// instance must not run normal shutdown, which would restore windows and overwrite the active instance's layout.
@MainActor
func acquireServerInstanceLockOrExit() {
    do {
        serverInstanceLocks = try serverInstanceLockPaths(directory: URL(filePath: "/tmp"), user: unixUserName)
            .map { try ServerInstanceLock(path: $0) }
    } catch {
        let message = """
            HydroSpace could not acquire its single-instance lock: \(error).
            Another instance may already be running. Quit it before starting HydroSpace again.
            """
        FileHandle.standardError.write(Data((message + "\n").utf8))
        Darwin.exit(EXIT_FAILURE)
    }
}
