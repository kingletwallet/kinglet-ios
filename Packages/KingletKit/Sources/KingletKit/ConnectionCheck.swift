import BitcoinDevKit
import Foundation
import Network

/// The user's Electrum server: an `ssl://host:port` URL, or `tcp://` for an onion service, and
/// how the app recognises it.
public struct ServerConfig: Equatable, Sendable {
    public var url: String
    public var trust: ServerTrust

    public init(url: String, trust: ServerTrust) {
        self.url = url
        self.trust = trust
    }

    /// A server pinned to an imported CA certificate (on StartOS: the "Local Root CA").
    public init(url: String, caCertificatePEM: String) {
        self.init(url: url, trust: .caCertificate(pem: caCertificatePEM))
    }

    /// The imported CA certificate, when the server is pinned to one.
    public var caCertificatePEM: String? {
        if case .caCertificate(let pem) = trust { pem } else { nil }
    }

    /// An onion service, reached through Tor (Orbot running as the system VPN).
    public var isOnion: Bool {
        Self.host(of: url).lowercased().hasSuffix(".onion")
    }

    /// The host part of a server URL.
    static func host(of url: String) -> String {
        let hostPort = url.trimmingCharacters(in: .whitespacesAndNewlines).replacing(/^(ssl|tcp):\/\//, with: "")
        return String(hostPort.split(separator: ":").first ?? "")
    }

    /// A `tcp://` URL of a v3 onion service, the only server reached without TLS. The address
    /// is the service's own public key and Tor checks it, so there is nothing left to pin.
    public static func isPlainOnion(_ url: String) -> Bool {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
            .wholeMatch(of: /tcp:\/\/[a-z2-7]{55}d\.onion:[0-9]{1,5}/.ignoresCase()) != nil
    }

    /// Seconds to wait for each read and write. Over Tor a fresh circuit and a batch of large
    /// coinbase transactions take well over 10 s (os error 35 on device, 14 Oct 2026).
    var timeoutSeconds: UInt8 { isOnion ? 60 : 10 }
}

extension ServerConfig: Codable {
    // Flat keys, so a server saved before fingerprints existed ({url, caCertificatePEM})
    // still decodes, as a CA certificate pin.
    private enum CodingKeys: String, CodingKey { case url, trust, fingerprint, caCertificatePEM }
    private enum Kind: String, Codable { case fingerprint, publicCertificate, caCertificate, onion }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        switch try c.decodeIfPresent(Kind.self, forKey: .trust) ?? .caCertificate {
        case .fingerprint:
            let text = try c.decode(String.self, forKey: .fingerprint)
            guard let fingerprint = CertificateFingerprint(text) else {
                throw DecodingError.dataCorruptedError(forKey: .fingerprint, in: c,
                                                       debugDescription: "not a SHA-256 fingerprint")
            }
            trust = .fingerprint(fingerprint)
        case .publicCertificate:
            trust = .publicCertificate
        case .caCertificate:
            trust = .caCertificate(pem: try c.decode(String.self, forKey: .caCertificatePEM))
        case .onion:
            trust = .onion
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        switch trust {
        case .fingerprint(let fingerprint):
            try c.encode(Kind.fingerprint, forKey: .trust)
            try c.encode(fingerprint.description, forKey: .fingerprint)
        case .publicCertificate:
            try c.encode(Kind.publicCertificate, forKey: .trust)
        case .caCertificate(let pem):
            try c.encode(Kind.caCertificate, forKey: .trust)
            try c.encode(pem, forKey: .caCertificatePEM)
        case .onion:
            try c.encode(Kind.onion, forKey: .trust)
        }
    }
}

/// What a successful check found.
public struct ConnectionReport: Equatable, Sendable {
    public let serverVersion: String
    public let protocolMax: String
    public let tipHeight: UInt32
}

/// Connects to the server and checks everything that must hold before syncing: pinned TLS or
/// an onion address, Electrum protocol 1.4, and the BLAKE2b chain.
public enum ConnectionCheck {
    public static let requiredProtocol = "1.4"

