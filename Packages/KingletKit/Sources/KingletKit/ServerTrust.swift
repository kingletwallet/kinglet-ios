import BitcoinDevKit
import CryptoKit
import Foundation
import Security

/// The SHA-256 fingerprint of a DER certificate, shown as uppercase hex pairs joined by colons
/// ("F6:33:72:…"), the form openssl and StartOS use.
public struct CertificateFingerprint: Hashable, Sendable, CustomStringConvertible {
    public let bytes: Data

    /// Parses exactly one fingerprint: 64 hex digits, optionally separated by colons or spaces.
    public init?(_ text: String) {
        let hex = text.filter { $0 != ":" && !$0.isWhitespace }
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        var bytes = Data(capacity: 32)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.bytes = bytes
    }

    /// The fingerprint of a DER certificate.
    public init(der: Data) {
        bytes = Data(SHA256.hash(data: der))
    }

    /// The fingerprint of the first certificate in a PEM text, e.g. an imported CA file.
    public init?(pem: String) {
        guard let begin = pem.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = pem.range(of: "-----END CERTIFICATE-----", range: begin.upperBound..<pem.endIndex),
              let der = Data(base64Encoded: String(pem[begin.upperBound..<end.lowerBound].filter { !$0.isWhitespace }))
        else { return nil }
        self.init(der: der)
    }

    /// Every SHA-256 fingerprint in a piece of text, e.g. the clipboard after copying from the
    /// server's admin page or `openssl x509 -fingerprint -sha256` output. It may be broken
    /// over lines.
    public static func all(in text: String) -> [CertificateFingerprint] {
        text.matches(of: /\b(?:[0-9A-Fa-f]{2}[:\s]{0,2}){31}[0-9A-Fa-f]{2}\b/).compactMap { Self(String($0.output)) }
    }

    public var description: String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// The first and last four pairs, for showing large.
    public var short: String {
        let pairs = description.split(separator: ":")
        return pairs.prefix(4).joined(separator: ":") + " … " + pairs.suffix(4).joined(separator: ":")
    }
}

/// How the app decides it is talking to the user's server.
public enum ServerTrust: Equatable, Sendable {
    /// Pinned to one certificate in the server's chain: a CA (e.g. the StartOS root CA, with
    /// the host checked) or the server's own self-signed certificate (e.g. myNode).
    case fingerprint(CertificateFingerprint)
    /// A certificate from a public CA (e.g. Let's Encrypt) that is valid for the host.
    case publicCertificate
    /// Pinned to a CA certificate imported as PEM; the host is checked.
    case caCertificate(pem: String)
    /// No certificate: a `tcp://` onion service, whose address Tor checks.
    case onion

    /// The certificate this trust is locked to; nil for a public certificate.
    public var pinnedFingerprint: CertificateFingerprint? {
        switch self {
        case .fingerprint(let fingerprint): fingerprint
        case .caCertificate(let pem): CertificateFingerprint(pem: pem)
        case .publicCertificate, .onion: nil
        }
    }
}

/// The certificates a server presented, fetched before anything is trusted.
public struct ServerChain: Equatable, Sendable {
    public struct Certificate: Equatable, Sendable {
        public let der: Data
        public let fingerprint: CertificateFingerprint

        /// The subject's common name or similar, e.g. "murky-sails Local Root CA".
        public var summary: String? {
            guard let cert = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
            return SecCertificateCopySubjectSummary(cert) as String?
        }
    }

    /// In the order the server sent them, its own certificate first.
    public let certificates: [Certificate]
    /// Valid for the host under the public web roots, so no pin is needed.
    public let publiclyTrusted: Bool

    public init(certificates: [Certificate], publiclyTrusted: Bool) {
        self.certificates = certificates
        self.publiclyTrusted = publiclyTrusted
    }

    init(_ fetched: ServerCertificates) {
        certificates = fetched.chain.compactMap { cert in
            CertificateFingerprint(cert.sha256).map { Certificate(der: cert.der, fingerprint: $0) }
        }
        publiclyTrusted = fetched.publiclyTrusted
    }

    /// The certificate to pin when the user has nothing to compare with: the top of the chain,
    /// which is the root CA when the server sends it (StartOS does), and the server's own
    /// certificate when it is self-signed. A root lasts for years; the server's certificate
    /// under it is renewed without the app noticing.
    public var anchor: Certificate? { certificates.last }

    /// What to trust when there is nothing to compare with: the public roots when they vouch
    /// for the host, otherwise a pin on the anchor. Nil when the server sent no certificate.
    public var defaultTrust: ServerTrust? {
        if publiclyTrusted { return .publicCertificate }
        return anchor.map { .fingerprint($0.fingerprint) }
    }

    /// What to trust instead of `saved` when a pinned server fails its check: `defaultTrust`,
    /// unless that is the pin already saved (e.g. an expired server certificate under the same
    /// root), which trusting again would not fix. Nil for a saved public certificate.
    public func replacement(for saved: ServerTrust) -> ServerTrust? {
        guard saved != .publicCertificate, let trust = defaultTrust,
              trust.pinnedFingerprint == nil || trust.pinnedFingerprint != saved.pinnedFingerprint
        else { return nil }
        return trust
    }

    /// The certificate in this chain whose fingerprint appears in `text` (the clipboard), if
    /// any. A fingerprint not in the chain matches nothing: it is not this server.
    public func certificate(matchingFingerprintIn text: String) -> Certificate? {
        let found = Set(CertificateFingerprint.all(in: text))
        return certificates.last { found.contains($0.fingerprint) }
    }
}
