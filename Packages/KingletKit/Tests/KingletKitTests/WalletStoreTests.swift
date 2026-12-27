import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// What the app does with sends whose outcome is unknown (db-34), and that a wallet removed
/// or replaced mid-call never hands its result to the next one (db-19). The engine-level
/// half, which coins a draft may spend, is in PendingSendTests.
@MainActor
struct WalletStoreTests {
    static let server = ServerConfig(url: "ssl://test.invalid:50002", caCertificatePEM: "")
    static let walletA = "wpkh([73c5da0a/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)"
    static let walletB = "wpkh([0badf00d/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)"

    /// Wallet A imported, funded with two coins.
    struct Fixture {
        let store: WalletStore
        let storage: MemoryStorage
        let source: FakeSource
        let engine: WalletEngine
    }

    static func imported() throws -> Fixture {
        let engine = try PSBTDraftTests.fundedEngine()
        let source = FakeSource(engine)
        let storage = MemoryStorage()
        storage.sources[try DescriptorImport.parse(walletA).external] = source
        let store = WalletStore(storage: storage)
        store.adopt(try DescriptorImport.parse(walletA))
        return Fixture(store: store, storage: storage, source: source, engine: engine)
    }

    static func outpoint(_ coin: Coin) -> String { "\(coin.txid):\(coin.vout)" }

    static func inputs(_ ready: SignedPSBT.Ready) -> Set<String> {
        Set(ready.transaction.input().map { "\($0.previousOutput.txid):\($0.previousOutput.vout)" })
    }