    /// Static checks that need no network.
    public static func validate(_ config: ServerConfig) throws(ConnectionProblem) {
        let url = config.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .onion = config.trust {
            guard ServerConfig.isPlainOnion(url) else { throw .invalidURL }
        } else {
            guard url.wholeMatch(of: /ssl:\/\/[A-Za-z0-9.\-]+:[0-9]{1,5}/) != nil else { throw .invalidURL }
        }
        if case .caCertificate(let pem) = config.trust, !pem.contains("-----BEGIN CERTIFICATE-----") {
            throw .invalidCertificate
        }
    }

    /// Fetches the certificates the server presents, without trusting them or sending it
    /// anything, so the user can compare the fingerprint before saving.
    public static func fetchChain(url: String) async throws(ConnectionProblem) -> ServerChain {
        let config = ServerConfig(url: url.trimmingCharacters(in: .whitespacesAndNewlines),
                                  trust: .publicCertificate)
        try validate(config)
        let started = Date()
        DebugLog.log("fetch chain: start \(DebugLog.host(config.url))")
        let result = await Task.detached { () -> Result<ServerChain, ConnectionProblem> in
            do {
                let fetched = try fetchServerCertificates(url: config.url, timeout: config.timeoutSeconds)
                return .success(ServerChain(fetched))
            } catch {
                return .failure(.classify(error))
            }
        }.value
        DebugLog.log("fetch chain: end after \(DebugLog.since(started))")
        switch result {
        case .success(let chain) where chain.certificates.isEmpty:
            throw .other("the server sent no certificate")
        case .success(let chain):
            return chain
        case .failure(let problem):
            throw await diagnose(problem, url: config.url)
        }
    }

    /// Runs the full check. Blocking network calls run off the caller's actor.
    public static func run(_ config: ServerConfig) async throws(ConnectionProblem) -> ConnectionReport {
        try validate(config)
        let started = Date()
        DebugLog.log("test connection: start \(DebugLog.host(config.url))")
        defer { DebugLog.log("test connection: end after \(DebugLog.since(started))") }
        let result = await Task.detached { () -> Result<ConnectionReport, ConnectionProblem> in
            do {
                return .success(try check(config))
            } catch let problem as ConnectionProblem {
                return .failure(problem)
            } catch {
                return .failure(.classify(error))
            }
        }.value
        switch result {
        case .success(let report):
            return report
        case .failure(let problem):
            throw await diagnose(problem, url: config.url)
        }
    }

    /// Replaces "unreachable" with `.torUnavailable` or `.localNetworkDenied` when that is the
    /// reason.
    static func diagnose(_ problem: ConnectionProblem, url: String) async -> ConnectionProblem {
        DebugLog.log("problem: \(problem)")
        guard case .unreachable(let detail) = problem else { return problem }
        // iOS resolves an onion name only through a Tor app running as the system VPN, and
        // answers every other lookup of one as unknown (seen 2 Nov 2026 with a lying DNS). So a
        // failed lookup means Tor is off; any other failure is the server or the way to it.
        // The local network is not involved either way.
        if ServerConfig(url: url, trust: .publicCertificate).isOnion {
            let lookup = ["nodename nor servname", "failed to lookup", "Name or service not known"]
            return lookup.contains(where: { detail.localizedStandardContains($0) }) ? .torUnavailable(detail) : problem
        }
        if await localNetworkDenied(url) { return .localNetworkDenied }
        return problem
    }

    private static func check(_ config: ServerConfig) throws -> ConnectionReport {
        try verify(try connect(config))
    }

    /// Opens a pinned TLS connection, or a plain one to an onion service. Blocking; call off
    /// the main actor.
    static func connect(_ config: ServerConfig) throws -> ElectrumClient {
        let url = config.url.trimmingCharacters(in: .whitespacesAndNewlines)
        let started = Date()
        DebugLog.log("connect: \(DebugLog.host(url)) timeout \(config.timeoutSeconds)s trust \(config.trust.logName)")
        do {
            // retry 0: a retry would only add its own wait; AllAttemptsErrored now carries the causes.
            #if DEBUG
            logLookup(url)
            #endif
            let client: ElectrumClient
            switch config.trust {
            case .fingerprint(let fingerprint):
                client = try ElectrumClient(url: url, timeout: config.timeoutSeconds, retry: 0,
                                            certificateFingerprint: fingerprint.description)
            case .publicCertificate:
                client = try ElectrumClient(url: url, timeout: config.timeoutSeconds, retry: 0,
                                            validateDomain: true)
            case .caCertificate(let pem):
                client = try ElectrumClient(url: url, timeout: config.timeoutSeconds, retry: 0,
                                            caCertificate: pem)
            case .onion:
                client = try ElectrumClient(url: url, timeout: config.timeoutSeconds, retry: 0)
            }
            DebugLog.log("connect: open after \(DebugLog.since(started))")
            return client
        } catch {
            DebugLog.log("connect: failed after \(DebugLog.since(started)): \(error)")
            throw error
        }
    }

