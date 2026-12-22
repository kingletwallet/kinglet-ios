import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// Replacing a waiting send with a higher fee (RBF). The wallet is PSBTDraftTests' funded
/// BIP84 test key; a send is "waiting" once its transaction is added as unconfirmed, as
/// after a broadcast. Its txid is the same signed or not (segwit).
///
/// The tests print "RBF-ORACLE <name> <original> <replacement>" so that
/// blake-bdk/psbt-out/rbf-oracle.py can have SeedSigner's code sign both and Knots regtest
/// take the original and then the replacement.
/// Serialized so the oracle lines are not interleaved with other output.
@Suite(.serialized) struct SpeedUpTests {
    static func waiting(_ request: SendRequest) throws -> (WalletEngine, PSBTDraft, WaitingSend) {
        let engine = try PSBTDraftTests.fundedEngine()
        let draft = try engine.draftPSBT(request, minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: tx, lastSeen: 10)])
        // As the store does after the broadcast.
        if draft.sendsAll { engine.knowSendsAll([tx.computeTxid().description]) }
        let send = try #require(engine.snapshot().waiting.first { $0.txid == tx.computeTxid().description })
        return (engine, draft, send)
    }

    static func inputs(_ base64: String) throws -> [String] {
        try Psbt(psbtBase64: base64).extractTxUncheckedFeeRate().input()
            .map { "\($0.previousOutput.txid):\($0.previousOutput.vout)" }
    }

    @Test func onlyTheWalletsOwnUnconfirmedSendsAreWaiting() throws {
        let (engine, draft, send) = try Self.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                 amount: 20_000_000, feeRate: 1))
        // The two incoming funding transactions are unconfirmed too, but not sends.
        #expect(engine.snapshot().waiting == [send])
        #expect(send.recipient == PSBTDraftTests.recipient)
        #expect(send.amount == 20_000_000)
        #expect(send.fee == draft.fee)
        #expect(!send.sendsAll)
        #expect(send.minimumFeeRate >= 2)
    }

    @Test func minimumIsTheOldRatePlusOneAsBDKCountsIt() {
        // Exactly 1 sat/vB: 250 sat per 1 000 wu, plus 250.
        #expect(WaitingSend.minimumFeeRate(fee: 140, weight: 560) == 2)
        // A little over 1 sat/vB rounds the requirement up to the next tenth past 2.
        #expect(WaitingSend.minimumFeeRate(fee: 141, weight: 561) == 2.1)
        #expect(WaitingSend.minimumFeeRate(fee: 1_410, weight: 561) == 11.1)
    }

    @Test func aSpeedUpPaysTheSameAmountWithAHigherFeeFromTheChange() throws {
        let (engine, draft, send) = try Self.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                 amount: 20_000_000, feeRate: 1))
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: 5, minimumFeeRate: 1,
                                               canSpend: PSBTDraftTests.testPolicy)
        #expect(bump.amount == 20_000_000)
        #expect(bump.fee > draft.fee)
        #expect(bump.feeRate == 5)
        #expect(bump.change == draft.change - (bump.fee - draft.fee))
        #expect(bump.replacing == Replacement(txid: send.txid, previousFee: draft.fee, previousAmount: 20_000_000))
        #expect(Set(try Self.inputs(bump.base64)) == Set(try Self.inputs(draft.base64)))
        for input in try Psbt(psbtBase64: bump.base64).input() {
            #expect(input.sighashType == "SIGHASH_ALL|SIGHASH_UNIFIED")
        }
        print("RBF-ORACLE wpkh-change \(draft.base64) \(bump.base64)")
    }

    /// Change that BDK keeps, at Core's dust limit, but ours refuses (9 Nov) goes to the fee:
    /// no coin added, one output, everything the original did not pay is fee.
    @Test func changeBelowOurDustLimitGoesToTheFee() throws {
        let probeEngine = try PSBTDraftTests.fundedEngine()
        let coin = try #require(probeEngine.wallet.listUnspent().first { $0.txout.value.toSat() == 30_000_000 })
        let id = WalletEngine.id(coin.outpoint)
        let probe = try probeEngine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 1_000_000,
                                                          feeRate: 1, coins: [id]),
                                              minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        let (engine, draft, send) = try Self.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                 amount: 30_000_000 - probe.fee - 1_000,
                                                                 feeRate: 1, coins: [id]))
        #expect(draft.change == 1_000)
        let others = engine.wallet.listUnspent().filter { "\($0.outpoint.txid)" != send.txid }.map(\.outpoint)
        var tried = false
        for tenths in send.minimumFeeRate.tenths...100 {
            let rate = SatPerVB(tenths: tenths)
            let bdk = try BumpFeeTxBuilder(txid: try Txid.fromString(hex: send.txid), feeRate: try rate.bdk())
                .sighash(sighash: WalletEngine.unifiedSighash)
                .unspendable(unspendable: others)
                .finish(wallet: engine.wallet)
            let change = bdk.extractTxUncheckedFeeRate().output()
                .filter { engine.wallet.derivationOfSpk(spk: $0.scriptPubkey)?.keychain == .internal }
            guard let small = change.first?.value.toSat(), small < 490 else { continue }
            let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: rate, minimumFeeRate: 1,
                                                   canSpend: PSBTDraftTests.testPolicy)
            #expect(bump.addedCoins.isEmpty)
            #expect(try Psbt(psbtBase64: bump.base64).extractTxUncheckedFeeRate().output().count == 1)
            #expect(bump.amount == send.amount)
            #expect(bump.fee == draft.fee + 1_000)
            // Review shows what the fee pays, not the rate the user chose.
            #expect(try #require(bump.feeRate) > rate)
            print("RBF-ORACLE wpkh-change-to-fee \(draft.base64) \(bump.base64)")
            tried = true
            break
        }
        #expect(tried)
    }

    /// Rates to a tenth (8 Nov): a send at 1.3 sat/vB pays between what 1 and 2 would, and its
    /// speed up at the lowest tenth allowed is one Knots takes in its place.
    @Test func aSpeedUpInTenthsIsTakenAtItsMinimum() throws {
        let request = SendRequest(address: PSBTDraftTests.recipient, amount: 20_000_000, feeRate: 1.3)
        let (engine, draft, send) = try Self.waiting(request)
        // The same coins before the send, so only the rate differs: BDK draws them at random.
        let before = try PSBTDraftTests.fundedEngine()
        for (rate, compare) in [(SatPerVB(1), (>) as (UInt64, UInt64) -> Bool), (2, (<))] {
            var other = request
            other.feeRate = rate
            other.coins = draft.spentCoins
            let fee = try before.draftPSBT(other, minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy).fee
            #expect(compare(draft.fee, fee))
        }
        #expect(send.minimumFeeRate.tenths % 10 != 0)
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: send.minimumFeeRate, minimumFeeRate: 1,
                                               canSpend: PSBTDraftTests.testPolicy)
        #expect(bump.amount == 20_000_000)
        print("RBF-ORACLE wpkh-tenths \(draft.base64) \(bump.base64)")
    }

    @Test func aSpeedUpOfSendAllTakesTheFeeFromTheAmount() throws {
        let (engine, draft, send) = try Self.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                 amount: nil, feeRate: 1))
        #expect(draft.sendsAll)
        #expect(send.sendsAll)
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: 4, minimumFeeRate: 1,
                                               canSpend: PSBTDraftTests.testPolicy)
        #expect(bump.change == 0)
        #expect(bump.amount + bump.fee == draft.amount + draft.fee)
        #expect(bump.amount < draft.amount)
        #expect(Set(try Self.inputs(bump.base64)) == Set(try Self.inputs(draft.base64)))
        print("RBF-ORACLE wpkh-send-all \(draft.base64) \(bump.base64)")
    }

    /// A payment of a set amount whose small change went to the fee has one output, like a
    /// send of everything. Its speed up must still pay the recipient the same amount, never
    /// take the higher fee from it.
    @Test func aSetAmountWithoutChangeIsNotTakenForSendAll() throws {
        let probe = try PSBTDraftTests.fundedEngine()
        let coin = try #require(probe.wallet.listUnspent().first { $0.txout.value.toSat() == 30_000_000 })
        let amount: UInt64 = 30_000_000 - 141 - 450
        let (engine, draft, send) = try Self.waiting(SendRequest(address: PSBTDraftTests.recipient, amount: amount,
                                                                 feeRate: 1, preferredCoins: [WalletEngine.id(coin.outpoint)]))
        try #require(draft.smallChange != nil)
        #expect(!draft.sendsAll)
        #expect(!send.sendsAll)
        if let bump = try? engine.draftSpeedUpPSBT(send.txid, feeRate: 4, minimumFeeRate: 1,
                                                   canSpend: PSBTDraftTests.testPolicy) {
            #expect(bump.amount == amount)
        }
    }

    @Test func belowTheMinimumIsRefusedBeforeBDK() throws {
        let (engine, _, send) = try Self.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                             amount: 20_000_000, feeRate: 1))
        #expect(throws: SendProblem.speedUpBelowMinimum(send.minimumFeeRate)) {
            try engine.draftSpeedUpPSBT(send.txid, feeRate: send.minimumFeeRate.tenthLess, minimumFeeRate: 1,
                                        canSpend: PSBTDraftTests.testPolicy)
        }
        // The server's relay minimum wins when it is higher.
        #expect(throws: SendProblem.speedUpBelowMinimum(50)) {
            try engine.draftSpeedUpPSBT(send.txid, feeRate: 40, minimumFeeRate: 50,
                                        canSpend: PSBTDraftTests.testPolicy)
        }
    }

    @Test func aSendThatIsNoLongerWaitingIsRefused() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let incoming = try #require(DemoWallet.fundingTxids.first)
        #expect(throws: SendProblem.self) {
            try engine.draftSpeedUpPSBT(incoming, feeRate: 5, minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        }
    }

    // MARK: The independent check, against replacements that are wrong on purpose

    static func checked(_ original: WaitingSend, _ bump: PSBTDraft, inputs: [String]) throws {
        let recipient = try Address(address: original.recipient, network: .bitcoin).scriptPubkey()
        try WalletEngine.checkReplacement(try Psbt(psbtBase64: bump.base64), of: original, inputs: inputs,
                                          recipient: recipient, feeRate: 5)
    }

    static func altered(_ send: WaitingSend, amount: UInt64? = nil, fee: UInt64? = nil, sendsAll: Bool? = nil) -> WaitingSend {
        WaitingSend(txid: send.txid, recipient: send.recipient, amount: amount ?? send.amount, fee: fee ?? send.fee,
                    vsize: send.vsize, sendsAll: sendsAll ?? send.sendsAll, minimumFeeRate: send.minimumFeeRate,
                    seen: send.seen, toSelf: send.toSelf)
    }

    @Test func theCheckRefusesAReplacementThatDoesNotConflict() throws {
        let (engine, draft, send) = try Self.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                 amount: 20_000_000, feeRate: 1))
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: 5, minimumFeeRate: 1,
                                               canSpend: PSBTDraftTests.testPolicy)
        let inputs = try Self.inputs(draft.base64)
        try Self.checked(send, bump, inputs: inputs)
        #expect(throws: SendProblem.self) {
            try Self.checked(send, bump, inputs: inputs + ["\(String(repeating: "ab", count: 32)):0"])
        }
    }

    @Test func theCheckRefusesAReplacementThatChangesThePayment() throws {
        let (engine, draft, send) = try Self.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                 amount: 20_000_000, feeRate: 1))
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: 5, minimumFeeRate: 1,
                                               canSpend: PSBTDraftTests.testPolicy)
        let inputs = try Self.inputs(draft.base64)
        #expect(throws: SendProblem.self) { try Self.checked(Self.altered(send, amount: 20_000_001), bump, inputs: inputs) }
        // Read as a send of everything, it would have to be the only output.
        #expect(throws: SendProblem.self) { try Self.checked(Self.altered(send, sendsAll: true), bump, inputs: inputs) }
    }

    @Test func theCheckRefusesAFeeTheNodeWouldNotTakeAsAReplacement() throws {
        let (engine, draft, send) = try Self.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                 amount: 20_000_000, feeRate: 1))
        let bump = try engine.draftSpeedUpPSBT(send.txid, feeRate: 5, minimumFeeRate: 1,
                                               canSpend: PSBTDraftTests.testPolicy)
        // BIP125 rule 4: the new fee must exceed the old by at least 1 sat per vbyte of the new one.
        let vsize = (bump.fee + 4) / 5
        let inputs = try Self.inputs(draft.base64)
        try Self.checked(Self.altered(send, fee: bump.fee - vsize), bump, inputs: inputs)
        #expect(throws: SendProblem.self) {
            try Self.checked(Self.altered(send, fee: bump.fee - vsize + 1), bump, inputs: inputs)
        }
    }
}

