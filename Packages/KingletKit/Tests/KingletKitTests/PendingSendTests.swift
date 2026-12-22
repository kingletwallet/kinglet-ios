import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// A broadcast that ends without a clear answer must never let the user pay twice (db-34).
/// The server is stood in for: `send` is the broadcast call, `lookup` the question
/// afterwards whether the server has the transaction.
struct PendingSendTests {
    /// The wallet holds funding-1; "sending" funding-2 adds a transaction BDK can show.
    static func engineAndReady() throws -> (WalletEngine, SignedPSBT.Ready) {
        let engine = try WalletEngine.inMemory(try DescriptorImport.parse(
            "wpkh([73c5da0a/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)"))
        let tx = try Self.transaction("regtest-funding-2")
        return (engine, SignedPSBT.Ready(transaction: tx, txid: tx.computeTxid().description))
    }

    static func transaction(_ name: String) throws -> Transaction {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "hex"))
        let hex = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return try Transaction(transactionBytes: Data(hex: hex))
    }

    /// The server's own error answer. Spelled through the type: `ElectrumError.Protocol`
    /// would name the metatype.
    static func serverError(_ message: String) -> ElectrumError { .Protocol(errorMessage: message) }

    static func inHistory(_ engine: WalletEngine, _ txid: String) -> Bool {
        engine.snapshot().history.contains { $0.txid == txid }
    }

    // MARK: The broadcast's outcome

    @Test func sentIsShownAtOnceAndTheServerIsNotAskedAgain() throws {
        let (engine, ready) = try Self.engineAndReady()
        var asked = false
        let result = engine.broadcast(ready, send: { ready.txid }, lookup: { asked = true; return .notFound })
        #expect(result == .success(ready.txid))
        #expect(!asked)
        #expect(Self.inHistory(engine, ready.txid))
    }

    @Test func connectionBrokeAfterTheServerGotIt() throws {
        let (engine, ready) = try Self.engineAndReady()
        let result = engine.broadcast(ready, send: { throw ElectrumError.IoError(errorMessage: "broken pipe") },
                                      lookup: { .found })
        #expect(result == .success(ready.txid))
        #expect(Self.inHistory(engine, ready.txid))
    }

    /// electrum-client sends again after a broken connection; a server that already has it
    /// answers with an error.
    @Test func retryRefusedBecauseTheServerAlreadyHasIt() throws {
        let (engine, ready) = try Self.engineAndReady()
        let result = engine.broadcast(ready, send: { throw Self.serverError("txn-already-in-mempool") },
                                      lookup: { .found })
        #expect(result == .success(ready.txid))
    }

    @Test func serverRefusedIt() throws {
        let (engine, ready) = try Self.engineAndReady()
        let result = engine.broadcast(ready, send: { throw Self.serverError("min relay fee not met") },
                                      lookup: { .notFound })
        guard case .failure(.refused(let detail)) = result else { Issue.record("got \(result)"); return }
        #expect(detail.contains("min relay fee not met"))
        #expect(!Self.inHistory(engine, ready.txid))
    }

    /// The server not having it right after a broken connection does not mean it never
    /// will: the transaction may still be on its way in. Kept as unknown until a sync tells.
    @Test func connectionBrokeAndTheServerDoesNotHaveItYet() throws {
        let (engine, ready) = try Self.engineAndReady()
        let result = engine.broadcast(ready, send: { throw ElectrumError.IoError(errorMessage: "broken pipe") },
                                      lookup: { .notFound })
        guard case .failure(.outcomeUnknown) = result else { Issue.record("got \(result)"); return }
        #expect(!Self.inHistory(engine, ready.txid))
    }

    @Test func connectionBrokeAndTheServerCannotBeAsked() throws {
        let (engine, ready) = try Self.engineAndReady()
        let result = engine.broadcast(ready, send: { throw ElectrumError.IoError(errorMessage: "broken pipe") },
                                      lookup: { .unreachable("timed out") })
        guard case .failure(.outcomeUnknown) = result else { Issue.record("got \(result)"); return }
        #expect(!Self.inHistory(engine, ready.txid))
    }

    // MARK: The pending send

    @Test func pendingSendKeepsTheVerifiedTransaction() throws {
        let (_, ready) = try Self.engineAndReady()
        let pending = PendingSend(ready)
        let decoded = try JSONDecoder().decode(PendingSend.self, from: try JSONEncoder().encode(pending))
        #expect(decoded == pending)
        #expect(try decoded.ready().txid == ready.txid)
        #expect(pending.inputs == ready.transaction.input().map { "\($0.previousOutput.txid):\($0.previousOutput.vout)" })
    }

    @Test func aSyncSettlesIt() throws {
        let (engine, ready) = try Self.engineAndReady()
        let pending = PendingSend(ready)
        #expect(pending.settle(after: engine.snapshot()) == .notSent)
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: ready.transaction, lastSeen: 1)])
        #expect(pending.settle(after: engine.snapshot()) == .sent)
    }

    // MARK: A new send while one is pending

    static func spent(_ draft: PSBTDraft) throws -> [String] {
        try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate().input()
            .map { "\($0.previousOutput.txid):\($0.previousOutput.vout)" }
    }

    /// The coin that coin selection leaves out on its own is spent once a pending send needs it.
    @Test func newSendSpendsTheCoinItWouldOtherwiseLeaveOut() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let request = SendRequest(address: PSBTDraftTests.recipient, amount: 10_000_000, feeRate: 2)
        let free = try Self.spent(try engine.draftPSBT(request, minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy))
        let left = try #require(engine.coins().map { "\($0.txid):\($0.vout)" }.first { !free.contains($0) })
        let draft = try engine.draftPSBT(request, minimumFeeRate: 1, spendingOneOf: [left], canSpend: PSBTDraftTests.testPolicy)
        #expect(try Self.spent(draft).contains(left))
        #expect(draft.amount == 10_000_000)
    }

    /// Coins that are already spent elsewhere cannot make the two conflict, and need not.
    @Test func coinsSpentElsewhereDoNotBlockANewSend() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let gone = "\(String(repeating: "ab", count: 32)):0"
        let draft = try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000_000, feeRate: 2),
                                         minimumFeeRate: 1, spendingOneOf: [gone], canSpend: PSBTDraftTests.testPolicy)
        #expect(draft.amount == 10_000_000)
    }

    /// Its coins are still there but the policy will not spend them (for example after a
    /// reorg left them unconfirmed): refuse rather than send with other coins.
    @Test func lockedCoinsOfAPendingSendRefuseANewSend() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let coins = engine.coins().sorted { $0.value < $1.value }
        let locked = coins[0]
        let id = "\(locked.txid):\(locked.vout)"
        #expect(throws: SendProblem.earlierSendUnsettled) {
            try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000_000, feeRate: 2),
                                 minimumFeeRate: 1, spendingOneOf: [id],
                                 canSpend: { !$0.isCoinbase && !($0.txid == locked.txid && $0.vout == locked.vout) })
        }
    }
}
