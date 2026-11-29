import BitcoinDevKit
import Foundation
import Synchronization
import Testing
@testable import KingletKit

/// Runs against a real StartOS Fulcrum only when asked to, e.g.
/// `TEST_RUNNER_KINGLET_LIVE_SERVER=ssl://192.168.1.10:50002 xcodebuild test …`.
/// One test at a time: several full scans at once make the server close connections.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KINGLET_LIVE_SERVER"] != nil), .serialized)
struct LiveServerTests {
    let url = ProcessInfo.processInfo.environment["KINGLET_LIVE_SERVER"] ?? ""

    @Test func fetchThenPinTheRootConnects() async throws {
        let chain = try await ConnectionCheck.fetchChain(url: url)
        let anchor = try #require(chain.anchor)
        print("live: \(chain.certificates.count) certificates, anchor \(anchor.summary ?? "?") \(anchor.fingerprint)")
        #expect(chain.certificates.count == 3)
        #expect(!chain.publiclyTrusted)
        #expect(anchor.summary?.contains("Root CA") == true)
        #expect(chain.certificate(matchingFingerprintIn: "sha256 Fingerprint=\(anchor.fingerprint)") == anchor)

        let report = try await ConnectionCheck.run(ServerConfig(url: url, trust: .fingerprint(anchor.fingerprint)))
        #expect(report.tipHeight > 977_000)
    }

    /// The Add server flow with the real network calls: connect, compare the root's
    /// fingerprint, and the server's own certificate moves the pin after a check.
    @MainActor
    @Test func serverSetupFindsAndComparesTheRealServer() async throws {
        let setup = ServerSetup(url: url)
        await setup.connect()
        guard case .found(let found) = setup.phase, let chain = found.chain, let anchor = chain.anchor else {
            Issue.record("not found: \(setup.phase)")
            return
        }
        #expect(setup.savable == ServerConfig(url: url, trust: .fingerprint(anchor.fingerprint)))
        #expect(await setup.compare(pasted: "\(anchor.fingerprint)") == .matches)

        let own = try #require(chain.certificates.first)
        #expect(await setup.compare(pasted: "\(own.fingerprint)") == .matches)
        #expect(setup.savable == ServerConfig(url: url, trust: .fingerprint(own.fingerprint)))
    }

    @Test func anotherFingerprintIsRefused() async {
        let other = CertificateFingerprint(String(repeating: "AB", count: 32))!
        await #expect(throws: ConnectionProblem.fingerprintMismatch) {
            try await ConnectionCheck.run(ServerConfig(url: url, trust: .fingerprint(other)))
        }
    }

    @Test func privateCAIsNotAPublicCertificate() async {
        await #expect(throws: ConnectionProblem.untrustedCertificate) {
            try await ConnectionCheck.run(ServerConfig(url: url, trust: .publicCertificate))
        }
    }

    /// BDK's inspector counts every address the full scan asks about: at least the stop gap
    /// on each keychain of the public BIP84 test wallet.
    @Test func aFullScanReportsItsAddresses() async throws {
        let chain = try await ConnectionCheck.fetchChain(url: url)
        let anchor = try #require(chain.anchor)
        let server = ServerConfig(url: url, trust: .fingerprint(anchor.fingerprint))
        let engine = try WalletEngine.inMemory(try DescriptorImport.parse(
            "wpkh([73c5da0a/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)"))
        let counts = Mutex<[Int]>([])
        _ = try await engine.sync(server) { count in counts.withLock { $0.append(count) } }
        let seen = counts.withLock { $0 }
        print("live: full scan asked about \(seen.count) addresses")
        #expect(seen.count >= 2 * Int(WalletEngine.stopGap))
        #expect(Set(seen) == Set(1...seen.count))
    }

    /// The scan fetches only the previous outputs the wallet lacks (bdk-ffi), yet every input's
    /// must be known after it, also after a second scan on a new connection: calculateFee needs them.
    @Test func everyPreviousOutputIsKnownAfterEachScan() async throws {
        let (engine, server) = try await testWallet()
        for _ in 0..<2 {
            _ = try await engine.sync(server) { _ in }
            let txs = engine.wallet.transactions().map(\.transaction).filter { !$0.isCoinbase() }
            print("live: \(txs.count) transactions")
            #expect(!txs.isEmpty)
            #expect(txs.filter { (try? engine.wallet.calculateFee(tx: $0)) == nil }.count == 0)
        }
    }

    /// db-40: a payment to the wallet that the server does not have, as if every node had
    /// dropped it from its mempool. Seen two hours ago, so not one just broadcast.
    @Test func aTransactionTheServerDoesNotHaveLeavesTheWallet() async throws {
        let (engine, server) = try await testWallet()
        let tx = try Self.unknownPayment(to: engine.receiveScript(index: 0))
        let txid = "\(tx.computeTxid())"
        let twoHoursAgo = UInt64(Date.now.timeIntervalSince1970) - 2 * 3600
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: tx, lastSeen: twoHoursAgo)])
        #expect(engine.snapshot().history.contains { $0.txid == txid })
        _ = try await engine.sync(server) { _ in }
        #expect(!engine.snapshot().history.contains { $0.txid == txid })
        #expect(!engine.snapshot().coins.contains { $0.txid == txid })
    }

    /// One just broadcast may not have reached the server's index yet: it stays.
    @Test func aTransactionJustSeenStays() async throws {
        let (engine, server) = try await testWallet()
        let tx = try Self.unknownPayment(to: engine.receiveScript(index: 0))
        let txid = "\(tx.computeTxid())"
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [
            UnconfirmedTx(tx: tx, lastSeen: UInt64(Date.now.timeIntervalSince1970)),
        ])
        _ = try await engine.sync(server) { _ in }
        #expect(engine.snapshot().history.contains { $0.txid == txid })
    }

    /// The public BIP84 test wallet and the server pinned to its root.
    private func testWallet() async throws -> (WalletEngine, ServerConfig) {
        let chain = try await ConnectionCheck.fetchChain(url: url)
        let anchor = try #require(chain.anchor)
        let engine = try WalletEngine.inMemory(try DescriptorImport.parse(
            "wpkh([73c5da0a/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)"))
        return (engine, ServerConfig(url: url, trust: .fingerprint(anchor.fingerprint)))
    }

    /// 10 000 sats to `script` from a made-up coin: a transaction no node has ever seen.
    static func unknownPayment(to script: Data) throws -> Transaction {
        let hex = { (data: Data) in data.map { String(format: "%02x", $0) }.joined() }
        let previous = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let raw = "02000000" + "01" + hex(previous) + "00000000" + "00" + "fdffffff"
            + "01" + "1027000000000000" + String(format: "%02x", script.count) + hex(script) + "00000000"
        return try Transaction(transactionBytes: Data(hex: raw))
    }

    /// db-34 rests on this: asked for a transaction it lacks, the server answers with an
    /// error (electrum-client's Protocol), not a broken connection. Block 170's payment
    /// predates the fork, so the BLAKE2b chain has it too.
    @Test func lookupTellsFoundFromNotFound() async throws {
        let chain = try await ConnectionCheck.fetchChain(url: url)
        let anchor = try #require(chain.anchor)
        let server = ServerConfig(url: url, trust: .fingerprint(anchor.fingerprint))
        let known = "f4184fc596403b9d638783cf57adfe4c75c605f6356fbc91338530e9831e9e16"
        let unknown = String(repeating: "0", count: 63) + "1"
        #expect(WalletEngine.lookup(known, server) == .found)
        #expect(WalletEngine.lookup(unknown, server) == .notFound)
    }
}
