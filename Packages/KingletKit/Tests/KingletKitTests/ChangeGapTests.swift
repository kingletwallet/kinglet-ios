import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// Drafts that are never sent must not push change further along the change chain (db-62).
/// BDK marks a draft's change address as used, in memory only, so 20 discarded drafts in one
/// run would put the next change where a restore with a gap limit of 20 does not look.
struct ChangeGapTests {
    /// The change chain index of each of the draft's outputs that goes to change.
    static func changeIndexes(_ engine: WalletEngine, _ draft: PSBTDraft) throws -> [UInt32] {
        try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate().output().compactMap {
            guard let path = engine.wallet.derivationOfSpk(spk: $0.scriptPubkey), path.keychain == .internal else { return nil }
            return path.index
        }
    }

    static func payment(_ engine: WalletEngine, amount: UInt64 = 20_000_000) throws -> PSBTDraft {
        try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: amount, feeRate: 1),
                             minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
    }

    @Test func discardedDraftsLeaveNoGap() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let first = try Self.changeIndexes(engine, Self.payment(engine))
        #expect(first.count == 1)
        for amount in stride(from: UInt64(10_000_000), to: 35_000_000, by: 1_000_000) {
            #expect(try Self.changeIndexes(engine, Self.payment(engine, amount: amount)) == first)
        }
    }

    /// Small change goes to the fee after a first draft that had it; that first draft's change
    /// address is not kept either.
    @Test func smallChangeLeavesNoGap() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let first = try Self.changeIndexes(engine, Self.payment(engine))
        let coin = try #require(engine.wallet.listUnspent().first { $0.txout.value.toSat() == 30_000_000 })
        // As in PSBTDraftTests: 450 sats of change, below the limit, to the wallet's own address.
        let small = try engine.draftPSBT(SendRequest(address: "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu",
                                                     amount: 30_000_000 - 141 - 450, feeRate: 1,
                                                     preferredCoins: [WalletEngine.id(coin.outpoint)]),
                                         minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        #expect(small.smallChange != nil)
        #expect(try Self.changeIndexes(engine, small).isEmpty)
        #expect(try Self.changeIndexes(engine, Self.payment(engine)) == first)
    }

    /// What was sent keeps its change address: the next draft takes the one after it.
    @Test func aSentDraftKeepsItsChange() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let sent = try Self.payment(engine)
        let index = try #require(Self.changeIndexes(engine, sent).first)
        let tx = try Psbt(psbtBase64: sent.base64).extractTxUncheckedFeeRate()
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: tx, lastSeen: 10)])
        for _ in 0..<3 {
            #expect(try Self.changeIndexes(engine, Self.payment(engine, amount: 1_000_000)) == [index + 1])
        }
    }
}
