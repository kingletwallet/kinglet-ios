import Foundation

/// Why a connection to the user's Electrum server failed, in terms the app can explain.
public enum ConnectionProblem: Error, Equatable, Sendable {
    /// The URL is not `ssl://host:port`. Plain `tcp://` is refused, except to an onion service:
    /// everywhere else the server must be pinned.
    case invalidURL
    /// The CA certificate is not a PEM certificate.
    case invalidCertificate
    /// iOS blocked access to the local network for this app (Settings > Privacy > Local Network).
    case localNetworkDenied
    /// The server could not be reached: refused, timed out, unknown host, or no network.
    case unreachable(String)
    /// An onion address could not be reached: Orbot is off, outdated, or still connecting.
    case torUnavailable(String)
    /// The connection was open but the server did not answer in time (a read timed out).
    case slowServer(String)
    /// The server's certificate does not chain to the pinned CA (wrong CA, or someone in between).
    case untrustedCertificate
    /// No certificate the server presents has the saved fingerprint: it got a new root
    /// certificate, it is another server, or someone is in between. Never accepted as is.
    case fingerprintMismatch
    /// The certificate is from the pinned CA but not for this host or IP address.
    case certificateNameMismatch(String)
    /// The server does not speak Electrum protocol 1.6, which 164 byte headers need.
    case protocolTooOld(String)
    /// The server is not on the BLAKE2b chain (e.g. a bitcoin server).
    case wrongChain(String)
    /// The server sent what no valid chain can hold, such as more than all the coins. Nothing
    /// of it is kept.
    case impossibleData(String)
    case other(String)

    /// Failures sooner than this are worth one more attempt over Tor.
    static let fastFailure: TimeInterval = 20

    /// A Tor circuit can die while the app is in the background, and a fresh one usually
    /// works, so a sync over Tor that failed fast is tried once more. One that failed slowly
    /// is not: Tor itself is struggling (49.6 s for a circuit on 14 Oct 2026), and a second
    /// wait of up to a minute would only delay the error. Certificate, chain and protocol
    /// problems do not go away by trying again.
    func worthRetrying(onion: Bool, after elapsed: TimeInterval) -> Bool {
        guard onion, elapsed < Self.fastFailure else { return false }
        switch self {
        case .unreachable, .slowServer, .other: return true
        default: return false
        }
    }

    /// Classifies an error reported by bdk-ffi / electrum-client / rustls. The strings are the
    /// ones observed on device (blake-bdk/pin-tls/device-run.log, device-sync-run3.log).
    public static func classify(_ error: Error) -> ConnectionProblem {
        DebugLog.log("raw error: \(error)")
        return classify(message: "\(error)")
    }

    static func classify(message m: String) -> ConnectionProblem {
        // bdk-ffi's CannotConnectError.ImpossibleData.
        if m.contains("impossible data") || m.contains("ImpossibleData") { return .impossibleData(m) }
        if m.contains("not valid for name") { return .certificateNameMismatch(m) }
        // electrum-client's FINGERPRINT_MISMATCH.
        if m.contains("matches the pinned fingerprint") { return .fingerprintMismatch }
        if m.contains("invalid peer certificate") || m.contains("UnknownIssuer") || m.contains("BadSignature") {
            return .untrustedCertificate
        }
        // A read that hits the socket timeout: EAGAIN, errno 35 on Darwin.
        if m.contains("os error 35") || m.contains("Resource temporarily unavailable") || m.contains("WouldBlock") {
            return .slowServer(m)
        }
        // A server that answered but refused TLS, or spoke something else. With a host of
        // several addresses this comes with the others' connection errors, and must not be
        // read as "not reachable": the server was reached.
        if m.contains("received fatal alert") || m.contains("received corrupt message") {
            return .other(m)
        }
        let unreachable = ["Connection refused", "timed out", "No route to host", "Host is down",
                           "Network is down", "Network is unreachable", "nodename nor servname",
                           "failed to lookup", "Name or service not known",
                           // A Tor app answers so when the onion service is not there (2 Nov 2026).
                           "Connection reset by peer"]
        if unreachable.contains(where: { m.localizedStandardContains($0) }) { return .unreachable(m) }
        // electrum-client tries every resolved address and, when the TCP connect fails for all
        // of them, reports AllAttemptsErrored (seen for a closed port and for iOS's local
        // network denial). Its causes, when known ones, were matched above.
        if m.hasPrefix("AllAttemptsErrored") { return .unreachable("could not connect") }
        if m.contains("ca_certificate") { return .invalidCertificate }
        return .other(m)
    }
}
