import BitcoinDevKit
import Foundation

/// One of the wallet's own sends that is still in the mempool, and can be replaced by the
/// same payment with a higher fee (RBF, BIP125). Only the wallet's own sends: an incoming
/// transaction can only be replaced by its sender.
public struct WaitingSend: Equatable, Hashable, Sendable, Identifiable {
    public let txid: String
    public let recipient: String
    /// Sats to the recipient.
    public let amount: UInt64
    public let fee: UInt64
    public let vsize: UInt64
    /// It sent everything to one address, so a higher fee comes out of the amount.
    public let sendsAll: Bool
    /// The lowest rate a replacement may pay: the old rate plus 1 sat/vB, as BDK and the
    /// node's incremental relay fee require.
    public let minimumFeeRate: SatPerVB
    /// When the wallet last saw it in the mempool.
    public let seen: Date?
    /// Paid to one of the wallet's own receive addresses: cancelling it would only move the
    /// coins again.
    public let toSelf: Bool
    /// The server no longer had it at the last sync (db-40). It is not cancelled: anyone who
    /// has it can broadcast it again, so it can still confirm.
    public internal(set) var dropped = false
    public var id: String { txid }

    /// The wallet makes these from its mempool; public for the app's previews.
    public init(txid: String, recipient: String, amount: UInt64, fee: UInt64, vsize: UInt64, sendsAll: Bool,
                minimumFeeRate: SatPerVB, seen: Date?, toSelf: Bool, dropped: Bool = false) {
        self.txid = txid
        self.recipient = recipient
        self.amount = amount
        self.fee = fee
        self.vsize = vsize
        self.sendsAll = sendsAll
        self.minimumFeeRate = minimumFeeRate
        self.seen = seen
        self.toSelf = toSelf
        self.dropped = dropped
    }

    /// sat/vB, as paid.
    public var feeRate: Double { Double(fee) / Double(max(vsize, 1)) }

    /// BDK's own rule (Wallet::create_tx): the old rate, in sat per 1 000 weight units
    /// rounded down, plus 1 sat/vB; then up to a tenth of a sat/vB (25 sat per 1 000).
    static func minimumFeeRate(fee: UInt64, weight: UInt64) -> SatPerVB {
        let required = fee * 1000 / max(weight, 1) + 250
        return SatPerVB(tenths: (required + 24) / 25)
    }
}

/// A coin a speed up could add, for the list the user picks it from.
public struct SpeedUpCoin: Equatable, Hashable, Sendable, Identifiable {
    public let coin: Coin
    public let state: State
    public var id: String { coin.outpoint }
    public var usable: Bool { state == .usable }

    public enum State: Sendable {
        case usable
        /// Too small to pay the higher fee together with the change.
        case tooSmall
        /// A replacement may not spend an unconfirmed coin (BIP125 rule 2).
        case unconfirmed
        /// A mining reward that cannot be spent yet.
        case locked
        /// The replacement could not be built with it, for another reason.
        case unusable
    }
}

/// One waiting send and the fee rate to replace it at: builds the replacement with the
/// original's coins only, or with one coin more.
private struct SpeedUpBuild {
    let engine: WalletEngine
    let original: WaitingSend
    let txid: Txid
    let feeRate: SatPerVB
    let minimum: SatPerVB
    let inputs: [String]
    let recipient: Script
    /// The wallet's unspent coins; the original's own are already spent.
    let coins: [(coin: Coin, outpoint: OutPoint)]
    let policy: (Coin) -> Bool
    let tip: UInt32

    /// The coins that may be added: those the policy allows.
    var extra: Set<String> { Set(coins.filter { policy($0.coin) }.map(\.coin.outpoint)) }

    func build(adding: String?) throws(SendProblem) -> PSBTDraft {
        // Every other coin is off limits, so BDK can only take the fee from the change or
        // from the one coin allowed.
        let unspendable = coins.filter { $0.coin.outpoint != adding }.map(\.outpoint)
        let allowed = Set(inputs).union(adding.map { [$0] } ?? [])
        do {
            func bump(_ rate: SatPerVB) throws -> Psbt {
                var builder = try BumpFeeTxBuilder(txid: txid, feeRate: try rate.bdk())
                    .sighash(sighash: WalletEngine.unifiedSighash)
                    .unspendable(unspendable: unspendable)
                if original.sendsAll {
                    builder = builder.setRecipients(recipients: []).drainTo(script: recipient)
                }
                return try builder.finish(wallet: engine.wallet)
            }
            var psbt = try bump(feeRate)
            // Change BDK keeps but our dust limit refuses goes to the fee, as BDK does below
            // its own. BumpFeeTxBuilder takes no absolute fee, so the rate goes up a tenth at a
            // time until BDK drops the change: then all of it is fee, as for a new send.
            var rate = feeRate
            while let small = WalletEngine.dust(in: psbt).first {
                guard small.scriptPubkey.toBytes() != recipient.toBytes() else {
                    throw SendProblem.amountTooSmall(minimum: DustLimit.minimum(for: recipient))
                }
                guard rate.tenths < feeRate.tenths + 10_000 else {
                    throw SendProblem.failedSelfCheck("change of \(small.value.toSat()) stays below the dust limit")
                }
                rate = SatPerVB(tenths: rate.tenths + 1)
                psbt = try bump(rate)
            }
            try WalletEngine.selfCheck(psbt, allowed: allowed)
            try WalletEngine.checkReplacement(psbt, of: original, inputs: inputs, adding: adding,
                                              recipient: recipient, feeRate: feeRate)
            var draft = try engine.summarize(psbt, recipient: recipient, address: original.recipient)
            draft.replacing = Replacement(txid: original.txid, previousFee: original.fee, previousAmount: original.amount)
            draft.sendsAll = original.sendsAll
            draft.addedCoins = Array(Set(psbt.extractTxUncheckedFeeRate().input().map { WalletEngine.id($0.previousOutput) })
                .subtracting(inputs))
            return draft
        } catch let problem as SendProblem {
            throw problem
        } catch CreateTxError.FeeRateTooLow, CreateTxError.FeeTooLow {
            throw .speedUpBelowMinimum(minimum)
        } catch CreateTxError.CoinSelection, CreateTxError.InsufficientFunds, CreateTxError.NoUtxosSelected {
            throw .insufficientFunds
        } catch CreateTxError.OutputBelowDustLimit {
            throw .amountTooSmall(minimum: DustLimit.minimum(for: recipient))
        } catch {
            throw .other("\(error)")
        }
    }

