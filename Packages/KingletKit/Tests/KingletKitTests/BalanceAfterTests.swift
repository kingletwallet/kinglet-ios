import Foundation
import Testing
@testable import KingletKit

/// What the review screen says a send costs and leaves: "You pay" and "Balance after".
@MainActor
struct BalanceAfterTests {
    static func draft(amount: UInt64, fee: UInt64, change: UInt64, own: Bool = false) -> PSBTDraft {
        PSBTDraft(psbt: Data(), base64: "", recipient: "", amount: amount, fee: fee, change: change,
                  recipientIsOwn: own, inputCount: 1)
    }

    /// The imported wallet after a sync that found a spendable coin, an unconfirmed one and a
    /// locked mining reward.
    static func synced() async throws -> WalletStoreTests.Fixture {
        let f = try WalletStoreTests.imported()
        f.source.syncAnswer = .success(WalletSnapshot(coins: [
            Coin(txid: "aa", vout: 0, value: 750, isCoinbase: false, confirmationHeight: 100, isChange: false, time: nil),
            Coin(txid: "bb", vout: 0, value: 2_000, isCoinbase: false, confirmationHeight: nil, isChange: false, time: nil),
            Coin(txid: "cc", vout: 0, value: 50_000, isCoinbase: true, confirmationHeight: 190, isChange: false, time: nil),
        ], history: [], syncedHeight: 200))
        await f.store.sync(WalletStoreTests.server)
        try #require(f.store.snapshot?.balance == Balance(spendable: 750, unconfirmed: 2_000, lockedCoinbase: 50_000))
        return f
    }

    @Test func youPayTheAmountAndTheFee() {
        #expect(Self.draft(amount: 500, fee: 141, change: 109).paid == 641)
    }

    @Test func toYourOwnWalletYouPayOnlyTheFee() {
        // The screenshot of 23 Oct: 750 in, 141 fee, 609 back to the wallet.
        #expect(Self.draft(amount: 609, fee: 141, change: 0, own: true).paid == 141)
    }

    @Test func balanceAfterIsAllTheWalletHoldsLessWhatItPays() async throws {
        let f = try await Self.synced()
        #expect(f.store.balance(after: Self.draft(amount: 500, fee: 141, change: 109)) == 52_750 - 641)
        #expect(f.store.balance(after: Self.draft(amount: 609, fee: 141, change: 0, own: true)) == 52_750 - 141)
    }

    @Test func noBalanceAfterBeforeTheFirstSync() throws {
        let f = try WalletStoreTests.imported()
        #expect(f.store.snapshot?.syncedHeight == nil)
        #expect(f.store.balance(after: Self.draft(amount: 500, fee: 141, change: 109)) == nil)
    }

    @Test func noBalanceAfterWhileASendMayBeOnItsWay() async throws {
        let f = try await Self.synced()
        let s = try WalletStoreTests.twoSends(f)
        await WalletStoreTests.unknown(f, s.spendsC)
        try #require(!f.store.pendingSends.isEmpty)
        #expect(f.store.balance(after: Self.draft(amount: 500, fee: 141, change: 109)) == nil)
    }

    @Test func noBalanceAfterForASpeedUp() async throws {
        let f = try await Self.synced()
        var speedUp = Self.draft(amount: 500, fee: 300, change: 0)
        speedUp.replacing = Replacement(txid: "dd", previousFee: 141, previousAmount: 500)
        #expect(f.store.balance(after: speedUp) == nil)
    }
}