    /// An unsigned transaction from the wallet's coins that spends `coin`; the store only
    /// looks at its inputs and txid.
    static func send(_ engine: WalletEngine, spending coin: String, amount: UInt64 = 10_000) throws -> SignedPSBT.Ready {
        let draft = try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: amount, feeRate: 2),
                                         minimumFeeRate: 1, spendingOneOf: [coin], canSpend: PSBTDraftTests.testPolicy)
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        return SignedPSBT.Ready(transaction: tx, txid: tx.computeTxid().description)
    }

    /// The two coins, and a send spending only the first and one spending only the second.
    static func twoSends(_ f: Fixture) throws -> (c: String, d: String, spendsC: SignedPSBT.Ready, spendsD: SignedPSBT.Ready) {
        let coins = f.engine.coins().filter { !$0.isCoinbase }.map(outpoint)
        try #require(coins.count >= 2)
        let (c, d) = (coins[0], coins[1])
        let spendsC = try send(f.engine, spending: c)
        let spendsD = try send(f.engine, spending: d)
        try #require(inputs(spendsC) == [c])
        try #require(inputs(spendsD) == [d])
        return (c, d, spendsC, spendsD)
    }

    static func unknown(_ f: Fixture, _ ready: SignedPSBT.Ready) async {
        f.source.broadcastAnswer = .failure(.outcomeUnknown("connection broke"))
        _ = try? await f.store.broadcast(ready, server: server)
    }

    static func history(_ txids: String...) -> WalletSnapshot {
        WalletSnapshot(coins: [], history: txids.map {
            HistoryEntry(txid: $0, received: 0, sent: 1, confirmationHeight: nil, time: nil)
        }, syncedHeight: 1)
    }

    // MARK: Kept until a sync settles it

    @Test func anUnknownOutcomeIsKeptAndStored() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsC.txid])
        #expect(f.storage.pending.map(\.txid) == [s.spendsC.txid])
    }

    @Test func theSameTransactionIsKeptOnce() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        await Self.unknown(f, s.spendsC)
        #expect(f.store.pendingSends.count == 1)
    }

    @Test func otherFailuresAreNotKept() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        for problem: BroadcastProblem in [.refused("min relay fee not met"), .connection(.other("timed out"))] {
            f.source.broadcastAnswer = .failure(problem)
            _ = try? await f.store.broadcast(s.spendsC, server: Self.server)
        }
        #expect(f.store.pendingSends.isEmpty)
    }

    /// The server took the transaction but named another txid: it may well have it, so the
    /// send is kept like one of unknown outcome.
    @Test func aTxidMismatchIsKept() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        f.source.broadcastAnswer = .failure(.txidMismatch("x"))
        _ = try? await f.store.broadcast(s.spendsC, server: Self.server)
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsC.txid])
    }

    /// Which sends were of everything is kept with the wallet, since the transaction alone
    /// cannot tell, and handed to the engine again after a restart.
    @Test func aSendOfEverythingIsRememberedForItsSpeedUp() async throws {
        let f = try Self.imported()
        let draft = try f.engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: nil, feeRate: 2),
                                           minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        let ready = SignedPSBT.Ready(transaction: tx, txid: tx.computeTxid().description)
        f.source.broadcastAnswer = .success(ready.txid)
        _ = try await f.store.broadcast(ready, for: draft, server: Self.server)
        #expect(f.storage.sendsAll == [ready.txid])
        #expect(f.source.knownSendsAll == [ready.txid])
        f.source.knownSendsAll = []
        let restarted = WalletStore(storage: f.storage)
        #expect(restarted.descriptors != nil)
        #expect(f.source.knownSendsAll == [ready.txid])
    }

    /// A Send all whose txid did not reach the disk is still known to this run, and a later
    /// one does not make the engine forget it (review 26 Dec, 5).
    @Test func aSendOfEverythingNotSavedIsNotForgottenByTheNext() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        let draft = try f.engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: nil, feeRate: 2),
                                           minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        f.storage.dropsSendsAll = true
        f.source.broadcastAnswer = .success(s.spendsC.txid)
        _ = try await f.store.broadcast(s.spendsC, for: draft, server: Self.server)
        f.storage.dropsSendsAll = false
        f.source.broadcastAnswer = .success(s.spendsD.txid)
        _ = try await f.store.broadcast(s.spendsD, for: draft, server: Self.server)
        #expect(f.source.knownSendsAll == [s.spendsC.txid, s.spendsD.txid])
        #expect(f.storage.sendsAll == [s.spendsC.txid, s.spendsD.txid])
    }

    @Test func theyOutliveARestart() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        let restarted = WalletStore(storage: f.storage)
        #expect(restarted.pendingSends == f.store.pendingSends)
        #expect(restarted.pendingCoins == [s.c])
    }

    // MARK: A new send while one is pending

    @Test func aNewDraftMustSpendThePendingCoin() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        _ = try? f.store.draft(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000, feeRate: 2), minimumFeeRate: 1)
        #expect(f.source.asked.last == [])
        await Self.unknown(f, s.spendsC)
        _ = try? f.store.draft(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000, feeRate: 2), minimumFeeRate: 1)
        #expect(f.source.asked.last == [s.c])
    }

    /// The first pending send spends two coins, the second only one of them: only the shared
    /// coin makes a third conflict with both.
    @Test func withTwoPendingOnlyTheSharedCoinCounts() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        let both = try Self.send(f.engine, spending: s.c, amount: try #require(f.engine.coins().first { Self.outpoint($0) == s.c }).value)
        try #require(Self.inputs(both) == [s.c, s.d])
        await Self.unknown(f, both)
        await Self.unknown(f, s.spendsC)
        #expect(f.store.pendingCoins == [s.c])
    }

    /// Send from chosen coins is refused at once without the pending coin, the same choice
    /// the draft would refuse later.
    @Test func aChoiceWithoutThePendingCoinIsToldBeforeTheSend() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        #expect(!f.store.choiceMissesPendingSend([s.d]))
        await Self.unknown(f, s.spendsC)
        #expect(f.store.choiceMissesPendingSend([s.d]))
        #expect(!f.store.choiceMissesPendingSend([s.c]))
        #expect(!f.store.choiceMissesPendingSend([s.c, s.d]))
        #expect(throws: SendProblem.selectionMissesEarlierSend) {
            try f.store.draft(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000, feeRate: 2, coins: [s.d]),
                              minimumFeeRate: 1)
        }
    }

    /// Consolidating pays no one, so the pending send does not bind it (decided 25 Oct).
    @Test func aConsolidationNeedNotSpendThePendingCoin() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        let address = f.engine.consolidationAddress()
        let draft = try f.store.draftConsolidation(SendRequest(address: address, amount: nil, feeRate: 2, coins: [s.d]),
                                                   minimumFeeRate: 1)
        #expect(f.source.asked.last == [])
        #expect(draft.recipientIsOwn)
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsC.txid])
    }

    /// Only a send of chosen coins, all of them, to the wallet itself goes past the pending
    /// send: anything that pays someone is refused, even with the coins chosen.
    @Test func aConsolidationThatPaysSomeoneIsRefused() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        let own = f.engine.consolidationAddress()
        for request in [SendRequest(address: PSBTDraftTests.recipient, amount: nil, feeRate: 2, coins: [s.d]),
                        SendRequest(address: own, amount: 10_000, feeRate: 2, coins: [s.d]),
                        SendRequest(address: own, amount: nil, feeRate: 2)] {
            #expect(throws: SendProblem.self) {
                try f.store.draftConsolidation(request, minimumFeeRate: 1)
            }
        }
    }

    /// A consolidation or speed up of unknown outcome that does not touch the pending coin
    /// is kept, but must not loosen it: with no coin shared by all, a new payment would no
    /// longer have to conflict with the one that may be out.
    @Test func anUnknownOutcomeThatLeavesThePendingCoinDoesNotLoosenIt() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        await Self.unknown(f, s.spendsD)
        #expect(f.store.pendingCoins == [s.c])
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsC.txid, s.spendsD.txid])
        #expect(f.store.choiceMissesPendingSend([s.d]))
        _ = try? f.store.draft(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000, feeRate: 2), minimumFeeRate: 1)
        #expect(f.source.asked.last == [s.c])
    }

    @Test func aSendThatSpendsThePendingCoinSettlesIt() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        let other = try Self.send(f.engine, spending: s.c, amount: 20_000)
        try #require(other.txid != s.spendsC.txid && Self.inputs(other).contains(s.c))
        await Self.unknown(f, s.spendsC)
        f.source.broadcastAnswer = .success(other.txid)
        _ = try await f.store.broadcast(other, server: Self.server)
        #expect(f.store.pendingSends.isEmpty)
        #expect(f.storage.pending.isEmpty)
    }

    /// A speed up of an earlier send need not touch the pending coin; then the pending send
    /// could still confirm and must stay.
    @Test func aSendThatLeavesThePendingCoinKeepsIt() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        f.source.broadcastAnswer = .success(s.spendsD.txid)
        _ = try await f.store.broadcast(s.spendsD, server: Self.server)
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsC.txid])
    }

    /// Only the sends that share a coin with the new one are settled by it: a pending
    /// consolidation of another coin may still be out, and stays (review 26 Dec, 2).
    @Test func aSendSettlesOnlyThePendingSendsItConflictsWith() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        let other = try Self.send(f.engine, spending: s.c, amount: 20_000)
        try #require(Self.inputs(other).isDisjoint(with: Self.inputs(s.spendsD)))
        await Self.unknown(f, s.spendsC)
        await Self.unknown(f, s.spendsD)
        f.source.broadcastAnswer = .success(other.txid)
        _ = try await f.store.broadcast(other, server: Self.server)
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsD.txid])
        #expect(f.storage.pending.map(\.txid) == [s.spendsD.txid])
    }

    /// A consolidation of `coin` at `feeRate`, as Coins makes it, with the transaction to send.
    static func consolidation(_ f: Fixture, of coin: String, feeRate: SatPerVB = 2) throws -> (PSBTDraft, SignedPSBT.Ready) {
        let draft = try f.store.draftConsolidation(
            SendRequest(address: f.engine.consolidationAddress(), amount: nil, feeRate: feeRate, coins: [coin]),
            minimumFeeRate: 1)
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        return (draft, SignedPSBT.Ready(transaction: tx, txid: tx.computeTxid().description))
    }

    /// A consolidation of unknown outcome pays no one, so it never binds a payment, not even
    /// once it is the only pending send left (review of the fixes, 27 Dec).
    @Test func aPendingConsolidationNeverBindsAPayment() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        let (draft, ready) = try Self.consolidation(f, of: s.d)
        f.source.broadcastAnswer = .failure(.outcomeUnknown("connection broke"))
        _ = try? await f.store.broadcast(ready, for: draft, server: Self.server)
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsC.txid, ready.txid])
        #expect(f.store.pendingCoins == [s.c])
        let other = try Self.send(f.engine, spending: s.c, amount: 20_000)
        f.source.broadcastAnswer = .success(other.txid)
        _ = try await f.store.broadcast(other, server: Self.server)
        #expect(f.store.pendingSends.map(\.txid) == [ready.txid])
        #expect(f.store.pendingCoins.isEmpty)
        #expect(!f.store.choiceMissesPendingSend([s.c]))
    }

    /// A new send settles every pending send it shares a coin with, also when it does not
    /// spend the coin a payment is bound to: a consolidation of the same coin again.
    @Test func aSendSettlesWhatItConflictsWithEvenAwayFromThePendingCoin() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        let (first, firstReady) = try Self.consolidation(f, of: s.d)
        f.source.broadcastAnswer = .failure(.outcomeUnknown("connection broke"))
        _ = try? await f.store.broadcast(firstReady, for: first, server: Self.server)
        let (again, againReady) = try Self.consolidation(f, of: s.d, feeRate: 3)
        try #require(againReady.txid != firstReady.txid)
        f.source.broadcastAnswer = .success(againReady.txid)
        _ = try await f.store.broadcast(againReady, for: again, server: Self.server)
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsC.txid])
    }

    /// Pending sends stored before 0.1.11 have no word on binding: each is taken as a
    /// payment, as they all were then.
    @Test func aPendingSendStoredBeforeBindsAsAPayment() throws {
        let json = #"[{"txid": "ab", "rawTransaction": "", "inputs": ["cd:0"], "date": 0}]"#
        let sends = try JSONDecoder().decode([PendingSend].self, from: Data(json.utf8))
        #expect(sends.first?.binds == true)
    }

    /// Send again on the card about a payment sends the payment, not a consolidation that
    /// also waits (third review, 27 Dec).
    @Test func tryAgainSendsThePaymentBeforeAConsolidation() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        let (draft, ready) = try Self.consolidation(f, of: s.d)
        f.source.broadcastAnswer = .failure(.outcomeUnknown("connection broke"))
        _ = try? await f.store.broadcast(ready, for: draft, server: Self.server)
        f.source.broadcastAnswer = .success(s.spendsC.txid)
        try await f.store.retryPending(Self.server)
        #expect(f.source.broadcasts.last == s.spendsC.txid)
        #expect(f.store.pendingSends.map(\.txid) == [ready.txid])
        #expect(!f.store.waitsOnPayment)
    }

    /// The coins of every pending send, binding or not: a consolidation of any of them can
    /// undo that send (third review, 27 Dec).
    @Test func pendingInputsAreEveryPendingSendsCoins() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        let (draft, ready) = try Self.consolidation(f, of: s.d)
        f.source.broadcastAnswer = .failure(.outcomeUnknown("connection broke"))
        _ = try? await f.store.broadcast(ready, for: draft, server: Self.server)
        #expect(f.store.pendingInputs == [s.c, s.d])
        #expect(f.store.waitsOnPayment)
    }

    /// A speed up or consolidation that the sync settles is not called a payment: the payment
    /// it sped up may still be out (third review, 27 Dec).
    @Test func aSettledConsolidationSaysNothingAboutAPayment() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        let (draft, ready) = try Self.consolidation(f, of: s.d)
        f.source.broadcastAnswer = .failure(.outcomeUnknown("connection broke"))
        _ = try? await f.store.broadcast(ready, for: draft, server: Self.server)
        #expect(!f.store.waitsOnPayment)
        f.source.syncAnswer = .success(Self.history())
        await f.store.sync(Self.server)
        #expect(f.store.pendingSends.isEmpty)
        #expect(f.store.settledNotice == nil)
    }

    @Test func tryAgainSendsTheSameTransaction() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        f.source.broadcastAnswer = .success(s.spendsC.txid)
        try await f.store.retryPending(Self.server)
        #expect(f.source.broadcasts == [s.spendsC.txid, s.spendsC.txid])
        #expect(f.store.pendingSends.isEmpty)
    }

    // MARK: A sync settles them

    @Test func aSyncThatFindsItSaysItWentOut() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        f.source.syncAnswer = .success(Self.history(s.spendsC.txid))
        await f.store.sync(Self.server)
        #expect(f.store.settledNotice == .sent)
        #expect(f.store.pendingSends.isEmpty)
        #expect(f.storage.pending.isEmpty)
    }

    @Test func aSyncThatDoesNotFindItSaysItDidNotGoOut() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        f.source.syncAnswer = .success(Self.history())
        await f.store.sync(Self.server)
        #expect(f.store.settledNotice == .notSent)
        #expect(f.store.pendingSends.isEmpty)
    }

    @Test func aFailedSyncKeepsThem() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        f.source.syncAnswer = .failure(.other("timed out"))
        await f.store.sync(Self.server)
        #expect(f.store.settledNotice == nil)
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsC.txid])
    }

    /// A sync that began before the send read the history before the send could be in it:
    /// "did not go out" would be a guess, and a send made on it could pay twice. Seen on the
    /// phone 25 Oct, when a sync begun on unlock ended after the send.
    @Test func aSyncBegunBeforeTheSendDoesNotSettleIt() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        let hold = Hold()
        f.source.syncHold = hold
        f.source.syncAnswer = .success(Self.history())
        let syncing = Task { await f.store.sync(Self.server) }
        await hold.reached()
        await Self.unknown(f, s.spendsC)
        hold.release()
        await syncing.value
        #expect(f.store.settledNotice == nil)
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsC.txid])
        f.source.syncHold = nil
        await f.store.sync(Self.server)
        #expect(f.store.settledNotice == .notSent)
        #expect(f.store.pendingSends.isEmpty)
    }

    /// The sends known when the sync began are settled, and one that came during it stays.
    @Test func aSyncSettlesOnlyTheSendsKnownWhenItBegan() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        let hold = Hold()
        f.source.syncHold = hold
        f.source.syncAnswer = .success(Self.history(s.spendsC.txid))
        let syncing = Task { await f.store.sync(Self.server) }
        await hold.reached()
        await Self.unknown(f, s.spendsD)
        hold.release()
        await syncing.value
        #expect(f.store.settledNotice == .sent)
        #expect(f.store.pendingSends.map(\.txid) == [s.spendsD.txid])
        #expect(f.storage.pending.map(\.txid) == [s.spendsD.txid])
    }

    /// A sync begun before the send that still finds it in the history: it went out. Kept
    /// pending, its coins would be gone from the wallet's unspent coins, and a new send would
    /// no longer have to conflict with it (Kimi's review, 28 Nov).
    @Test func aSyncBegunBeforeTheSendThatFindsItSaysItWentOut() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        let hold = Hold()
        f.source.syncHold = hold
        f.source.syncAnswer = .success(Self.history(s.spendsC.txid))
        let syncing = Task { await f.store.sync(Self.server) }
        await hold.reached()
        await Self.unknown(f, s.spendsC)
        hold.release()
        await syncing.value
        #expect(f.store.settledNotice == .sent)
        #expect(f.store.pendingSends.isEmpty)
        #expect(f.storage.pending.isEmpty)
    }

    // MARK: Removed or replaced (db-19)

    @Test func removeForgetsThemWithTheWallet() async throws {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        await Self.unknown(f, s.spendsC)
        f.store.remove()
        #expect(f.store.pendingSends.isEmpty)
        #expect(f.storage.pending.isEmpty)
        #expect(f.storage.text == nil)
    }

    /// Wallet B replaces A while A's send is still out; A's answer comes after.
    static func replacedDuringBroadcast(_ answer: Result<String, BroadcastProblem>) async throws -> (Fixture, FakeSource) {
        let f = try Self.imported()
        let s = try Self.twoSends(f)
        let b = FakeSource(try WalletEngine.inMemory(try DescriptorImport.parse(walletB)))
        f.storage.sources[try DescriptorImport.parse(walletB).external] = b
        let hold = Hold()
        f.source.broadcastHold = hold
        f.source.broadcastAnswer = answer
        let sending = Task { _ = try? await f.store.broadcast(s.spendsC, server: Self.server) }
        await hold.reached()
        f.store.adopt(try DescriptorImport.parse(walletB))
        hold.release()
        await sending.value
        return (f, b)
    }

    @Test func aSendFinishingAfterReplaceDoesNotShowTheOldWallet() async throws {
        let (f, b) = try await Self.replacedDuringBroadcast(.success("ignored"))
        #expect(f.store.snapshot == b.snapshot())
    }

    @Test func anUnknownOutcomeAfterReplaceIsNotPutOnTheNewWallet() async throws {
        let (f, _) = try await Self.replacedDuringBroadcast(.failure(.outcomeUnknown("connection broke")))
        #expect(f.store.pendingSends.isEmpty)
        #expect(f.storage.pending.isEmpty)
    }

    @Test func aSyncFinishingAfterReplaceDoesNotShowTheOldWallet() async throws {
        let f = try Self.imported()
        let b = FakeSource(try WalletEngine.inMemory(try DescriptorImport.parse(Self.walletB)))
        f.storage.sources[try DescriptorImport.parse(Self.walletB).external] = b
        let hold = Hold()
        f.source.syncHold = hold
        f.source.syncAnswer = .success(Self.history("old"))
        let syncing = Task { await f.store.sync(Self.server) }
        await hold.reached()
        f.store.adopt(try DescriptorImport.parse(Self.walletB))
        hold.release()
        await syncing.value
        #expect(f.store.snapshot == b.snapshot())
    }
}