    /// Largest first, as in Coins.
    func candidates() throws(SendProblem) -> [SpeedUpCoin] {
        var result: [SpeedUpCoin] = []
        for (coin, _) in coins.sorted(by: { $0.coin.value > $1.coin.value }) {
            let state: SpeedUpCoin.State
            switch coin.state(tipHeight: tip == 0 ? nil : tip) {
            case .lockedCoinbase: state = .locked
            case .unconfirmed: state = .unconfirmed
            case .spendable where !policy(coin): state = .locked
            case .spendable:
                do {
                    _ = try build(adding: coin.outpoint)
                    state = .usable
                } catch .insufficientFunds {
                    state = .tooSmall
                } catch {
                    // One coin BDK cannot add, for whatever reason, is not offered. It must not
                    // take the whole list down, and with it the speed up that needs one coin.
                    DebugLog.log("speed up: cannot add a coin: \(error)")
                    state = .unusable
                }
            }
            result.append(SpeedUpCoin(coin: coin, state: state))
        }
        return result
    }
}

/// The unsigned replacement, and what it replaces, for Review.
public struct Replacement: Equatable, Sendable {
    public let txid: String
    public let previousFee: UInt64
    public let previousAmount: UInt64
    /// It sends the coins back to the wallet, so the payment it replaces cannot confirm.
    public var cancels = false
}

extension WalletEngine {
    /// The wallet's own sends in the mempool that can be replaced, newest first.
    func waitingSends() -> [WaitingSend] {
        // Kinglet cannot have sent from a watch-only wallet: its sends are all made elsewhere.
        guard canSend else { return [] }
        return wallet.transactions().compactMap { canonical -> WaitingSend? in
            guard case .unconfirmed(let seen) = canonical.chainPosition else { return nil }
            let tx = canonical.transaction
            // It spends the wallet's coins, so it is the wallet's own send.
            guard wallet.sentAndReceived(tx: tx).sent.toSat() > 0, tx.isExplicitlyRbf(),
                  let fee = try? wallet.calculateFee(tx: tx).toSat() else { return nil }
            let outputs = tx.output()
            let paid = outputs.filter { !isChange($0.scriptPubkey) }
            // Kinglet pays one address per send; anything else is not offered.
            guard paid.count == 1, let address = try? Address.fromScript(script: paid[0].scriptPubkey, network: .bitcoin)
            else { return nil }
            return WaitingSend(txid: "\(tx.computeTxid())", recipient: "\(address)", amount: paid[0].value.toSat(),
                               fee: fee, vsize: tx.vsize(),
                               // Only when the user sent everything: a set amount whose change
                               // went to the fee has one output too, and must keep its amount.
                               sendsAll: outputs.count == 1 && sendsAllTxids.contains("\(tx.computeTxid())"),
                               minimumFeeRate: WaitingSend.minimumFeeRate(fee: fee, weight: tx.weight()),
                               seen: seen.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                               toSelf: wallet.isMine(script: paid[0].scriptPubkey),
                               dropped: droppedSends.contains("\(tx.computeTxid())"))
        }
        .sorted { ($0.seen ?? .distantPast) > ($1.seen ?? .distantPast) }
    }

    func isChange(_ script: Script) -> Bool {
        wallet.derivationOfSpk(spk: script)?.keychain == .internal
    }

