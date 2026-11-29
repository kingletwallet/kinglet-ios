import Foundation
import Synchronization
import Testing
@testable import KingletKit

/// A server that presents `chain` and passes the full check only with a trust it would
/// really pass with: a pin on one of its certificates, its CA file, or the public roots when
/// they vouch for it. Records every configuration it was checked with.
final class FakeServer: Sendable {
    let chain: Result<ServerChain, ConnectionProblem>
    /// The CA file it chains to, if any.
    let caPEM: String?
    /// Runs inside fetchChain, before it answers.
    let duringFetch: @Sendable () async -> Void
    let fetched = Mutex(0)
    let checked = Mutex<[ServerConfig]>([])

    init(_ chain: Result<ServerChain, ConnectionProblem>, caPEM: String? = nil,
         duringFetch: @escaping @Sendable () async -> Void = {}) {
        self.chain = chain
        self.caPEM = caPEM
        self.duringFetch = duringFetch
    }

    func accepts(_ trust: ServerTrust) -> Bool {
        guard case .success(let chain) = chain else { return false }
        switch trust {
        case .publicCertificate: return chain.publiclyTrusted
        case .fingerprint(let fingerprint): return chain.certificates.contains { $0.fingerprint == fingerprint }
        case .caCertificate(let pem): return pem == caPEM
        case .onion: return true
        }
    }

    var probe: ServerProbe {
        ServerProbe(fetchChain: { _ throws(ConnectionProblem) in
            self.fetched.withLock { $0 += 1 }
            await self.duringFetch()
            return try self.chain.get()
        }, check: { config throws(ConnectionProblem) in
            self.checked.withLock { $0.append(config) }
            if case .failure(let problem) = self.chain { throw problem }
            guard self.accepts(config.trust) else {
                // What electrum-client reports: a pin no certificate has, or a chain that
                // does not lead to the CA file or the public roots.
                if case .fingerprint = config.trust { throw .fingerprintMismatch }
                throw .untrustedCertificate
            }
            return ServerSetupTests.report
        })
    }

    var checkedTrusts: [ServerTrust] { checked.withLock { $0.map(\.trust) } }
}

@MainActor
struct ServerSetupTests {
    nonisolated static let url = "ssl://192.168.1.10:50002"
    nonisolated static let report = ConnectionReport(serverVersion: "Fulcrum 2.0", protocolMax: "1.6", tipHeight: 976_500)
    nonisolated static let leaf = cert(0x01)
    nonisolated static let root = cert(0x03)
    /// StartOS: the server's own certificate under its root CA, which it also sends.
    nonisolated static let startOS = ServerChain(certificates: [leaf, root], publiclyTrusted: false)

    nonisolated static func cert(_ byte: UInt8) -> ServerChain.Certificate {
        ServerChain.Certificate(der: Data([byte]), fingerprint: ServerTrustTests.fingerprint(byte))
    }

    // MARK: Connect

    @Test func connectPinsTheTopOfTheChainAndChecksWithIt() async {
        let server = FakeServer(.success(Self.startOS))
        let setup = ServerSetup(url: "  \(Self.url)\n", probe: server.probe)
        await setup.connect()

        let expected = ServerConfig(url: Self.url, trust: .fingerprint(Self.root.fingerprint))
        #expect(setup.savable == expected)
        #expect(server.checked.withLock { $0 } == [expected])
        guard case .found(let found) = setup.phase else { Issue.record("not found: \(setup.phase)"); return }
        #expect(found.pinned == Self.root)
        #expect(found.comparison == .notYet)
    }

    @Test func connectTrustsPublicRootsWithoutAPin() async {
        let chain = ServerChain(certificates: [Self.leaf, Self.root], publiclyTrusted: true)
        let setup = ServerSetup(url: Self.url, probe: FakeServer(.success(chain)).probe)
        await setup.connect()

        #expect(setup.savable == ServerConfig(url: Self.url, trust: .publicCertificate))
        guard case .found(let found) = setup.phase else { Issue.record("not found"); return }
        #expect(found.pinned == nil)
    }

