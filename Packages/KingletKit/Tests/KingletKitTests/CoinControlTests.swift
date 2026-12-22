import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// Sending from the coins the user chose, and consolidating them (db-18). The wallet is
/// PSBTDraftTests' funded BIP84 test key: 0.3 and 0.5, both unconfirmed to BDK.
struct CoinControlTests {
    static func coins(_ engine: WalletEngine) -> (small: Coin, large: Coin) {
        let sorted = engine.coins().sorted { $0.value < $1.value }
        return (sorted[0], sorted[1])
    }

    static func inputs(_ draft: PSBTDraft) throws -> Set<String> {
        Set(try SpeedUpTests.inputs(draft.base64))
    }

    @Test func aSendSpendsOnlyTheChosenCoin() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let (small, large) = Self.coins(engine)
        #expect(small.value == 30_000_000)
        for coin in [small, large] {
            let draft = try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000_000,
                                                         feeRate: 2, coins: [coin.outpoint]),
                                             minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
            #expect(try Self.inputs(draft) == [coin.outpoint])
            #expect(draft.amount == 10_000_000)
            #expect(draft.spent == coin.value)
        }
    }

    @Test func sendAllSpendsAllTheChosenCoinsAndNothingElse() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let (small, _) = Self.coins(engine)
        let draft = try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: nil, feeRate: 3,
                                                     coins: [small.outpoint]),
                                         minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        #expect(try Self.inputs(draft) == [small.outpoint])
        #expect(try Psbt(psbtBase64: draft.base64).output().count == 1)
        #expect(draft.amount + draft.fee == small.value)
        print("PSBT-ORACLE wpkh-chosen-send-all \(draft.base64)")
    }

    /// More than the chosen coins hold: refused, never topped up with another coin.
    @Test func tooLittleInTheChosenCoinsIsNotToppedUp() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let (small, _) = Self.coins(engine)
        #expect(throws: SendProblem.insufficientFunds) {
            try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 40_000_000, feeRate: 2,
                                             coins: [small.outpoint]),
                                 minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        }
    }

    @Test func aChoiceOfCoinsThatCannotBeSpentIsRefused() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let coinbase = WalletEngineTests.coinbaseTx(paying: 10_000_000, to: engine.receiveScript(index: 3))
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [
            UnconfirmedTx(tx: try Transaction(transactionBytes: coinbase), lastSeen: 2),
        ])
        let (small, _) = Self.coins(engine)
        let mining = try #require(engine.coins().first { $0.isCoinbase })
        let unknown = "\(String(repeating: "ab", count: 32)):0"
        for choice in [[mining.outpoint], [small.outpoint, mining.outpoint], [unknown], []] {
            #expect(throws: SendProblem.coinsNotSpendable) {
                try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 1_000_000, feeRate: 2,
                                                 coins: choice),
                                     minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
            }
        }
        // The app's own rule: an unconfirmed coin cannot be chosen either.
        #expect(throws: SendProblem.coinsNotSpendable) {
            try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 1_000_000, feeRate: 2,
                                             coins: [small.outpoint]), minimumFeeRate: 1)
        }
    }

    /// While a send may be on its way, a new one must spend one of its coins (db-19). A
    /// choice without one is refused rather than given one.
    @Test func aChoiceMustHoldACoinOfAnEarlierSendThatMayBeOnItsWay() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let (small, large) = Self.coins(engine)
        #expect(throws: SendProblem.selectionMissesEarlierSend) {
            try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 1_000_000, feeRate: 2,
                                             coins: [small.outpoint]),
                                 minimumFeeRate: 1, spendingOneOf: [large.outpoint], canSpend: PSBTDraftTests.testPolicy)
        }
        let draft = try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 1_000_000, feeRate: 2,
                                                     coins: [large.outpoint]),
                                         minimumFeeRate: 1, spendingOneOf: [large.outpoint], canSpend: PSBTDraftTests.testPolicy)
        #expect(try Self.inputs(draft) == [large.outpoint])
    }

    /// Consolidating: every chosen coin to one change address of the wallet, so Review shows
    /// only the fee, and the history calls it a send to itself.
    @Test func aConsolidationSpendsTheChosenCoinsToTheWalletItself() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let (small, large) = Self.coins(engine)
        let address = engine.consolidationAddress()
        let script = try Address(address: address, network: .bitcoin).scriptPubkey()
        #expect(engine.wallet.derivationOfSpk(spk: script)?.keychain == .internal)
        let draft = try engine.draftPSBT(SendRequest(address: address, amount: nil, feeRate: 2,
                                                     coins: [small.outpoint, large.outpoint]),
                                         minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        #expect(draft.recipientIsOwn)
        #expect(draft.paid == draft.fee)
        #expect(try Self.inputs(draft) == [small.outpoint, large.outpoint])
        #expect(try Psbt(psbtBase64: draft.base64).output().count == 1)
        print("PSBT-ORACLE wpkh-consolidate \(draft.base64)")

        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: tx, lastSeen: 10)])
        let entry = try #require(engine.history().first { $0.txid == tx.computeTxid().description })
        #expect(entry.toSelf)
        #expect(entry.consolidates)
        #expect(entry.net == -Int64(draft.fee))
        // A payment to someone else is not.
        #expect(engine.history().filter { $0.txid != entry.txid }.allSatisfy { !$0.toSelf })
    }

    /// One coin moved to the wallet itself is to self, but joins nothing.
    @Test func oneCoinToTheWalletIsNotAConsolidation() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let (small, _) = Self.coins(engine)
        let address = engine.consolidationAddress()
        let draft = try engine.draftPSBT(SendRequest(address: address, amount: nil, feeRate: 2, coins: [small.outpoint]),
                                         minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: tx, lastSeen: 10)])
        let entry = try #require(engine.history().first { $0.txid == tx.computeTxid().description })
        #expect(entry.toSelf)
        #expect(entry.inputCount == 1)
        #expect(!entry.consolidates)
    }

    @Test func aPaymentToSomeoneElseIsNotToSelf() throws {
        let (engine, _, send) = try SpeedUpTests.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                     amount: 20_000_000, feeRate: 1))
        let entry = try #require(engine.history().first { $0.txid == send.txid })
        #expect(!entry.toSelf)
    }
}

