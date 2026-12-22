import BitcoinDevKit
import Foundation

/// One waiting send, and how to cancel it: a replacement (BIP125) that spends the same coins,
/// and only those, to the wallet's next change address. Once a block has either, the other
/// can never confirm. The fee comes out of the coins, so no other coin is needed.
struct CancelBuild {
    let engine: WalletEngine
    let original: WaitingSend
    let txid: Txid
    let inputs: [String]
    /// What the original's coins hold: its outputs and its fee.
    let total: UInt64
    let destination: Script
    let address: String
    /// Every other coin of the wallet, which the cancel must not spend.
    let others: [OutPoint]

    /// The lowest rate, to a tenth of a sat/vB, that is both BDK's rule for a replacement and
    /// enough more in all for the node. A cancel has one output, so it is smaller than the
    /// original, and BDK's rate rule alone would pay too little in all (BIP125 rule 4). The
    /// size does not depend on the rate, so a few builds find it.
    func minimum(_ relayMinimum: SatPerVB) throws(SendProblem) -> SatPerVB {
        var rate = max(original.minimumFeeRate, relayMinimum, SatPerVB(tenths: 1))
        for _ in 0..<20 {
            let psbt = try build(rate)
            let fee: UInt64
            do { fee = try psbt.fee() } catch { throw .other("\(error)") }
            if WalletEngine.paysEnoughMore(fee, feeRate: rate, than: original) { return rate }
            let vsize = (fee * 10 + rate.tenths - 1) / rate.tenths
            let needed = ((original.fee + vsize) * 10 + vsize - 1) / vsize
            rate = SatPerVB(tenths: max(rate.tenths + 1, needed))
        }
        throw .notEnoughToCancel
    }

    func build(_ feeRate: SatPerVB) throws(SendProblem) -> Psbt {
        do {
            let psbt = try BumpFeeTxBuilder(txid: txid, feeRate: try feeRate.bdk())
                .sighash(sighash: WalletEngine.unifiedSighash)
                .unspendable(unspendable: others)
                .setRecipients(recipients: [])
                .drainTo(script: destination)
                .finish(wallet: engine.wallet)
            // What comes back must be more than our dust limit, not only BDK's.
            guard WalletEngine.dust(in: psbt).isEmpty else { throw SendProblem.notEnoughToCancel }
            return psbt
        } catch let problem as SendProblem {
            throw problem
        } catch CreateTxError.FeeRateTooLow, CreateTxError.FeeTooLow {
            throw .speedUpBelowMinimum(original.minimumFeeRate)
        } catch CreateTxError.CoinSelection, CreateTxError.InsufficientFunds, CreateTxError.NoUtxosSelected,
                CreateTxError.OutputBelowDustLimit {
            throw .notEnoughToCancel
        } catch {
            throw .other("\(error)")
        }
    }

    /// The cancel, checked independently of how BDK built it: exactly the original's coins,
    /// one output to the wallet's own change address holding all of them less the fee, and
    /// enough more in fee for the node to take it.
    func check(_ psbt: Psbt, feeRate: SatPerVB) throws(SendProblem) {
        try WalletEngine.selfCheck(psbt, allowed: Set(inputs))
        let tx = psbt.extractTxUncheckedFeeRate()
        let spent = tx.input().map { WalletEngine.id($0.previousOutput) }
        guard Set(spent) == Set(inputs), spent.count == inputs.count else {
            throw .failedSelfCheck("does not spend exactly the original's \(inputs.count) coins")
        }
        let outputs = tx.output()
        guard outputs.count == 1, outputs[0].scriptPubkey.toBytes() == destination.toBytes(),
              engine.wallet.derivationOfSpk(spk: outputs[0].scriptPubkey)?.keychain == .internal
        else { throw .failedSelfCheck("does not send everything to one change address of the wallet") }
        let fee: UInt64
        do { fee = try psbt.fee() } catch { throw .failedSelfCheck("no fee: \(error)") }
        guard outputs[0].value.toSat() + fee == total else {
            throw .failedSelfCheck("returns \(outputs[0].value.toSat()) of \(total) less fee \(fee)")
        }
        guard WalletEngine.paysEnoughMore(fee, feeRate: feeRate, than: original) else {
            throw .failedSelfCheck("fee \(fee) is not enough more than \(original.fee)")
        }
    }
}

extension WalletEngine {
    /// The unsigned cancel of a waiting send at `feeRate`, for Review.
    public func draftCancelPSBT(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> PSBTDraft {
        guard canSend else { throw .watchOnly }
        releaseDraftChange()
        let cancel = try cancelSetup(txid)
        let minimum = try cancel.minimum(minimumFeeRate)
        guard feeRate >= minimum else { throw .speedUpBelowMinimum(minimum) }
        let psbt = try cancel.build(feeRate)
        try cancel.check(psbt, feeRate: feeRate)
        do {
            var draft = try summarize(psbt, recipient: cancel.destination, address: cancel.address)
            draft.replacing = Replacement(txid: txid, previousFee: cancel.original.fee,
                                          previousAmount: cancel.original.amount, cancels: true)
            return draft
        } catch {
            throw .other("\(error)")
        }
    }

    func cancelSetup(_ txid: String) throws(SendProblem) -> CancelBuild {
        guard let original = waitingSends().first(where: { $0.txid == txid }),
              let id = try? Txid.fromString(hex: txid),
              let tx = try? wallet.getTx(txid: id)?.transaction
        else { throw .noLongerWaiting }
        // A payment to the wallet itself has nothing to cancel.
        guard !original.toSelf else { throw .cancelToSelf }
        let inputs = tx.input().map { Self.id($0.previousOutput) }
        // A new change address, as for Consolidate: the original's change address has been
        // shown to every node that had it (your decision 27 Oct, db-40).
        let address = consolidationAddress()
        guard let destination = try? Address(address: address, network: .bitcoin).scriptPubkey()
        else { throw .unreadableAddress }
        return CancelBuild(engine: self, original: original, txid: id, inputs: inputs,
                           total: tx.output().reduce(original.fee) { $0 + $1.value.toSat() },
                           destination: destination, address: address,
                           // Not its own change, which the cancel takes the place of.
                           others: wallet.listUnspent().filter { "\($0.outpoint.txid)" != txid }.map(\.outpoint))
    }
}
