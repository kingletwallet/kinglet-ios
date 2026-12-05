import Foundation

/// A server address read from a QR code, such as the one StartOS shows for an Electrum
/// interface (`ssl://host:port`, or `tcp://…onion:port` with SSL off). The code is hostile
/// input; the result only fills the address field, and connecting is still the user's step.
public enum ScannedServer {
    /// Longer than any address the field accepts (a v3 onion host is 62 characters).
    static let maximumLength = 300

    /// The address in the form the server screen takes, or nil when the code holds none.
    /// A bare `host:port` gets `ssl://`, or `tcp://` for an onion host, as the field footer says.
    public static func url(from code: String) -> String? {
        var text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= maximumLength else { return nil }
        if text.hasSuffix("/") { text.removeLast() }
        let scheme: String
        let hostPort: String
        if let match = text.wholeMatch(of: /(?i)(ssl|tcp):\/\/(.+)/) {
            scheme = match.1.lowercased()
            hostPort = String(match.2)
        } else if text.contains("://") {
            return nil
        } else {
            hostPort = text
            scheme = ServerConfig.host(of: text).lowercased().hasSuffix(".onion") ? "tcp" : "ssl"
        }
        guard let parts = hostPort.wholeMatch(of: /([A-Za-z0-9.\-]+):([0-9]{1,5})/),
              let port = Int(parts.2), (1...65535).contains(port)
        else { return nil }
        let url = "\(scheme)://\(parts.1.lowercased()):\(port)"
        switch scheme {
        case "tcp": return ServerConfig.isPlainOnion(url) ? url : nil
        default: return url
        }
    }
}