/// Speed up when the change cannot pay the higher fee (db-18). BDK adds only confirmed coins
/// to a replacement (BIP125 rule 2; bdk_wallet 3.1.0 create_tx), so this wallet is loaded
/// with its coins confirmed at block 100, under the app's own coin rule.
struct SpeedUpAddedCoinTests {
    /// Coins of 0.001 (spent by the send), 0.01, 0.00003 and 0.0006.
    static let values: [UInt64] = [100_000, 1_000_000, 3_000, 60_000]

    static func waiting(sendsAll: Bool = false, values: [UInt64] = values) throws -> (WalletEngine, WaitingSend, [Coin]) {
        let engine = try ConfirmedWallet.engine(paying: values)
        let coins = values.map { value in engine.coins().first { $0.value == value }! }
        let request = SendRequest(address: PSBTDraftTests.recipient, amount: sendsAll ? nil : 98_000, feeRate: 1,
                                  coins: [coins[0].outpoint])
        let draft = try engine.draftPSBT(request, minimumFeeRate: 1)
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: tx, lastSeen: 10)])
        // As the store does after the broadcast.
        if draft.sendsAll { engine.knowSendsAll([tx.computeTxid().description]) }
        let send = try #require(engine.snapshot().waiting.first { $0.txid == tx.computeTxid().description })
        return (engine, send, coins)
    }

    @Test func theChangeIsUsedWhenItIsEnough() throws {
        let (engine, send, coins) = try Self.waiting()
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: 5, minimumFeeRate: 1)
        #expect(bump.addedCoins.isEmpty)
        #expect(try CoinControlTests.inputs(bump) == [coins[0].outpoint])
    }

    @Test func whenTheChangeIsNotEnoughTheSmallestCoinThatIsEnoughIsAddedAndNamed() throws {
        let (engine, send, coins) = try Self.waiting()
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: 30, minimumFeeRate: 1)
        #expect(bump.addedCoins == [coins[3].outpoint])
        #expect(try CoinControlTests.inputs(bump) == [coins[0].outpoint, coins[3].outpoint])
        #expect(bump.amount == 98_000)
    }

    @Test func theUserCanAddAnotherCoin() throws {
        let (engine, send, coins) = try Self.waiting()
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: 30, minimumFeeRate: 1, adding: coins[1].outpoint)
        #expect(bump.addedCoins == [coins[1].outpoint])
        #expect(try CoinControlTests.inputs(bump) == [coins[0].outpoint, coins[1].outpoint])
        #expect(throws: SendProblem.insufficientFunds) {
            try engine.draftSpeedUpPSBT(send.txid, feeRate: 30, minimumFeeRate: 1, adding: coins[2].outpoint)
        }
    }

    @Test func theListSaysWhichCoinsAreEnough() throws {
        let (engine, send, coins) = try Self.waiting()
        // An incoming coin still in the mempool.
        let pending = try Transaction(transactionBytes: ConfirmedWallet.payment(500_000, to: engine.receiveScript(index: 9), seed: 9))
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: pending, lastSeen: 11)])
        let list = try engine.speedUpCoins(send.txid, feeRate: 30, minimumFeeRate: 1)
        let states = Dictionary(uniqueKeysWithValues: list.map { ($0.coin.value, $0.state) })
        #expect(states == [1_000_000: .usable, 60_000: .usable, 3_000: .tooSmall, 500_000: .unconfirmed])
        // Largest first; neither the spent coin nor the send's own change is offered.
        #expect(list.map(\.coin.value) == [1_000_000, 500_000, 60_000, 3_000])
        #expect(!list.contains { $0.coin.txid == send.txid || $0.coin.outpoint == coins[0].outpoint })
    }

    @Test func noCoinThatIsEnoughSaysSo() throws {
        let (engine, send, _) = try Self.waiting(values: [100_000, 3_000])
        #expect(throws: SendProblem.notEnoughToSpeedUp) {
            try engine.draftSpeedUpPSBT(send.txid, feeRate: 30, minimumFeeRate: 1)
        }
    }

    /// A coin added to a send of everything would be sent too, so the fee comes from the
    /// amount even with confirmed coins at hand.
    @Test func aSendOfEverythingNeverGetsACoinAdded() throws {
        let (engine, send, coins) = try Self.waiting(sendsAll: true)
        #expect(send.sendsAll)
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: 30, minimumFeeRate: 1)
        #expect(bump.addedCoins.isEmpty)
        #expect(try CoinControlTests.inputs(bump) == [coins[0].outpoint])
        #expect(throws: SendProblem.coinsNotSpendable) {
            try engine.draftSpeedUpPSBT(send.txid, feeRate: 30, minimumFeeRate: 1, adding: coins[1].outpoint)
        }
    }

    /// For blake-bdk/psbt-out/rbf-oracle.py: SeedSigner's code signs both, Knots regtest takes
    /// the original and then the replacement with the added coin.
    @Test func aSpeedUpWithAnAddedCoinForTheOracle() throws {
        let engine = try ConfirmedWallet.regtestFunded()
        let small = try #require(engine.coins().first { $0.value == 30_000_000 })
        let large = try #require(engine.coins().first { $0.value == 50_000_000 })
        let draft = try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 29_998_000, feeRate: 1,
                                                     coins: [small.outpoint]), minimumFeeRate: 1)
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: tx, lastSeen: 10)])
        let bump = try engine.draftSpeedUpPSBT(tx.computeTxid().description, feeRate: 30, minimumFeeRate: 1)
        #expect(bump.addedCoins == [large.outpoint])
        #expect(bump.amount == 29_998_000)
        print("RBF-ORACLE wpkh-added-coin \(draft.base64) \(bump.base64)")
    }

    /// The independent check refuses a replacement that spends a coin it was not told of.
    @Test func theCheckRefusesACoinNobodyWasToldOf() throws {
        let (engine, send, coins) = try Self.waiting()
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: 30, minimumFeeRate: 1, adding: coins[1].outpoint)
        let recipient = try Address(address: send.recipient, network: .bitcoin).scriptPubkey()
        let psbt = try Psbt(psbtBase64: bump.base64)
        try WalletEngine.checkReplacement(psbt, of: send, inputs: [coins[0].outpoint], adding: coins[1].outpoint,
                                          recipient: recipient, feeRate: 30)
        #expect(throws: SendProblem.self) {
            try WalletEngine.checkReplacement(psbt, of: send, inputs: [coins[0].outpoint],
                                              recipient: recipient, feeRate: 30)
        }
        #expect(throws: SendProblem.self) {
            try WalletEngine.checkReplacement(psbt, of: send, inputs: [coins[0].outpoint], adding: coins[3].outpoint,
                                              recipient: recipient, feeRate: 30)
        }
    }
}