    @Test func aPlainOnionAddressIsTrustedWithoutFetchingAChain() async {
        let url = "tcp://\(ServerTrustTests.onionHost):50001"
        let server = FakeServer(.success(ServerChain(certificates: [], publiclyTrusted: false)))
        let setup = ServerSetup(url: url, probe: server.probe)
        await setup.connect()

        #expect(setup.savable == ServerConfig(url: url, trust: .onion))
        #expect(server.fetched.withLock { $0 } == 0)
        guard case .found(let found) = setup.phase else { Issue.record("not found: \(setup.phase)"); return }
        #expect(found.chain == nil)
        #expect(await setup.compare(pasted: ServerTrustTests.startOSRoot) == .noMatch)
    }

    @Test func anOnionAddressOverSSLIsPinnedAsAnyOther() async {
        let url = "ssl://\(ServerTrustTests.onionHost):50002"
        let server = FakeServer(.success(Self.startOS))
        let setup = ServerSetup(url: url, probe: server.probe)
        await setup.connect()

        #expect(setup.savable == ServerConfig(url: url, trust: .fingerprint(Self.root.fingerprint)))
    }

    @Test func nothingIsSavableWhenTheServerCannotBeReached() async {
        let server = FakeServer(.failure(.unreachable("Connection refused")))
        let setup = ServerSetup(url: Self.url, probe: server.probe)
        await setup.connect()

        #expect(setup.phase == .failed(.unreachable("Connection refused")))
        #expect(setup.savable == nil)
        #expect(server.checked.withLock { $0 }.isEmpty)
    }

    @Test func nothingIsSavableWhenTheCheckFails() async {
        // Presents a chain, then fails the check: e.g. a bitcoin server, or protocol 1.4.
        let server = FakeServer(.success(Self.startOS))
        let failing = ServerProbe(fetchChain: server.probe.fetchChain,
                                  check: { _ throws(ConnectionProblem) in throw .wrongChain("bitcoin") })
        let setup = ServerSetup(url: Self.url, probe: failing)
        await setup.connect()

        #expect(setup.phase == .failed(.wrongChain("bitcoin")))
        #expect(setup.savable == nil)
    }

    @Test func aServerWithoutCertificatesIsRefused() async {
        let server = FakeServer(.success(ServerChain(certificates: [], publiclyTrusted: false)))
        let setup = ServerSetup(url: Self.url, probe: server.probe)
        await setup.connect()

        #expect(setup.savable == nil)
        #expect(server.checked.withLock { $0 }.isEmpty)
    }

    @Test func connectWithACAFileTrustsTheFileNotTheChain() async {
        let server = FakeServer(.success(Self.startOS), caPEM: "PEM")
        let setup = ServerSetup(url: Self.url, probe: server.probe)
        await setup.connect(pem: "PEM")

        #expect(setup.savable == ServerConfig(url: Self.url, trust: .caCertificate(pem: "PEM")))
        guard case .found(let found) = setup.phase else { Issue.record("not found"); return }
        #expect(found.comparison == .chosenBefore)
        #expect(found.pinned == nil)
    }

    @Test func aCAFileThatTheServerDoesNotChainToIsRefused() async {
        let setup = ServerSetup(url: Self.url, probe: FakeServer(.success(Self.startOS), caPEM: "PEM").probe)
        await setup.connect(pem: "OTHER")

        #expect(setup.savable == nil)
    }

    // MARK: Editing the address

    @Test func editingTheAddressDiscardsWhatWasFound() async {
        let setup = ServerSetup(url: Self.url, probe: FakeServer(.success(Self.startOS)).probe)
        await setup.connect()
        #expect(setup.savable != nil)

        setup.url = "ssl://10.0.0.9:50002"
        #expect(setup.phase == .address)
        #expect(setup.savable == nil)
    }

    @Test func anAnswerForAnAddressNoLongerShownIsDropped() async {
        final class Holder: @unchecked Sendable { var setup: ServerSetup? }
        let holder = Holder()
        let server = FakeServer(.success(Self.startOS)) {
            await MainActor.run { holder.setup?.url = "ssl://10.0.0.9:50002" }
        }
        let setup = ServerSetup(url: Self.url, probe: server.probe)
        holder.setup = setup
        await setup.connect()

        #expect(setup.phase == .address)
        #expect(setup.savable == nil)
        // The first server's chain was never checked against the new address.
        #expect(server.checked.withLock { $0 }.isEmpty)
    }

    // MARK: Comparing the fingerprint