/// The wallet's storage, in memory. Opening a wallet hands out the source the test set up
/// for its descriptors.
@MainActor
final class MemoryStorage: WalletStorage {
    var text: String?
    var pending: [PendingSend] = []
    var notes = WalletNotes()
    var sendsAll: Set<String> = []
    var sources: [String: FakeSource] = [:]

    struct NoSuchWallet: Error {}

    func loadDescriptors() -> String? { text }
    func saveDescriptors(_ text: String) { self.text = text }
    func openWallet(_ descriptors: WalletDescriptors) throws -> WalletSource {
        guard let source = sources[descriptors.external] else { throw NoSuchWallet() }
        return source
    }
    func forgetWallet() { text = nil }
    func loadPendingSends() -> [PendingSend] { pending }
    func savePendingSends(_ sends: [PendingSend]) { pending = sends }
    func loadNotes() -> WalletNotes { notes }
    func saveNotes(_ notes: WalletNotes) { self.notes = notes }
    func loadSendsAll() -> Set<String> { sendsAll }
    /// The disk write of the Send all txids fails, as `JSONFile.save` may without a word.
    var dropsSendsAll = false
    func saveSendsAll(_ txids: Set<String>) { if !dropsSendsAll { sendsAll = txids } }
    var databaseForgotten = 0
    func forgetDatabase() { databaseForgotten += 1 }
}

