import Foundation
import Testing
@testable import KingletKit

/// A server the user trusts with the right certificate can still lie, or be broken. Whatever
/// it sends, the app must not crash, and must not show an amount that cannot exist.
/// Needs `scripts/hostile-server.py` running, e.g.
/// `TEST_RUNNER_KINGLET_HOSTILE_SERVER=127.0.0.1:50311 xcodebuild test …`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KINGLET_HOSTILE_SERVER"] != nil), .serialized)
struct HostileServerTests {
    let address = ProcessInfo.processInfo.environment["KINGLET_HOSTILE_SERVER"] ?? ""

    /// One scenario by name in `KINGLET_HOSTILE_ONLY`, since a crash ends the run: all of them otherwise.
    static func only(_ scenarios: [String]) -> [String] {
        let one = ProcessInfo.processInfo.environment["KINGLET_HOSTILE_ONLY"]
        return scenarios.filter { one == nil || $0 == one }
    }

    var control: String {
        let parts = address.split(separator: ":")
        return "http://\(parts[0]):\(Int(parts[1])! + 1)"
    }

    func wallet(_ scenario: String) async throws -> (WalletEngine, ServerConfig) {
        let engine = try WalletEngine.inMemory(try DescriptorImport.parse(
            "wpkh([73c5da0a/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)"))
        let script = engine.receiveScript(index: 0).map { String(format: "%02x", $0) }.joined()
        let url = try #require(URL(string: "\(control)/scenario/\(scenario)/\(script)"))
        let (body, _) = try await URLSession.shared.data(from: url)
        try #require(String(decoding: body, as: UTF8.self) == scenario)
        let chain = try await ConnectionCheck.fetchChain(url: "ssl://\(address)")
        let leaf = try #require(chain.certificates.first)
        return (engine, ServerConfig(url: "ssl://\(address)", trust: .fingerprint(leaf.fingerprint)))
    }

    /// Everything the screens read from a snapshot, as they read it.
    @discardableResult
    static func read(_ snapshot: WalletSnapshot) -> UInt64 {
        _ = snapshot.history.map(\.net)
        _ = snapshot.coins.map(\.coinbaseSpendableFrom)
        _ = snapshot.waiting.count
        return snapshot.balance.total
    }

    /// Syncs and reads, and then tries to spend, since coin selection adds the amounts up too.
    @discardableResult
    func syncAndRead(_ scenario: String) async throws -> (engine: WalletEngine, synced: Bool) {
        let (engine, server) = try await wallet(scenario)
        let synced = (try? await engine.sync(server) { _ in }) != nil
        Self.read(engine.snapshot())
        _ = try? engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000, feeRate: 2),
                                  minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        _ = try? await engine.feeInfo(server)
        return (engine, synced)
    }

    /// Proves the server works, so the tests below fail or pass for the reason they name.
    @Test func anHonestAnswerSyncs() async throws {
        let (engine, server) = try await wallet("honest")
        let snapshot = try await engine.sync(server) { _ in }
        #expect(snapshot.balance.spendable == 100_000)
        #expect(snapshot.coins.first?.confirmationHeight == 979_000)
        #expect(snapshot.syncedHeight == 980_000)
        let fees = try await engine.feeInfo(server)
        #expect(fees.minimum == 1 && fees.suggested == 2)
    }

    /// electrs and electrs-pruned, whose headers come as one hex string at either end of the
    /// range of versions the client asks for.
    @Test(arguments: Self.only(["concatenated_at_1_4", "concatenated_at_1_8"]))
    func headersInOneStringSync(_ scenario: String) async throws {
        let (engine, server) = try await wallet(scenario)
        let snapshot = try await engine.sync(server) { _ in }
        #expect(snapshot.balance.spendable == 100_000)
        #expect(snapshot.syncedHeight == 980_000)
    }

    @Test(arguments: Self.only(["absurd_fee", "fee_at_the_limit", "nonsense_fee", "negative_fee"]))
    func aFeeThatCannotBeRightDoesNotCrash(_ scenario: String) async throws {
        try await syncAndRead(scenario)
    }

    @Test(arguments: Self.only(["tip_beyond_32_bits", "tip_at_32_bits", "tip_below_the_wallet", "tip_changes_after_the_check",
                                  "eighty_byte_tip", "garbage_tip"]))
    func aTipThatCannotBeRightDoesNotCrash(_ scenario: String) async throws {
        try await syncAndRead(scenario)
    }

    @Test(arguments: Self.only(["more_than_all_xbt", "value_above_int64", "outputs_overflow_one_tx",
                      "coins_overflow_the_balance", "maximum_value_unconfirmed", "many_coins_of_all_xbt"]))
    func moreThanAllXBTIsRefusedAndNotStored(_ scenario: String) async throws {
        let (engine, server) = try await wallet(scenario)
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appending(path: "wallet.sqlite")
        let descriptors = try DescriptorImport.parse("wpkh([73c5da0a/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)")
        do {
            let stored = try WalletEngine.open(descriptors, at: path)
            await #expect {
                _ = try await stored.sync(server) { _ in }
            } throws: { error in
                if case ConnectionProblem.impossibleData = error { true } else { false }
            }
            #expect(stored.snapshot().coins.isEmpty)
        }
        // A wallet that stored this would crash at every start.
        #expect(Self.read(try WalletEngine.open(descriptors, at: path).snapshot()) == 0)
        #expect(Self.read(engine.snapshot()) == 0)
    }

    @Test(arguments: Self.only(["wrong_transaction_for_the_txid", "prevout_does_not_exist", "undecodable_transaction",
                      "height_beyond_the_tip", "largest_height", "negative_height", "bad_merkle_proof",
                      "a_gigantic_line", "too_many_headers"]))
    func aBrokenHistoryDoesNotCrash(_ scenario: String) async throws {
        try await syncAndRead(scenario)
    }

    @Test(arguments: Self.only(["not_json", "wrong_shapes", "drops_during_the_scan", "never_answers", "headers_cut_short",
                                  "headers_with_bytes_left", "header_count_too_high", "header_list_empty"]))
    func aBrokenConnectionIsAnErrorAndTheWalletStaysEmpty(_ scenario: String) async throws {
        let (engine, _) = try await syncAndRead(scenario)
        #expect(engine.snapshot().coins.isEmpty)
    }
}