/// A BIP84 test key wallet whose coins are confirmed: BDK's own ChangeSet, with a block at
/// height 100 and the payments anchored in it, loaded through a persister in memory.
enum ConfirmedWallet {
    static let height: UInt32 = 100

    /// Payments of `values` to the first receive addresses, from outpoints on no chain.
    static func engine(paying values: [UInt64]) throws -> WalletEngine {
        try engine { wallet in
            try values.enumerated().map { index, value in
                let script = wallet.peekAddress(keychain: .external, index: UInt32(index)).address.scriptPubkey().toBytes()
                return try Transaction(transactionBytes: payment(value, to: script, seed: UInt8(index)))
            }
        }
    }

    /// The Knots regtest funding of PSBTDraftTests, 0.3 and 0.5, confirmed, so a replacement
    /// can be checked by rbf-oracle.py.
    static func regtestFunded() throws -> WalletEngine {
        try engine { _ in
            try ["regtest-funding-1", "regtest-funding-2"].map { name in
                let url = try #require(Bundle.module.url(forResource: name, withExtension: "hex"))
                let hex = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                return try Transaction(transactionBytes: Data(hex: hex))
            }
        }
    }

    static func engine(confirming makeTxs: (Wallet) throws -> [Transaction]) throws -> WalletEngine {
        let descriptors = try DescriptorImport.parse("wpkh([73c5da0a/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)")
        let external = try Descriptor(descriptor: descriptors.external, networkKind: .main)
        let change = try Descriptor(descriptor: descriptors.internal, networkKind: .main)
        let created = MemoryPersistence(ChangeSet())
        let persister = Persister.custom(persistence: created)
        let wallet = try Wallet(descriptor: external, changeDescriptor: change, network: .bitcoin, persister: persister)
        _ = try wallet.persist(persister: persister)

        let block = try BlockHash.fromBytes(bytes: Data(repeating: 0x42, count: 32))
        let txs = try makeTxs(wallet)
        let anchors = txs.map {
            Anchor(confirmationBlockTime: ConfirmationBlockTime(blockId: BlockId(height: height, hash: block),
                                                                confirmationTime: 1_791_000_000),
                   txid: $0.computeTxid())
        }
        let confirmed = ChangeSet.fromAggregate(
            descriptor: nil, changeDescriptor: nil, network: nil,
            localChain: LocalChainChangeSet(changes: [ChainChange(height: height, hash: block)]),
            txGraph: TxGraphChangeSet(txs: txs, txouts: [:], anchors: anchors, lastSeen: [:], firstSeen: [:], lastEvicted: [:]),
            indexer: IndexerChangeSet(lastRevealed: [:]))
        let loaded = MemoryPersistence(ChangeSet.fromMerge(left: created.changeset, right: confirmed))
        let loadedPersister = Persister.custom(persistence: loaded)
        let reopened = try Wallet.load(descriptor: external, changeDescriptor: change, persister: loadedPersister)
        return WalletEngine(wallet: reopened, persister: loadedPersister)
    }

    /// A payment of `sats` to `script` from an outpoint on no chain; `seed` makes each txid
    /// its own.
    static func payment(_ sats: UInt64, to script: Data, seed: UInt8) -> Data {
        var tx = Data([2, 0, 0, 0, 1])                               // version 2, one input
        tx += Data(repeating: seed &+ 1, count: 32) + Data([0, 0, 0, 0])  // prevout
        tx += Data([0, 0xfd, 0xff, 0xff, 0xff, 1])                   // empty scriptSig, sequence, one output
        tx += withUnsafeBytes(of: sats.littleEndian) { Data($0) }
        tx += Data([UInt8(script.count)]) + script
        tx += Data([0, 0, 0, 0])                                     // locktime
        return tx
    }
}

/// BDK's ChangeSet kept in memory, merged on every persist.
final class MemoryPersistence: Persistence, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ChangeSet

    init(_ changeset: ChangeSet) { stored = changeset }

    var changeset: ChangeSet { lock.withLock { stored } }

    func initialize() throws -> ChangeSet { changeset }

    func persist(changeset: ChangeSet) throws {
        lock.withLock { stored = ChangeSet.fromMerge(left: stored, right: changeset) }
    }
}