/// A wallet without key origin (watch-only) can never send from Kinglet, so none of its
/// unconfirmed sends is Kinglet's own: they are shown as sent elsewhere, and no draft is
/// made for it at all.
struct WatchOnlySendTests {
    /// The same keys and funding as PSBTDraftTests' wallet, without the origin, and one of
    /// its sends unconfirmed, as when another wallet with the keys sent it.
    static func watchOnlyWithASend() throws -> (WalletEngine, String) {
        let funded = try PSBTDraftTests.fundedEngine()
        let draft = try funded.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 20_000_000, feeRate: 1),
                                         minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        let send = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        let engine = try WalletEngine.inMemory(try DescriptorImport.parse(
            "wpkh(\(DescriptorImportTests.xpub)/<0;1>/*)"))
        var txs: [UnconfirmedTx] = []
        for name in ["regtest-funding-1", "regtest-funding-2"] {
            let url = try #require(Bundle.module.url(forResource: name, withExtension: "hex"))
            let hex = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            txs.append(UnconfirmedTx(tx: try Transaction(transactionBytes: Data(hex: hex)), lastSeen: 1))
        }
        txs.append(UnconfirmedTx(tx: send, lastSeen: 10))
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: txs)
        return (engine, send.computeTxid().description)
    }

    @Test func itsSendsAreSentElsewhereNotWaiting() throws {
        let (engine, txid) = try Self.watchOnlyWithASend()
        let snapshot = engine.snapshot()
        #expect(snapshot.waiting.isEmpty)
        #expect(snapshot.outgoing.contains { $0.txid == txid })
    }

    @Test func noDraftIsMadeForIt() throws {
        let (engine, txid) = try Self.watchOnlyWithASend()
        #expect(throws: SendProblem.watchOnly) {
            try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000, feeRate: 2),
                                 minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        }
        #expect(throws: SendProblem.watchOnly) {
            try engine.draftSpeedUpPSBT(txid, feeRate: 5, minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        }
        #expect(throws: SendProblem.watchOnly) {
            try engine.draftCancelPSBT(txid, feeRate: 5, minimumFeeRate: 1)
        }
    }
}
