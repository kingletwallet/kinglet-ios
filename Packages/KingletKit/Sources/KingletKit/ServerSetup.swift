import Foundation
import Observation

/// The two network calls the server screens make, so tests can answer for the server.
public struct ServerProbe: Sendable {
    /// The certificates the server presents, trusting none of them.
    public var fetchChain: @Sendable (_ url: String) async throws(ConnectionProblem) -> ServerChain
    /// The full check with a given trust: TLS or an onion address, the Electrum protocol, the BLAKE2b chain.
    public var check: @Sendable (_ config: ServerConfig) async throws(ConnectionProblem) -> ConnectionReport
    /// When a check is said to have happened.
    public var now: @Sendable () -> Date

    public init(fetchChain: @escaping @Sendable (String) async throws(ConnectionProblem) -> ServerChain,
                check: @escaping @Sendable (ServerConfig) async throws(ConnectionProblem) -> ConnectionReport,
                now: @escaping @Sendable () -> Date = { .now }) {
        self.fetchChain = fetchChain
        self.check = check
        self.now = now
    }

    public static let live = ServerProbe(fetchChain: ConnectionCheck.fetchChain(url:), check: ConnectionCheck.run)
}

/// Adding a server: connect, decide what to trust, optionally compare the fingerprint with
/// the server's own, and save. Only a configuration that passed the full check with exactly
/// the trust it will be saved with can be saved.
@MainActor
@Observable
public final class ServerSetup {
    public enum Phase: Equatable {
        case address
        case connecting
        case failed(ConnectionProblem)
        case found(Found)
    }

    /// A server that answered and passed every check with `config`; not saved yet.
    public struct Found: Equatable {
        public internal(set) var config: ServerConfig
        public let report: ConnectionReport
        /// What the server presented; nil when it could not be fetched for an imported CA file.
        public let chain: ServerChain?
        /// The certificate the pin is on, when pinned by fingerprint.
        public let pinned: ServerChain.Certificate?
        public internal(set) var comparison: Comparison = .notYet
    }

    public enum Comparison: Equatable {
        case notYet
        /// The pasted fingerprint is the pinned certificate's.
        case matches
        /// The user compared the pinned fingerprint by eye. Kinglet cannot check this.
        case comparedByEye
        /// The pasted text held no fingerprint of this server.
        case noMatch
        /// The user chose a CA file before connecting.
        case chosenBefore
    }

    public enum CompareResult: Equatable {
        case matches
        case noMatch
        /// The server failed its check with the matched certificate; see `phase`.
        case failed
    }

    /// As typed. Any change makes the user connect again.
    public var url: String {
        didSet {
            guard url != oldValue else { return }
            attempt += 1
            phase = .address
        }
    }
    public private(set) var phase: Phase = .address
    private let probe: ServerProbe
    /// Bumped by every new attempt and every edit of the address, so the answer to an earlier
    /// one can never land on what is shown now.
    private var attempt = 0

    public init(url: String = "", probe: ServerProbe = .live) {
        self.url = url
        self.probe = probe
    }

    public var trimmedURL: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The configuration to save, once the server has passed its check with it.
    public var savable: ServerConfig? {
        if case .found(let found) = phase { found.config } else { nil }
    }

    /// Fetches the chain, picks what to trust, and checks the server with it. An onion service
    /// over `tcp://` has no chain: its address is what is trusted.
    public func connect() async {
        let mine = begin()
        let url = trimmedURL
        let result: Result<Found, ConnectionProblem>
        do throws(ConnectionProblem) {
            if ServerConfig.isPlainOnion(url) {
                result = .success(try await found(url, .onion, chain: nil, pinned: nil))
            } else {
                let chain = try await probe.fetchChain(url)
                guard mine == attempt else { return }
                guard let trust = chain.defaultTrust else { throw .other("the server sent no certificate") }
                result = .success(try await found(url, trust, chain: chain, pinned: chain.publiclyTrusted ? nil : chain.anchor))
            }
        } catch {
            result = .failure(error)
        }
        finish(mine, result)
    }

