import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// The user's notes on coins and transactions (db-18): what is stored, that they go with
/// the wallet, and that a send keeps its note.
@MainActor
struct UserNoteTests {
    // MARK: The text

    @Test func aNoteIsOneTrimmedLine() {
        #expect(UserNote.normalized("  Pool payouts \n") == "Pool payouts")
        #expect(UserNote.normalized("Exchange\nOctober") == "Exchange October")
    }

    @Test func nothingButSpaceRemovesTheNote() {
        #expect(UserNote.normalized("") == nil)
        #expect(UserNote.normalized(" \n\t ") == nil)
    }

    @Test func aLongNoteIsCut() throws {
        let long = String(repeating: "a", count: UserNote.maximumLength + 20)
        #expect(UserNote.normalized(long)?.count == UserNote.maximumLength)
        // Cut at a space, the note does not end in one.
        let spaced = String(repeating: "a", count: UserNote.maximumLength - 1) + " b"
        #expect(UserNote.normalized(spaced) == String(repeating: "a", count: UserNote.maximumLength - 1))
    }

    // MARK: In the store

    static func coins(_ f: WalletStoreTests.Fixture) throws -> [Coin] {
        let coins = try #require(f.store.snapshot?.coins)
        try #require(coins.count >= 2)
        return coins
    }

    @Test func aNoteIsStoredByOutpoint() throws {
        let f = try WalletStoreTests.imported()
        let coin = try Self.coins(f)[0]
        f.store.setNote("Pool payouts", for: [coin])
        #expect(f.store.note(for: coin) == "Pool payouts")
        #expect(f.storage.notes.coins == [coin.outpoint: "Pool payouts"])
    }

    @Test func severalCoinsGetTheSameNote() throws {
        let f = try WalletStoreTests.imported()
        let coins = try Self.coins(f)
        f.store.setNote("Exchange", for: coins)
        #expect(coins.allSatisfy { f.store.note(for: $0) == "Exchange" })
    }

    @Test func anEmptyNoteRemovesItAndLeavesTheOthers() throws {
        let f = try WalletStoreTests.imported()
        let coins = try Self.coins(f)
        f.store.setNote("Exchange", for: coins)
        f.store.setNote("  ", for: [coins[0]])
        #expect(f.store.note(for: coins[0]) == nil)
        #expect(f.store.note(for: coins[1]) == "Exchange")
        #expect(f.storage.notes.coins == [coins[1].outpoint: "Exchange"])
    }

    @Test func notesOutliveARestart() throws {
        let f = try WalletStoreTests.imported()
        let coin = try Self.coins(f)[0]
        f.store.setNote("Pool payouts", for: [coin])
        let restarted = WalletStore(storage: f.storage)
        #expect(restarted.note(for: coin) == "Pool payouts")
    }

    @Test func removingTheWalletForgetsItsNotes() throws {
        let f = try WalletStoreTests.imported()
        f.store.setNote("Pool payouts", for: [try Self.coins(f)[0]])
        f.store.remove()
        #expect(f.store.notes.isEmpty)
        #expect(f.storage.notes.isEmpty)
    }

    @Test func aNewImportStartsWithoutNotes() throws {
        let f = try WalletStoreTests.imported()
        let coin = try Self.coins(f)[0]
        f.store.setNote("Pool payouts", for: [coin])
        f.store.adopt(try DescriptorImport.parse(WalletStoreTests.walletA))
        #expect(f.store.note(for: coin) == nil)
        #expect(f.storage.notes.isEmpty)
    }

    @Test func theDemosNotesAreNeverStored() throws {
        let storage = MemoryStorage()
        let store = WalletStore(storage: storage)
        store.startDemo()
        let coin = try #require(store.snapshot?.coins.first)
        store.setNote("Try me", for: [coin])
        #expect(store.note(for: coin) == "Try me")
        #expect(storage.notes.isEmpty)
        store.leaveDemo()
        #expect(store.notes.isEmpty)
    }

    // MARK: Transactions

    @Test func aTransactionNoteIsStoredByTxid() throws {
        let f = try WalletStoreTests.imported()
        f.store.setNote(" Rent ", forTransaction: "aa")
        #expect(f.store.note(forTransaction: "aa") == "Rent")
        #expect(f.storage.notes.transactions == ["aa": "Rent"])
        f.store.setNote("", forTransaction: "aa")
        #expect(f.storage.notes.isEmpty)
    }

    @Test func removingTheWalletForgetsTransactionNotes() throws {
        let f = try WalletStoreTests.imported()
        f.store.setNote("Rent", forTransaction: "aa")
        f.store.remove()
        #expect(f.store.notes.isEmpty)
        #expect(f.storage.notes.isEmpty)
    }

    static func coin(txid: String, change: Bool) -> Coin {
        Coin(txid: txid, vout: 1, value: 1_000, isCoinbase: false, confirmationHeight: 1, isChange: change, time: nil)
    }

    @Test func changeShowsTheNoteOfTheSendItCameFrom() throws {
        let f = try WalletStoreTests.imported()
        let change = Self.coin(txid: "aa", change: true)
        #expect(f.store.changeSource(of: change) == nil)
        f.store.setNote("Rent", forTransaction: "aa")
        #expect(f.store.changeSource(of: change) == "Rent")
        // Read each time, so an edited note shows at once.
        f.store.setNote("Rent October", forTransaction: "aa")
        #expect(f.store.changeSource(of: change) == "Rent October")
        // Nothing is copied to the coin itself.
        #expect(f.store.note(for: change) == nil)
    }