    #if DEBUG
    /// How long the name lookup takes on its own, to tell a slow lookup (Orbot waking up) from
    /// a slow TCP connect. It warms the resolver cache, so the connect after it is the rest.
    private static func logLookup(_ url: String) {
        let host = DebugLog.host(url)
        let started = Date()
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, nil, &result)
        if let result { freeaddrinfo(result) }
        DebugLog.log("lookup: \(status == 0 ? "ok" : "failed \(status)") after \(DebugLog.since(started))")
    }
    #endif

    /// Checks chain and protocol on an open connection. Blocking; call off the main actor.
    static func verify(_ client: ElectrumClient) throws -> ConnectionReport {
        // Chain first: "this is not a BLAKE2b server" matters more than "too old" for a
        // bitcoin server.
        let raw = try client.blockHeaderRaw(height: UInt64(ChainCheck.checkpointHeight))
        if case .wrongChain(let why) = ChainCheck.verify(rawHeaderAtCheckpoint: Data(raw)) {
            throw ConnectionProblem.wrongChain(why)
        }
        let features = try client.serverFeatures()
        guard versionAtLeast(features.protocolMax, requiredProtocol) else {
            throw ConnectionProblem.protocolTooOld(features.protocolMax)
        }
        let tip = try client.blockHeadersSubscribe()
        // A height from 500 000 000 on reads as a timestamp (LOCK_TIME_THRESHOLD).
        guard tip.height < 500_000_000 else {
            throw ConnectionProblem.wrongChain("tip at height \(tip.height)")
        }
        return ConnectionReport(serverVersion: features.serverVersion, protocolMax: features.protocolMax,
                                tipHeight: UInt32(tip.height))
    }

    /// Compares dotted version strings numerically ("1.10" > "1.6").
    static func versionAtLeast(_ version: String, _ minimum: String) -> Bool {
        let a = version.split(separator: ".").map { Int($0) ?? 0 }
        let b = minimum.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return true
    }

    /// Asks Network.framework why the host is unreachable; iOS reports a local network
    /// denial there by name, while the TLS stack only sees "Network is down".
    private static func localNetworkDenied(_ url: String) async -> Bool {
        let hostPort = url.replacing("ssl://", with: "").split(separator: ":")
        guard hostPort.count == 2, let port = NWEndpoint.Port(String(hostPort[1])) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(String(hostPort[0])), port: port, using: .tcp)
        let denied = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = OnceFlag()
            connection.stateUpdateHandler = { state in
                switch state {
                case .waiting:
                    let reason = connection.currentPath?.unsatisfiedReason
                    if once.claim() { continuation.resume(returning: reason == .localNetworkDenied) }
                case .ready, .failed, .cancelled:
                    if once.claim() { continuation.resume(returning: false) }
                default:
                    break
                }
            }
            connection.start(queue: .global())
            // While the local network prompt is unanswered iOS can leave the connection in
            // .preparing indefinitely; without this the check would hang forever.
            Task {
                try? await Task.sleep(for: .seconds(5))
                if once.claim() { continuation.resume(returning: false) }
            }
        }
        connection.cancel()
        return denied
    }
}

/// Resumes a continuation once, whatever order the state callbacks arrive in.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

private extension ServerTrust {
    var logName: String {
        switch self {
        case .fingerprint: "fingerprint"
        case .publicCertificate: "public"
        case .caCertificate: "ca"
        case .onion: "onion"
        }
    }
}