    /// Checks the server against an imported CA file.
    public func connect(pem: String) async {
        let mine = begin()
        let url = trimmedURL
        let result: Result<Found, ConnectionProblem>
        do throws(ConnectionProblem) {
            // Only for showing the server's name; the CA file decides.
            let chain = try? await probe.fetchChain(url)
            guard mine == attempt else { return }
            var found = try await found(url, .caCertificate(pem: pem), chain: chain, pinned: nil)
            found.comparison = .chosenBefore
            result = .success(found)
        } catch {
            result = .failure(error)
        }
        finish(mine, result)
    }

    /// Compares pasted text with the server's certificates. A match on another certificate
    /// than the pinned one (e.g. the server's own instead of its root) moves the pin there,
    /// after checking the server with it.
    public func compare(pasted text: String) async -> CompareResult {
        guard case .found(var found) = phase, let chain = found.chain else { return .noMatch }
        guard let cert = chain.certificate(matchingFingerprintIn: text) else {
            found.comparison = .noMatch
            phase = .found(found)
            return .noMatch
        }
        if cert != found.pinned {
            let mine = begin()
            do throws(ConnectionProblem) {
                found = try await self.found(found.config.url, .fingerprint(cert.fingerprint), chain: chain, pinned: cert)
            } catch {
                finish(mine, .failure(error))
                return .failed
            }
            guard mine == attempt else { return .failed }
        }
        found.comparison = .matches
        phase = .found(found)
        return .matches
    }

    /// Records that the user saw the same fingerprint on both screens. It only changes what
    /// is shown: the pin and the certificate stay as checked.
    public func confirmByEye() {
        guard case .found(var found) = phase else { return }
        found.comparison = .comparedByEye
        phase = .found(found)
    }

    private func begin() -> Int {
        attempt += 1
        phase = .connecting
        return attempt
    }

    private func finish(_ mine: Int, _ result: Result<Found, ConnectionProblem>) {
        guard mine == attempt else { return }
        switch result {
        case .success(let found): phase = .found(found)
        case .failure(let problem): phase = .failed(problem)
        }
    }

    private func found(_ url: String, _ trust: ServerTrust, chain: ServerChain?,
                       pinned: ServerChain.Certificate?) async throws(ConnectionProblem) -> Found {
        let config = ServerConfig(url: url, trust: trust)
        return Found(config: config, report: try await probe.check(config), chain: chain, pinned: pinned)
    }
}

/// The saved server's status, and the way to trust a new certificate when it changed.
@MainActor
@Observable
public final class SavedServerCheck {
    public enum Status: Equatable {
        case checking
        case connected(ConnectionReport, at: Date)
        case failed(ConnectionProblem)
    }

    public let config: ServerConfig
    public private(set) var status: Status = .checking
    /// What the server shows now, fetched when it no longer matches what was saved.
    public private(set) var newChain: ServerChain?
    private let probe: ServerProbe

    public init(config: ServerConfig, probe: ServerProbe = .live) {
        self.config = config
        self.probe = probe
    }

    public var isChecking: Bool { status == .checking }

    /// The trust to offer instead of the saved one, when the server's certificate changed.
    public var offeredTrust: ServerTrust? { newChain?.replacement(for: config.trust) }

    public func check() async {
        status = .checking
        newChain = nil
        do throws(ConnectionProblem) {
            status = .connected(try await probe.check(config), at: probe.now())
        } catch {
            status = .failed(error)
            if certificateChanged(error) {
                newChain = try? await probe.fetchChain(config.url)
            }
        }
    }

    /// The saved server with the offered trust, once the server has passed its check with
    /// it; nil, with the reason in `status`, when it did not.
    public func trustOffered() async -> ServerConfig? {
        guard let trust = offeredTrust else { return nil }
        let replacement = ServerConfig(url: config.url, trust: trust)
        status = .checking
        do throws(ConnectionProblem) {
            _ = try await probe.check(replacement)
            return replacement
        } catch {
            status = .failed(error)
            return nil
        }
    }

    /// A pinned server that now shows another certificate. A public certificate that fails is
    /// not offered here: a host with a real public certificate has no reason to drop it.
    private func certificateChanged(_ problem: ConnectionProblem) -> Bool {
        guard config.trust != .publicCertificate else { return false }
        return problem == .fingerprintMismatch || problem == .untrustedCertificate
    }
}
