import KingletKit
import Foundation

extension ConnectionProblem {
    /// What the user should know and do, without TLS jargon.
    var title: LocalizedStringResource {
        switch self {
        case .invalidURL: "Server address not valid"
        case .invalidCertificate: "Not a certificate"
        case .localNetworkDenied: "Local network access is off"
        case .unreachable: "Server not reachable"
        case .torUnavailable: "Tor not connected"
        case .slowServer: "Server answers too slowly"
        case .untrustedCertificate: "Server not trusted"
        case .fingerprintMismatch: "Server certificate changed"
        case .certificateNameMismatch: "Certificate is for another address"
        case .protocolTooOld: "Server too old"
        case .wrongChain: "Server not on the BLAKE2b chain"
        case .impossibleData: "Server sent impossible data"
        case .other: "Connection failed"
        }
    }

    /// The advice, with the library's own error text after it only when Advanced is on:
    /// it helps when reporting a problem but means nothing to most people.
    var advice: LocalizedStringResource {
        guard let detail, UserDefaults.standard.bool(forKey: "showDetails") else { return plainAdvice }
        return "\(plainAdvice) (\(detail))"
    }

    /// The library's error text, where there is one.
    private var detail: String? {
        switch self {
        case .unreachable(let d), .torUnavailable(let d), .slowServer(let d),
             .certificateNameMismatch(let d), .wrongChain(let d), .impossibleData(let d), .other(let d): d
        default: nil
        }
    }

    private var plainAdvice: LocalizedStringResource {
        switch self {
        case .invalidURL:
            "Use ssl://host:port, for example ssl://192.168.1.10:50002. Unencrypted tcp:// works only with an .onion address."
        case .invalidCertificate:
            "Import the server's CA certificate (a .pem or .crt file starting with BEGIN CERTIFICATE)."
        case .localNetworkDenied:
            "Allow Kinglet in Settings › Privacy & Security › Local Network, then try again."
        case .unreachable:
            "Check that the server is running and that this device can reach it."
        case .torUnavailable:
            "Onion addresses need Tor. Start your Tor app and wait until it is connected. If it still fails, update or restart the app."
        case .slowServer:
            "The connection works, but an answer took too long. Over Tor this is common right after it connects. Try again."
        case .untrustedCertificate:
            "The server's certificate is not one Kinglet trusts for this address. Either the server was set up with another certificate, or something between you and the server is impersonating it. Do not continue until this is resolved."
        case .fingerprintMismatch:
            "The server no longer shows the certificate you saved. First check that you are on the network you use for it. If you reinstalled, restored or reset your server, trust the new certificate under Settings › Server. If you did none of that, someone may be in between. Do not trust it."
        case .certificateNameMismatch:
            "The certificate is valid, but not for this address. Use the address the certificate was issued for."
        case .protocolTooOld(let version):
            "The server speaks Electrum protocol \(version). Kinglet needs 1.4 or later. Update the server."
        case .wrongChain:
            "This server follows a different chain, possibly bitcoin. Balances from it would be wrong."
        case .impossibleData:
            "The server sent something no real chain can hold. Nothing from it was kept. Use another server."
        case .other:
            "Try again. If it keeps failing, turn on Advanced mode in Settings to see the error."
        }
    }
}