    @Test func aReceivedCoinIsNotChangeFromAnything() throws {
        let f = try WalletStoreTests.imported()
        f.store.setNote("Salary", forTransaction: "aa")
        #expect(f.store.changeSource(of: Self.coin(txid: "aa", change: false)) == nil)
    }

    // MARK: A send keeps its note

    static func signedSend(_ f: WalletStoreTests.Fixture) throws -> (PSBTDraft, SignedPSBT.Ready) {
        let coin = try #require(f.engine.coins().first { !$0.isCoinbase })
        let draft = try f.engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000, feeRate: 2),
                                           minimumFeeRate: 1, spendingOneOf: [coin.outpoint],
                                           canSpend: PSBTDraftTests.testPolicy)
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        return (draft, SignedPSBT.Ready(transaction: tx, txid: tx.computeTxid().description))
    }

    @Test func aSentDraftsNoteGoesOnItsTransaction() async throws {
        let f = try WalletStoreTests.imported()
        let (draft, ready) = try Self.signedSend(f)
        f.source.broadcastAnswer = .success(ready.txid)
        _ = try await f.store.broadcast(ready, for: draft.noting("Rent"), server: WalletStoreTests.server)
        #expect(f.store.note(forTransaction: ready.txid) == "Rent")
    }

    @Test func aRefusedSendLeavesNoNote() async throws {
        let f = try WalletStoreTests.imported()
        let (draft, ready) = try Self.signedSend(f)
        f.source.broadcastAnswer = .failure(.refused("min relay fee not met"))
        _ = try? await f.store.broadcast(ready, for: draft.noting("Rent"), server: WalletStoreTests.server)
        #expect(f.store.notes.isEmpty)
    }

    @Test func aSendOfUnknownOutcomeKeepsItsNote() async throws {
        let f = try WalletStoreTests.imported()
        let (draft, ready) = try Self.signedSend(f)
        f.source.broadcastAnswer = .failure(.outcomeUnknown("connection broke"))
        _ = try? await f.store.broadcast(ready, for: draft.noting("Rent"), server: WalletStoreTests.server)
        #expect(f.store.note(forTransaction: ready.txid) == "Rent")
    }

    @Test func aSpeedUpKeepsTheReplacedSendsNote() async throws {
        let f = try WalletStoreTests.imported()
        var (draft, ready) = try Self.signedSend(f)
        f.store.setNote("Rent", forTransaction: "old")
        draft.replacing = Replacement(txid: "old", previousFee: 1, previousAmount: 10_000)
        f.source.broadcastAnswer = .success(ready.txid)
        _ = try await f.store.broadcast(ready, for: draft, server: WalletStoreTests.server)
        #expect(f.store.note(forTransaction: ready.txid) == "Rent")
    }

    @Test func aSpeedUpsOwnNoteWins() async throws {
        let f = try WalletStoreTests.imported()
        var (draft, ready) = try Self.signedSend(f)
        f.store.setNote("Rent", forTransaction: "old")
        draft.replacing = Replacement(txid: "old", previousFee: 1, previousAmount: 10_000)
        f.source.broadcastAnswer = .success(ready.txid)
        _ = try await f.store.broadcast(ready, for: draft.noting("Rent, faster"), server: WalletStoreTests.server)
        #expect(f.store.note(forTransaction: ready.txid) == "Rent, faster")
    }

    @Test func aWalletReplacedMidSendGetsNoNote() async throws {
        let f = try WalletStoreTests.imported()
        let (draft, ready) = try Self.signedSend(f)
        let hold = Hold()
        f.source.broadcastHold = hold
        f.source.broadcastAnswer = .success(ready.txid)
        let sending = Task { try? await f.store.broadcast(ready, for: draft.noting("Rent"), server: WalletStoreTests.server) }
        await hold.reached()
        f.store.remove()
        hold.release()
        _ = await sending.value
        #expect(f.store.notes.isEmpty)
        #expect(f.storage.notes.isEmpty)
    }

    // MARK: The coin's date

    @Test func aCoinCarriesItsTime() throws {
        // The funding transactions are applied as last seen at 1 s after the epoch.
        let coins = try PSBTDraftTests.fundedEngine().coins()
        #expect(!coins.isEmpty)
        #expect(coins.allSatisfy { $0.time == Date(timeIntervalSince1970: 1) })
    }

    @Test func theDemosCoinsHaveTheirMadeUpBlockTimes() throws {
        let coins = try DemoWallet().snapshot().coins
        let times = Set(DemoWallet.confirmed.map(\.time))
        #expect(!coins.isEmpty)
        #expect(coins.allSatisfy { $0.time.map(times.contains) == true })
    }

    @Test func aCancelSaysWhatItCancelled() {
        #expect(WalletStore.cancelNote(was: "Rent", amount: 10_000) == "Cancelled: Rent")
        #expect(WalletStore.cancelNote(was: nil, amount: 10_000)
                == "Cancelled payment of \(XBTAmount.string(10_000))")
        // A long note is cut to one line of at most 80 characters when stored.
        let long = String(repeating: "x", count: 80)
        #expect(UserNote.normalized(WalletStore.cancelNote(was: long, amount: 1))?.count == UserNote.maximumLength)
    }
}
