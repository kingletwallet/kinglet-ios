import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// Cancel payment (db-40): a replacement that spends a waiting send's coins back to the
/// wallet. Like SpeedUpTests, it prints "RBF-ORACLE <name> <original> <cancel>" lines for
/// blake-bdk/psbt-out/rbf-oracle.py, which has Knots regtest take the cancel in its place.
@Suite(.serialized) struct CancelSendTests {
    static let payment = SendRequest(address: PSBTDraftTests.recipient, amount: 20_000_000, feeRate: 1)

    static func outputs(_ base64: String) throws -> [TxOut] {
        try Psbt(psbtBase64: base64).extractTxUncheckedFeeRate().output()
    }

    @Test func aCancelSendsTheSameCoinsToANewChangeAddress() throws {
        let (engine, draft, send) = try SpeedUpTests.waiting(Self.payment)
        let minimum = try engine.cancelMinimumFeeRate(send.txid, minimumFeeRate: 1)
        let cancel = try engine.draftCancelPSBT(send.txid, feeRate: minimum, minimumFeeRate: 1)
        #expect(Set(try SpeedUpTests.inputs(cancel.base64)) == Set(try SpeedUpTests.inputs(draft.base64)))
        let outputs = try Self.outputs(cancel.base64)
        #expect(outputs.count == 1)
        #expect(engine.wallet.derivationOfSpk(spk: outputs[0].scriptPubkey)?.keychain == .internal)
        // Not the original's change address, which every node that had it has seen.
        let originalScripts = try Self.outputs(draft.base64).map { $0.scriptPubkey.toBytes() }
        #expect(!originalScripts.contains(outputs[0].scriptPubkey.toBytes()))
        #expect(cancel.recipientIsOwn)
        #expect(cancel.paid == cancel.fee)
        #expect(cancel.amount + cancel.fee == draft.spent)
        #expect(cancel.fee > draft.fee)
        #expect(cancel.replacing == Replacement(txid: send.txid, previousFee: draft.fee, previousAmount: 20_000_000,
                                                cancels: true))
        for input in try Psbt(psbtBase64: cancel.base64).input() {
            #expect(input.sighashType == "SIGHASH_ALL|SIGHASH_UNIFIED")
        }
        print("RBF-ORACLE wpkh-cancel \(draft.base64) \(cancel.base64)")
    }

    /// One output instead of two makes the cancel smaller, so BDK's own rule (the old rate
    /// plus 1 sat/vB) pays too little in all for the node (BIP125 rule 4).
    @Test func theMinimumIsAboveBDKsRuleSinceACancelIsSmaller() throws {
        let (engine, draft, send) = try SpeedUpTests.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                         amount: 20_000_000, feeRate: 10))
        let setup = try engine.cancelSetup(send.txid)
        let atBDKsRule = try setup.build(send.minimumFeeRate)
        #expect(!WalletEngine.paysEnoughMore(try atBDKsRule.fee(), feeRate: send.minimumFeeRate, than: send))
        let minimum = try engine.cancelMinimumFeeRate(send.txid, minimumFeeRate: 1)
        #expect(minimum > send.minimumFeeRate)
        #expect(throws: SendProblem.speedUpBelowMinimum(minimum)) {
            try engine.draftCancelPSBT(send.txid, feeRate: minimum.tenthLess, minimumFeeRate: 1)
        }
        // The lowest: a tenth less fails the node's rule.
        let below = try setup.build(minimum.tenthLess)
        #expect(!WalletEngine.paysEnoughMore(try below.fee(), feeRate: minimum.tenthLess, than: send))
        // The check refuses what BDK builds at its own rule, apart from the minimum.
        #expect(throws: SendProblem.self) { try setup.check(atBDKsRule, feeRate: send.minimumFeeRate) }
        let cancel = try engine.draftCancelPSBT(send.txid, feeRate: minimum, minimumFeeRate: 1)
        print("RBF-ORACLE wpkh-cancel-at-10 \(draft.base64) \(cancel.base64)")
        // Red for the oracle: at BDK's rule alone Knots must refuse it.
        print("RBF-ORACLE-RED wpkh-cancel-bdk-rule \(draft.base64) \(atBDKsRule.serialize())")
    }

    /// The cancel's minimum to a tenth, from a send at 10.3 sat/vB: Knots takes it, and a tenth
    /// less it must refuse.
    @Test func aCancelInTenthsIsTakenAtItsMinimumAndNotBelow() throws {
        let (engine, draft, send) = try SpeedUpTests.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                         amount: 20_000_000, feeRate: 10.3))
        let setup = try engine.cancelSetup(send.txid)
        let minimum = try engine.cancelMinimumFeeRate(send.txid, minimumFeeRate: 1)
        #expect(minimum > send.minimumFeeRate)
        let cancel = try engine.draftCancelPSBT(send.txid, feeRate: minimum, minimumFeeRate: 1)
        print("RBF-ORACLE wpkh-cancel-tenths \(draft.base64) \(cancel.base64)")
        print("RBF-ORACLE-RED wpkh-cancel-tenth-less \(draft.base64) \(try setup.build(minimum.tenthLess).serialize())")
    }

    @Test func theServersRelayMinimumCanBeHigher() throws {
        let (engine, _, send) = try SpeedUpTests.waiting(Self.payment)
        #expect(try engine.cancelMinimumFeeRate(send.txid, minimumFeeRate: 40) == 40)
        #expect(throws: SendProblem.speedUpBelowMinimum(40)) {
            try engine.draftCancelPSBT(send.txid, feeRate: 39, minimumFeeRate: 40)
        }
    }

    @Test func aSendOfEverythingCanBeCancelled() throws {
        let (engine, draft, send) = try SpeedUpTests.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                         amount: nil, feeRate: 1))
        #expect(send.sendsAll)
        let minimum = try engine.cancelMinimumFeeRate(send.txid, minimumFeeRate: 1)
        let cancel = try engine.draftCancelPSBT(send.txid, feeRate: minimum, minimumFeeRate: 1)
        #expect(cancel.amount + cancel.fee == draft.spent)
        #expect(try Self.outputs(cancel.base64).count == 1)
        print("RBF-ORACLE wpkh-cancel-send-all \(draft.base64) \(cancel.base64)")
    }

    /// A dropped send is cancelled the same way: the cancel is then the only one nodes see.
    @Test func aDroppedSendCanBeCancelled() throws {
        let (engine, draft, send) = try SpeedUpTests.waiting(Self.payment)
        try engine.forgetDropped(now: Date(timeIntervalSince1970: 10 + 7200)) { "\($0)" != send.txid }
        #expect(engine.snapshot().waiting.first { $0.txid == send.txid }?.dropped == true)
        let cancel = try engine.draftCancelPSBT(send.txid, feeRate: 30, minimumFeeRate: 1)
        #expect(cancel.amount + cancel.fee == draft.spent)
    }

    /// If the cancel is lost, nothing stops the payment any more: it is back, with its buttons.
    @Test func aDroppedCancelBringsThePaymentBack() throws {
        let (engine, _, send) = try SpeedUpTests.waiting(Self.payment)
        let cancel = try engine.draftCancelPSBT(send.txid, feeRate: 30, minimumFeeRate: 1)
        let tx = try Psbt(psbtBase64: cancel.base64).extractTxUncheckedFeeRate()
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: tx, lastSeen: 20)])
        try #require(engine.snapshot().waiting.isEmpty)
        let lost = tx.computeTxid()
        try engine.forgetDropped(now: Date(timeIntervalSince1970: 20 + 7200)) { $0 != lost }
        #expect(!engine.snapshot().history.contains { $0.txid == "\(lost)" })
        #expect(engine.snapshot().waiting.map(\.txid) == [send.txid])
    }

    @Test func aPaymentToTheWalletItselfHasNothingToCancel() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let own = engine.receiveAddress(index: 5)
        let draft = try engine.draftPSBT(SendRequest(address: own, amount: 20_000_000, feeRate: 1),
                                         minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: tx, lastSeen: 10)])
        let send = try #require(engine.snapshot().waiting.first)
        #expect(send.toSelf)
        #expect(throws: SendProblem.self) {
            try engine.draftCancelPSBT(send.txid, feeRate: 30, minimumFeeRate: 1)
        }
    }

    /// The check stands apart from BDK: a speed up, which pays the recipient, is no cancel.
    @Test func theCheckRefusesWhatDoesNotSendEverythingBack() throws {
        let (engine, _, send) = try SpeedUpTests.waiting(Self.payment)
        let setup = try engine.cancelSetup(send.txid)
        let speedUp = try engine.draftSpeedUpPSBT(send.txid, feeRate: 30, minimumFeeRate: 1,
                                                  canSpend: PSBTDraftTests.testPolicy)
        #expect(throws: SendProblem.self) { try setup.check(try Psbt(psbtBase64: speedUp.base64), feeRate: 30) }
        // Nor is a speed up of a send of everything: one output with all of it, to the recipient.
        let (allEngine, _, all) = try SpeedUpTests.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                       amount: nil, feeRate: 1))
        let allSpeedUp = try allEngine.draftSpeedUpPSBT(all.txid, feeRate: 30, minimumFeeRate: 1,
                                                        canSpend: PSBTDraftTests.testPolicy)
        #expect(throws: SendProblem.self) {
            try allEngine.cancelSetup(all.txid).check(try Psbt(psbtBase64: allSpeedUp.base64), feeRate: 30)
        }
        // The real cancel passes the same check.
        try setup.check(try setup.build(30), feeRate: 30)
    }

    /// What a cancel sends back must clear our dust limit, not only BDK's (9 Nov): at a rate
    /// that leaves BDK's output between the two, it is refused.
    @Test func whatComesBackBelowOurDustLimitIsRefused() throws {
        let (engine, _, send) = try SpeedUpTests.waiting(Self.payment)
        let setup = try engine.cancelSetup(send.txid)
        func bdk(_ rate: SatPerVB) throws -> UInt64 {
            try BumpFeeTxBuilder(txid: setup.txid, feeRate: try rate.bdk())
                .sighash(sighash: WalletEngine.unifiedSighash)
                .unspendable(unspendable: setup.others)
                .setRecipients(recipients: [])
                .drainTo(script: setup.destination)
                .finish(wallet: engine.wallet)
                .extractTxUncheckedFeeRate().output()[0].value.toSat()
        }
        // What comes back, to a P2WPKH change address, falls as the rate rises: the lowest
        // rate that leaves less than our 490.
        // BDK refusing counts as less.
        var low: UInt64 = 10, high = setup.total * 10
        while low < high {
            let mid = (low + high) / 2
            if let back = try? bdk(SatPerVB(tenths: mid)), back >= 490 { low = mid + 1 } else { high = mid }
        }
        let rate = SatPerVB(tenths: low)
        let back = try bdk(rate)
        #expect(back >= 294 && back < 490)  // BDK's limit and ours
        #expect(throws: SendProblem.notEnoughToCancel) {
            try engine.draftCancelPSBT(send.txid, feeRate: rate, minimumFeeRate: 1)
        }
    }

    /// A cancel never takes another coin, even when its own cannot pay the fee.
    @Test func tooHighAFeeForTheCoinsIsRefused() throws {
        let (engine, _, send) = try SpeedUpTests.waiting(Self.payment)
        #expect(throws: SendProblem.notEnoughToCancel) {
            try engine.draftCancelPSBT(send.txid, feeRate: 10_000_000, minimumFeeRate: 1)
        }
    }
}