/// BDK without a server: the snapshot and drafts are a real in-memory wallet's, sync and
/// broadcast answer what the test says, and either can be held until the test releases it.
/// The test sets these before each call and reads them after it returns.
final class FakeSource: WalletSource, @unchecked Sendable {
    let engine: WalletEngine
    var syncAnswer: Result<WalletSnapshot, ConnectionProblem>?
    var broadcastAnswer: Result<String, BroadcastProblem> = .failure(.refused("not set"))
    var syncHold: Hold?
    var broadcastHold: Hold?
    /// What each draft was told to spend one of.
    var asked: [[String]] = []
    var broadcasts: [String] = []
    var knownSendsAll: Set<String> = []

    init(_ engine: WalletEngine) { self.engine = engine }

    func owns(address: String) -> Bool { engine.owns(address: address) }

    func knowSendsAll(_ txids: Set<String>) { knownSendsAll = txids }

    func snapshot() -> WalletSnapshot { engine.snapshot() }

    /// Reported, in this order, before the sync waits at its hold.
    var progressSteps: [Int] = []

    /// The last sync's progress, to report late.
    var lastProgress: SyncProgress?

    /// Answers for the next syncs, in order, before `syncAnswer`; and every sync, by `name`.
    var syncQueue: [WalletSnapshot] = []
    var name = ""
    var syncLog: SyncLog?