    @Test func pastingThePinnedFingerprintConfirmsIt() async {
        let server = FakeServer(.success(Self.startOS))
        let setup = ServerSetup(url: Self.url, probe: server.probe)
        await setup.connect()

        #expect(await setup.compare(pasted: "sha256 Fingerprint=\(Self.root.fingerprint)") == .matches)
        #expect(setup.savable == ServerConfig(url: Self.url, trust: .fingerprint(Self.root.fingerprint)))
        guard case .found(let found) = setup.phase else { Issue.record("not found"); return }
        #expect(found.comparison == .matches)
        // Nothing new to check: the pin was already checked.
        #expect(server.checked.withLock { $0 }.count == 1)
    }

    @Test func pastingAnotherCertificatesFingerprintMovesThePinAfterCheckingIt() async {
        let server = FakeServer(.success(Self.startOS))
        let setup = ServerSetup(url: Self.url, probe: server.probe)
        await setup.connect()

        #expect(await setup.compare(pasted: "\(Self.leaf.fingerprint)") == .matches)
        let moved = ServerConfig(url: Self.url, trust: .fingerprint(Self.leaf.fingerprint))
        #expect(setup.savable == moved)
        #expect(server.checked.withLock { $0 }.last == moved)
        guard case .found(let found) = setup.phase else { Issue.record("not found"); return }
        #expect(found.pinned == Self.leaf)
    }

    @Test func aMovedPinThatFailsItsCheckLeavesNothingSavable() async {
        // The leaf is in the chain the server sent, but the server fails the check with it.
        let server = FakeServer(.success(Self.startOS))
        let probe = ServerProbe(fetchChain: server.probe.fetchChain, check: { config throws(ConnectionProblem) in
            if config.trust == .fingerprint(Self.leaf.fingerprint) { throw .fingerprintMismatch }
            return try await server.probe.check(config)
        })
        let setup = ServerSetup(url: Self.url, probe: probe)
        await setup.connect()

        #expect(await setup.compare(pasted: "\(Self.leaf.fingerprint)") == .failed)
        #expect(setup.phase == .failed(.fingerprintMismatch))
        #expect(setup.savable == nil)
    }

    @Test func aFingerprintNotInTheChainIsNoMatchAndKeepsThePin() async {
        let setup = ServerSetup(url: Self.url, probe: FakeServer(.success(Self.startOS)).probe)
        await setup.connect()

        #expect(await setup.compare(pasted: "\(ServerTrustTests.fingerprint(0x09))") == .noMatch)
        guard case .found(let found) = setup.phase else { Issue.record("not found"); return }
        #expect(found.comparison == .noMatch)
        // Save anyway saves the checked pin, never the pasted one.
        #expect(setup.savable == ServerConfig(url: Self.url, trust: .fingerprint(Self.root.fingerprint)))
    }

    @Test func comparingByEyeKeepsThePinAndChecksNothingNew() async {
        let server = FakeServer(.success(Self.startOS))
        let setup = ServerSetup(url: Self.url, probe: server.probe)
        await setup.connect()
        // A wrong paste first: the user then compares on the screens instead.
        #expect(await setup.compare(pasted: "\(ServerTrustTests.fingerprint(0x09))") == .noMatch)

        setup.confirmByEye()

        guard case .found(let found) = setup.phase else { Issue.record("not found"); return }
        #expect(found.comparison == .comparedByEye)
        #expect(setup.savable == ServerConfig(url: Self.url, trust: .fingerprint(Self.root.fingerprint)))
        #expect(server.checked.withLock { $0 }.count == 1)
    }

    @Test func comparingByEyeBeforeConnectingDoesNothing() {
        let setup = ServerSetup(url: Self.url, probe: FakeServer(.success(Self.startOS)).probe)
        setup.confirmByEye()
        #expect(setup.phase == .address)
    }

    @Test func comparingBeforeConnectingDoesNothing() async {
        let setup = ServerSetup(url: Self.url, probe: FakeServer(.success(Self.startOS)).probe)
        #expect(await setup.compare(pasted: "\(Self.root.fingerprint)") == .noMatch)
        #expect(setup.phase == .address)
        #expect(setup.savable == nil)
    }
}

@MainActor
struct SavedServerCheckTests {
    nonisolated static let url = ServerSetupTests.url
    nonisolated static let pinnedRoot = ServerConfig(url: url, trust: .fingerprint(ServerSetupTests.root.fingerprint))
    nonisolated static let newRoot = ServerSetupTests.cert(0x07)
    /// The server after a reinstall: a new root CA over a new certificate.
    nonisolated static let reinstalled = ServerChain(certificates: [ServerSetupTests.cert(0x06), newRoot], publiclyTrusted: false)

