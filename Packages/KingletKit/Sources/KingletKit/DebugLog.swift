import Foundation

/// Connection and sync trace for development, written unbuffered to stderr so that
/// `devicectl device process launch --console` captures it. Debug builds only.
/// Never pass descriptors, addresses, amounts or other wallet data: hosts, timings and
/// error strings only.
public enum DebugLog {
    public static func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        let line = "[kinglet \(stamp.string(from: Date()))] \(message())\n"
        // The throwing write: the old one raised an exception, a crash, when the Mac that
        // launched the app stopped reading (flight mode, Wi-Fi gone).
        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
        #endif
    }

    /// The host part of a server URL, for log lines.
    public static func host(_ url: String) -> String {
        ServerConfig.host(of: url)
    }

    /// Seconds since `start`, one decimal.
    public static func since(_ start: Date) -> String {
        String(format: "%.1fs", Date().timeIntervalSince(start))
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}