    /// The unsigned replacement of a waiting send: the same coins and payment with a higher
    /// fee, taken from the change. When it sent everything, from the amount instead. Only
    /// when the change is too small does it spend one coin more: `adding` if given, otherwise
    /// the smallest that is enough, and the draft names it in `addedCoins` (db-18). Never a
    /// coin more for a send of everything, which would send that coin too.
    public func draftSpeedUpPSBT(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB, adding: String? = nil,
                                 canSpend: ((Coin) -> Bool)? = nil) throws(SendProblem) -> PSBTDraft {
        guard canSend else { throw .watchOnly }
        releaseDraftChange()
        let bump = try speedUpSetup(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate, canSpend: canSpend)
        if let adding {
            guard !bump.original.sendsAll, bump.extra.contains(adding) else { throw .coinsNotSpendable }
            return try bump.build(adding: adding)
        }
        do {
            return try bump.build(adding: nil)
        } catch .insufficientFunds where !bump.original.sendsAll {
            let enough = try bump.candidates().filter(\.usable).map(\.coin)
            guard let smallest = enough.min(by: { $0.value < $1.value }) else { throw .notEnoughToSpeedUp }
            return try bump.build(adding: smallest.outpoint)
        }
    }

    /// Every coin of the wallet, and whether a speed up at `feeRate` can add it: for the
    /// list where the user picks the coin. Each is tried with BDK, since one more coin also
    /// makes the replacement larger.
    public func speedUpCoins(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB,
                             canSpend: ((Coin) -> Bool)? = nil) throws(SendProblem) -> [SpeedUpCoin] {
        try speedUpSetup(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate, canSpend: canSpend).candidates()
    }

    private func speedUpSetup(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB,
                              canSpend: ((Coin) -> Bool)?) throws(SendProblem) -> SpeedUpBuild {
        guard let original = waitingSends().first(where: { $0.txid == txid }),
              let id = try? Txid.fromString(hex: txid),
              let tx = try? wallet.getTx(txid: id)?.transaction
        else { throw .noLongerWaiting }
        let minimum = max(original.minimumFeeRate, minimumFeeRate)
        guard feeRate >= minimum else { throw .speedUpBelowMinimum(minimum) }
        let tip = wallet.latestCheckpoint().height
        let policy: (Coin) -> Bool = canSpend ?? { $0.state(tipHeight: tip == 0 ? nil : tip) == .spendable }
        guard let recipient = try? Address(address: original.recipient, network: .bitcoin).scriptPubkey()
        else { throw .unreadableAddress }
        return SpeedUpBuild(engine: self, original: original, txid: id, feeRate: feeRate, minimum: minimum,
                            inputs: tx.input().map { Self.id($0.previousOutput) }, recipient: recipient,
                            // Not its own change, which the replacement takes the place of.
                            coins: wallet.listUnspent().filter { "\($0.outpoint.txid)" != txid }
                                .map { (coin(from: $0), $0.outpoint) }, policy: policy, tip: tip)
    }

    /// The replacement, checked independently of how BDK built it: it spends every coin of the
    /// original, so the two conflict and only one can confirm; it pays the same recipient the
    /// same amount, or for a send of everything, all of it less the fee; and it pays enough
    /// more for the node to take it (BIP125 rule 4, at 1 sat/vB incremental relay fee).
    static func checkReplacement(_ psbt: Psbt, of original: WaitingSend, inputs: [String], adding: String? = nil,
                                 recipient: Script, feeRate: SatPerVB) throws(SendProblem) {
        let tx = psbt.extractTxUncheckedFeeRate()
        let spent = Set(tx.input().map { id($0.previousOutput) })
        if let missing = inputs.first(where: { !spent.contains($0) }) {
            throw .failedSelfCheck("does not spend \(missing) of the original")
        }
        // No coin the user was not told of: at most the one added.
        let added = spent.subtracting(inputs)
        guard added.isSubset(of: adding.map { [$0] } ?? []) else {
            throw .failedSelfCheck("spends \(added.count) coins the original did not")
        }
        let paid = tx.output().filter { $0.scriptPubkey.toBytes() == recipient.toBytes() }
        guard paid.count == 1 else { throw .failedSelfCheck("pays the recipient \(paid.count) times") }
        let fee: UInt64
        do { fee = try psbt.fee() } catch { throw .failedSelfCheck("no fee: \(error)") }
        if original.sendsAll {
            guard tx.output().count == 1, paid[0].value.toSat() + fee == original.amount + original.fee else {
                throw .failedSelfCheck("does not send everything to the recipient")
            }
        } else {
            guard paid[0].value.toSat() == original.amount else {
                throw .failedSelfCheck("recipient gets \(paid[0].value.toSat()), was \(original.amount)")
            }
        }
        guard paysEnoughMore(fee, feeRate: feeRate, than: original) else {
            throw .failedSelfCheck("fee \(fee) is not enough more than \(original.fee)")
        }
    }

    /// BIP125 rule 4 at the node's incremental relay fee of 1 sat/vB: the replacement pays
    /// at least the old fee plus 1 sat per vbyte of its own. BDK aims for at least feeRate on
    /// its estimate of the signed size, so fee / feeRate is at least that estimate.
    static func paysEnoughMore(_ fee: UInt64, feeRate: SatPerVB, than original: WaitingSend) -> Bool {
        let tenths = max(feeRate.tenths, 1)
        let vsize = (fee * 10 + tenths - 1) / tenths
        return fee >= original.fee + vsize
    }
}
