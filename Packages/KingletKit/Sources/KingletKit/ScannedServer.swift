import Foundation

/// A server address read from a QR code, such as the one StartOS shows for an Electrum
/// interface (`ssl://host:port`, its onion address too), or `tcp://…onion:port`. The code is hostile
/// input; the result only fills the address field, and connecting is still the user's step.
public enum ScannedServer {
    /// Longer than any address the field accepts (a v3 onion host is 62 characters).
    static let maximumLength = 300

    /// The address in the form the server screen takes, or nil when the code holds none.
    /// A bare `host:port` gets `ssl://`, or `tcp://` for an onion host on 50001, Electrum's plain
    /// TCP port. StartOS serves its onion address over TLS on 50002, where `tcp://` would fail.
    public static func url(from code: String) -> String? {
        var text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= maximumLength else { return nil }
        if text.hasSuffix("/") { text.removeLast() }
        let given: String?
        let hostPort: String
        if let match = text.wholeMatch(of: /(?i)(ssl|tcp):\/\/(.+)/) {
            given = match.1.lowercased()
            hostPort = String(match.2)
        } else if text.contains("://") {
            return nil
        } else {
            given = nil
            hostPort = text
        }
        guard let parts = hostPort.wholeMatch(of: /([A-Za-z0-9.\-]+):([0-9]{1,5})/),
              let port = Int(parts.2), (1...65535).contains(port)
        else { return nil }
        let host = parts.1.lowercased()
        let scheme = given ?? (host.hasSuffix(".onion") && port == 50001 ? "tcp" : "ssl")
        let url = "\(scheme)://\(host):\(port)"
        switch scheme {
        case "tcp": return ServerConfig.isPlainOnion(url) ? url : nil
        default: return url
        }
    }
}
