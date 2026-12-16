@testable import AppBundle
import Darwin
import Foundation
import Testing

// Fork briefly inherits other tests' descriptors until exec applies O_CLOEXEC. Don't let a parallel subprocess
// retain the lock while another test asserts that closing its last descriptor releases it immediately.
@Suite(.serialized)
struct ServerInstanceLockTest {
    @Test func testRejectsSecondInstanceAndReleasesOnClose() throws {
        let path = FileManager.default.temporaryDirectory.appending(component: "hydrospace-lock-test-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let first = try ServerInstanceLock(path: path)
            try withExtendedLifetime(first) {
                do {
                    _ = try ServerInstanceLock(path: path)
                    Issue.record("A second instance must not acquire the same lock")
                } catch let error as POSIXError {
                    #expect(error.code == .EAGAIN)
                }
                // A different app identity (e.g. release vs. debug) can hold an independent lock.
                let otherPath = path + ".other"
                defer { try? FileManager.default.removeItem(atPath: otherPath) }
                let other = try ServerInstanceLock(path: otherPath)
                withExtendedLifetime(other) {}
            }
        }
        let replacement = try ServerInstanceLock(path: path)
        withExtendedLifetime(replacement) {}
    }

    @Test func testCrossProcessLockSurvivesSuspensionAndReleasesAfterForcedExit() throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: "hydrospace-lock-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appending(component: "instance.lock").path
        let ready = Pipe()
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sh")
        // lockf uses the same BSD flock locks as ServerInstanceLock. FD 9 retains the lock in the child after
        // lockf exits. exec closes unrelated inherited FDs, mirroring the app's O_CLOEXEC discipline.
        child.arguments = ["-c", "exec 9>>\"$1\"; /usr/bin/lockf -s -t 0 9 || exit 1; echo ready; exec /bin/sleep 30", "sh", path]
        child.standardOutput = ready
        try child.run()
        defer {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            child.waitUntilExit()
        }
        #expect(String(data: ready.fileHandleForReading.availableData, encoding: .utf8) == "ready\n")
        #expect(throws: POSIXError.self) { try ServerInstanceLock(path: path) }
        #expect(kill(child.processIdentifier, SIGSTOP) == 0)
        // Ctrl-Z stops execution but does NOT release the lock (or WindowServer panels/hotkeys).
        #expect(throws: POSIXError.self) { try ServerInstanceLock(path: path) }
        #expect(kill(child.processIdentifier, SIGKILL) == 0)
        child.waitUntilExit()
        let replacement = try ServerInstanceLock(path: path)
        withExtendedLifetime(replacement) {}
    }

    @Test func testChildProcessCannotAcquireParentLock() throws {
        let path = FileManager.default.temporaryDirectory.appending(component: "hydrospace-lock-test-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let parent = try ServerInstanceLock(path: path)
        try withExtendedLifetime(parent) {
            let child = Process()
            child.executableURL = URL(filePath: "/usr/bin/lockf")
            child.arguments = ["-s", "-k", "-t", "0", path, "/usr/bin/true"]
            try child.run()
            child.waitUntilExit()
            #expect(child.terminationStatus == 75) // EX_TEMPFAIL: held by another process
        }
    }

    @Test func testDoesNotFollowSymlink() throws {
        let path = FileManager.default.temporaryDirectory.appending(component: "hydrospace-lock-test-\(UUID().uuidString)").path
        let target = path + ".target"
        defer {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: target)
        }
        #expect(FileManager.default.createFile(atPath: target, contents: Data()))
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
        #expect(throws: POSIXError.self) { try ServerInstanceLock(path: path) }
    }
}
