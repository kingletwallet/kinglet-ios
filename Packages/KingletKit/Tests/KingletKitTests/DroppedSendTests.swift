import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// db-40: unconfirmed transactions the server no longer has. Payments to the wallet go; the
/// wallet's own sends stay, since a dropped send can still be broadcast again. The server's
/// side is in LiveServerTests.
@MainActor
struct DroppedSendTests {
    /// The funded wallet (two payments to it, last seen in 1970) and a send of its own that
    /// spends the first, seen as long ago.
    static func wallet() throws -> (engine: WalletEngine, parent: String, own: String) {
        let engine = try PSBTDraftTests.fundedEngine()
        let coin = try #require(engine.coins().first { !$0.isCoinbase })
        let send = try WalletStoreTests.send(engine, spending: "\(coin.txid):\(coin.vout)")
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: send.transaction, lastSeen: 1)])
        try #require(engine.snapshot().history.contains { $0.txid == send.txid })
        return (engine, coin.txid, send.txid)
    }

    @Test func aDroppedPaymentToTheWalletGoesAndItsOwnSendStays() throws {
        let (engine, parent, own) = try Self.wallet()
        try #require(engine.snapshot().history.count == 3)
        // The server has only the send's parent: the other payment to the wallet goes.
        try engine.forgetDropped { "\($0)" == parent }
        #expect(Set(engine.snapshot().history.map(\.txid)) == [parent, own])
        #expect(engine.snapshot().waiting.map(\.dropped) == [true])
    }

    /// Marked from what the server said at the last sync: once it has the send again, the
    /// mark goes.
    @Test func anOwnSendIsDroppedOnlyWhileTheServerLacksIt() throws {
        let (engine, _, own) = try Self.wallet()
        #expect(engine.snapshot().waiting.map(\.dropped) == [false])
        try engine.forgetDropped { "\($0)" != own }
        #expect(engine.snapshot().waiting.map(\.dropped) == [true])
        try engine.forgetDropped { _ in true }
        #expect(engine.snapshot().waiting.map(\.dropped) == [false])
    }

    /// Found by ScenarioTests after a reorg. A move between the wallet's own addresses has no
    /// waiting send to act on, so its coins stayed unconfirmed for good. It pays nobody, so
    /// spending the same coins again cannot pay twice.
    @Test func aDroppedConsolidationGoesAndItsCoinsComeBack() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let coins = engine.coins()
        let draft = try engine.draftPSBT(SendRequest(address: engine.consolidationAddress(), amount: nil, feeRate: 2,
                                                     coins: coins.map(\.outpoint)),
                                         minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: tx, lastSeen: 10)])
        try #require(engine.snapshot().waiting.isEmpty && engine.coins().count == 1)
        let moved = tx.computeTxid()
        try engine.forgetDropped(now: Date(timeIntervalSince1970: 10 + 7200)) { $0 != moved }
        #expect(!engine.snapshot().history.contains { $0.txid == "\(moved)" })
        #expect(Set(engine.coins().map(\.outpoint)) == Set(coins.map(\.outpoint)))
    }

    @Test func whatTheServerHasStays() throws {
        let (engine, _, _) = try Self.wallet()
        let before = engine.snapshot().history.map(\.txid)
        try engine.forgetDropped { _ in true }
        #expect(engine.snapshot().history.map(\.txid) == before)
    }

    /// Seen within the hour: it may not be in the server's index yet, so it is not asked about.
    @Test func oneSeenWithinTheHourIsNotAsked() throws {
        let (engine, _, _) = try Self.wallet()
        let before = engine.snapshot().history.map(\.txid)
        var asked = 0
        try engine.forgetDropped(now: Date(timeIntervalSince1970: 1 + 3000)) { _ in asked += 1; return false }
        #expect(asked == 0)
        #expect(engine.snapshot().history.map(\.txid) == before)
    }
}