    @Test func aServerThatPassesIsConnected() async {
        let check = SavedServerCheck(config: Self.pinnedRoot, probe: FakeServer(.success(ServerSetupTests.startOS)).probe)
        await check.check()

        guard case .connected(let report, _) = check.status else { Issue.record("\(check.status)"); return }
        #expect(report == ServerSetupTests.report)
        #expect(check.offeredTrust == nil)
    }

    @Test func aChangedCertificateIsOfferedButNotTrusted() async {
        let server = FakeServer(.success(Self.reinstalled))
        let check = SavedServerCheck(config: Self.pinnedRoot, probe: server.probe)
        await check.check()

        #expect(check.status == .failed(.fingerprintMismatch))
        #expect(check.offeredTrust == .fingerprint(Self.newRoot.fingerprint))
        // Offered, not taken: only the saved pin was checked.
        #expect(server.checkedTrusts == [Self.pinnedRoot.trust])
    }

    @Test func aCAFileThatNoLongerMatchesOffersAPin() async {
        let saved = ServerConfig(url: Self.url, trust: .caCertificate(pem: "OLD"))
        let check = SavedServerCheck(config: saved, probe: FakeServer(.success(Self.reinstalled), caPEM: "NEW").probe)
        await check.check()

        #expect(check.offeredTrust == .fingerprint(Self.newRoot.fingerprint))
    }

    @Test func aPublicCertificateThatFailsIsNotOfferedAPin() async {
        let saved = ServerConfig(url: Self.url, trust: .publicCertificate)
        let server = FakeServer(.success(Self.reinstalled))
        let check = SavedServerCheck(config: saved, probe: server.probe)
        await check.check()

        #expect(check.status == .failed(.untrustedCertificate))
        #expect(check.offeredTrust == nil)
        #expect(server.fetched.withLock { $0 } == 0)
    }

    @Test func anUnreachableServerIsNotOfferedANewCertificate() async {
        let server = FakeServer(.failure(.unreachable("Connection refused")))
        let check = SavedServerCheck(config: Self.pinnedRoot, probe: server.probe)
        await check.check()

        #expect(check.status == .failed(.unreachable("Connection refused")))
        #expect(check.offeredTrust == nil)
        #expect(server.fetched.withLock { $0 } == 0)
    }

    @Test func theSamePinAgainIsNotOffered() async {
        // E.g. an expired server certificate under the same root: trusting the root again
        // would not fix it.
        let server = FakeServer(.success(ServerSetupTests.startOS))
        let failing = ServerProbe(fetchChain: server.probe.fetchChain,
                                  check: { _ throws(ConnectionProblem) in throw .untrustedCertificate })
        let check = SavedServerCheck(config: Self.pinnedRoot, probe: failing)
        await check.check()

        #expect(check.offeredTrust == nil)
    }

    @Test func trustingTheOfferChecksItFirst() async {
        let server = FakeServer(.success(Self.reinstalled))
        let check = SavedServerCheck(config: Self.pinnedRoot, probe: server.probe)
        await check.check()

        let trusted = await check.trustOffered()
        let expected = ServerConfig(url: Self.url, trust: .fingerprint(Self.newRoot.fingerprint))
        #expect(trusted == expected)
        #expect(server.checked.withLock { $0 }.last == expected)
    }

    @Test func anOfferThatFailsItsCheckIsNotTrusted() async {
        let server = FakeServer(.success(Self.reinstalled))
        let probe = ServerProbe(fetchChain: server.probe.fetchChain, check: { config throws(ConnectionProblem) in
            if config.trust == .fingerprint(Self.newRoot.fingerprint) { throw .wrongChain("bitcoin") }
            return try await server.probe.check(config)
        })
        let check = SavedServerCheck(config: Self.pinnedRoot, probe: probe)
        await check.check()

        #expect(await check.trustOffered() == nil)
        #expect(check.status == .failed(.wrongChain("bitcoin")))
    }

    @Test func nothingIsTrustedWithoutAnOffer() async {
        let server = FakeServer(.success(ServerSetupTests.startOS))
        let check = SavedServerCheck(config: Self.pinnedRoot, probe: server.probe)
        await check.check()

        #expect(await check.trustOffered() == nil)
        #expect(server.checked.withLock { $0 }.count == 1)
    }
}