    func sync(_ server: ServerConfig, progress: @escaping SyncProgress) async throws(ConnectionProblem) -> WalletSnapshot {
        lastProgress = progress
        syncLog?.names.append(name)
        for step in progressSteps { progress(step) }
        await syncHold?.pass()
        if !syncQueue.isEmpty { return syncQueue.removeFirst() }
        return try (syncAnswer ?? .success(engine.snapshot())).get()
    }

    func nextReceiveAddress() -> String { engine.nextReceiveAddress() }

    func consolidationAddress() -> String { engine.consolidationAddress() }

    func feeInfo(_ server: ServerConfig) async throws(ConnectionProblem) -> FeeInfo {
        FeeInfo(minimum: 1, suggested: 2, fast: 5, slow: 1)
    }

    func draft(_ request: SendRequest, minimumFeeRate: SatPerVB, spendingOneOf: [String]) throws(SendProblem) -> PSBTDraft {
        asked.append(spendingOneOf)
        return try engine.draftPSBT(request, minimumFeeRate: minimumFeeRate, spendingOneOf: spendingOneOf,
                                    canSpend: PSBTDraftTests.testPolicy)
    }

    func draftSpeedUp(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB, adding: String?) throws(SendProblem) -> PSBTDraft {
        throw .other("not used")
    }

