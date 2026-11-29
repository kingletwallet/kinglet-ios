import Darwin
import Foundation
import Testing
@testable import KingletKit

/// The trace must never take the app down. When the Mac that launched it with
/// `devicectl --console` loses the phone (flight mode, Wi-Fi gone), stderr is a pipe nobody
/// reads, and FileHandle.write(_:) raised an exception there: a crash on the next log line.
struct DebugLogTests {
    @Test func aClosedStderrDoesNotCrash() {
        signal(SIGPIPE, SIG_IGN)
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        let saved = dup(STDERR_FILENO)
        dup2(ends[1], STDERR_FILENO)
        close(ends[1])
        close(ends[0])
        DebugLog.log("nobody reads this")
        dup2(saved, STDERR_FILENO)
        close(saved)
    }
}