    func speedUpCoins(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> [SpeedUpCoin] {
        throw .other("not used")
    }

    func cancelMinimumFeeRate(_ txid: String, minimumFeeRate: SatPerVB) throws(SendProblem) -> SatPerVB {
        throw .other("not used")
    }

    func draftCancel(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> PSBTDraft {
        throw .other("not used")
    }

    func broadcast(_ ready: SignedPSBT.Ready, server: ServerConfig) async throws(BroadcastProblem) -> String {
        broadcasts.append(ready.txid)
        await broadcastHold?.pass()
        return try broadcastAnswer.get()
    }
}

/// The order in which fake sources were synced, across wallets.
final class SyncLog: @unchecked Sendable {
    var names: [String] = []
}

/// Keeps a call waiting: the call says when it got there, and goes on when the test releases it.
final class Hold: Sendable {
    private let arrived: AsyncStream<Void>
    private let arrive: AsyncStream<Void>.Continuation
    private let released: AsyncStream<Void>
    private let releaseIt: AsyncStream<Void>.Continuation

    init() {
        (arrived, arrive) = AsyncStream.makeStream()
        (released, releaseIt) = AsyncStream.makeStream()
    }

    func pass() async {
        arrive.yield()
        for await _ in released { return }
    }

    func reached() async {
        for await _ in arrived { return }
    }

    func release() { releaseIt.yield() }
}

/// When the lists say they were updated.
@MainActor
struct SyncedAtTests {
    @Test func setBySyncKeptOnFailureClearedOnRemove() async throws {
        let f = try WalletStoreTests.imported()
        #expect(f.store.syncedAt == nil)
        await f.store.sync(WalletStoreTests.server)
        let first = try #require(f.store.syncedAt)
        f.source.syncAnswer = .failure(.other("timed out"))
        await f.store.sync(WalletStoreTests.server)
        #expect(f.store.syncedAt == first)
        f.store.remove()
        #expect(f.store.syncedAt == nil)
    }
}

/// The count of addresses a running sync has asked about.
@MainActor
struct SyncProgressTests {
    /// Lets the hops to the main actor run.
    static func settle(_ f: WalletStoreTests.Fixture, until count: Int) async {
        for _ in 0..<100 where f.store.addressesChecked != count { await Task.yield() }
    }

    @Test func shownWhileRunningAndOnlyUpwards() async throws {
        let f = try WalletStoreTests.imported()
        let hold = Hold()
        f.source.syncHold = hold
        f.source.progressSteps = [10, 30, 20]
        let syncing = Task { await f.store.sync(WalletStoreTests.server) }
        await hold.reached()
        await Self.settle(f, until: 30)
        #expect(f.store.addressesChecked == 30)
        hold.release()
        await syncing.value
        #expect(f.store.addressesChecked == 0)
    }

    @Test func aLateCountAfterTheSyncIsIgnored() async throws {
        let f = try WalletStoreTests.imported()
        await f.store.sync(WalletStoreTests.server)
        let late = try #require(f.source.lastProgress)
        late(50)
        for _ in 0..<20 { await Task.yield() }
        #expect(f.store.addressesChecked == 0)
    }

    @Test func aSyncAfterARemovedOneStartsFromNothing() async throws {
        let f = try WalletStoreTests.imported()
        let hold = Hold()
        f.source.syncHold = hold
        f.source.progressSteps = [30]
        let first = Task { await f.store.sync(WalletStoreTests.server) }
        await hold.reached()
        await Self.settle(f, until: 30)
        f.store.remove()
        f.store.adopt(try DescriptorImport.parse(WalletStoreTests.walletA))
        let second = Hold()
        f.source.syncHold = second
        f.source.progressSteps = []
        let next = Task { await f.store.sync(WalletStoreTests.server) }
        await second.reached()
        #expect(f.store.addressesChecked == 0)
        hold.release()
        second.release()
        await first.value
        await next.value
    }

    @Test func theNextSyncStartsFromNothing() async throws {
        let f = try WalletStoreTests.imported()
        f.source.progressSteps = [50]
        await f.store.sync(WalletStoreTests.server)
        let hold = Hold()
        f.source.syncHold = hold
        f.source.progressSteps = [10]
        let syncing = Task { await f.store.sync(WalletStoreTests.server) }
        await hold.reached()
        await Self.settle(f, until: 10)
        #expect(f.store.addressesChecked == 10)
        hold.release()
        await syncing.value
    }
}
