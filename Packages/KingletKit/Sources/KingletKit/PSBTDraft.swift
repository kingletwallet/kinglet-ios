import BitcoinDevKit
import Foundation

/// What the user asked to send.
public struct SendRequest: Equatable, Sendable {
    public var address: String
    /// Sats to the recipient; nil sends everything spendable, minus the fee.
    public var amount: UInt64?
    /// No built-in floor: the server's relay minimum decides.
    public var feeRate: SatPerVB
    /// The coins the user chose in Coins ("txid:vout"): the send spends exactly these, and
    /// with no amount all of them. nil lets BDK choose.
    public var coins: [String]?
    /// The coins of the last draft on the same screen ("txid:vout"), spent again while the
    /// amount still needs all of them. With change BDK draws coins at random, so without
    /// them the amounts Review suggests for small change would not come out again.
    public var preferredCoins: [String]?

    public init(address: String, amount: UInt64?, feeRate: SatPerVB, coins: [String]? = nil,
                preferredCoins: [String]? = nil) {
        self.address = address
        self.amount = amount
        self.feeRate = feeRate
        self.coins = coins
        self.preferredCoins = preferredCoins
    }
}

/// An unsigned PSBT ready to be shown as a QR code to the signer.
public struct PSBTDraft: Equatable, Sendable {
    /// Serialized PSBT bytes, for the QR code.
    public let psbt: Data
    public let base64: String
    public let recipient: String
    /// Sats to the recipient.
    public let amount: UInt64
    public let fee: UInt64
    /// Sats back to the wallet's change address, 0 if none.
    public let change: UInt64
    /// The recipient is one of this wallet's own addresses (SeedSigner then counts the
    /// payment as change too).
    public let recipientIsOwn: Bool
    public let inputCount: Int
    /// The weight once signed, as BDK counts it for the fee; 0 when not known.
    public internal(set) var weight: UInt64 = 0
    /// The rate the fee pays, rounded down to a tenth: the rate chosen, or more when change
    /// below the dust limit went to the fee (11 Nov: 1 sat/vB chosen, 5.4 paid). A signature
    /// can be a byte shorter than counted, so the transaction pays at least this.
    public var feeRate: SatPerVB? { weight == 0 ? nil : SatPerVB(tenths: fee * 40 / weight) }
    /// The coins spent ("txid:vout").
    public internal(set) var spentCoins: [String] = []
    /// Set when change below the dust limit went to the fee, with the amounts that avoid it.
    public internal(set) var smallChange: SmallChange?
    /// Sats of all the coins spent: what SeedSigner shows as input.
    public var spent: UInt64 { amount + fee + change }
    /// Set when this replaces a waiting send with a higher fee.
    public internal(set) var replacing: Replacement?
    /// It sends everything it spends to the recipient, as the user asked (Send all), so a
    /// speed up takes the higher fee from the amount. Not the same as one output: a set
    /// amount whose small change went to the fee has one output too.
    public internal(set) var sendsAll = false
    /// Coins a speed up spends that the replaced send did not ("txid:vout"), because its
    /// change could not pay the higher fee. Review names them.
    public internal(set) var addedCoins: [String] = []
    /// The user's note for the transaction, written in Send (db-18).
    public private(set) var note: String?

    /// The same draft with the user's note; an empty text means none.
    public func noting(_ text: String) -> PSBTDraft {
        var copy = self
        copy.note = UserNote.normalized(text)
        return copy
    }
    /// What leaves the wallet: the amount and the fee, or only the fee when the recipient is
    /// the wallet itself.
    public var paid: UInt64 { recipientIsOwn ? fee : amount + fee }
}

/// Change below the dust limit that went to the fee, and two amounts that keep it out of the
/// fee with the same coins and rate. Typed in Send, each gives exactly that transaction.
public struct SmallChange: Equatable, Sendable {
    public struct Choice: Equatable, Sendable {
        public let amount: UInt64
        public let fee: UInt64
        /// Sats back as change, 0 if none.
        public let change: UInt64
    }
    /// Sats of change in the fee.
    public let sats: UInt64
    /// All of it to the recipient, no change.
    public let sendAll: Choice
    /// So much less that change at the limit comes back; nil when the amount would fall below
    /// the recipient's own limit.
    public let keepChange: Choice?
}

public enum SendProblem: Error, Equatable, Sendable {
    /// Not a mainnet address (BLAKE2b uses bitcoin's mainnet addresses).
    case invalidAddress
    case insufficientFunds
    /// Below what the server's node relays.
    case feeRateBelowMinimum(SatPerVB)
    /// Below the recipient's dust threshold, in sats.
    case amountTooSmall(minimum: UInt64)
    /// An earlier send may be on its way, and none of its coins can be spent now, so a new
    /// send could not be made to conflict with it.
    case earlierSendUnsettled
    /// A replacement must pay at least this: the old rate plus 1 sat/vB.
    case speedUpBelowMinimum(SatPerVB)
    /// A chosen coin is spent, unconfirmed or a locked mining reward.
    case coinsNotSpendable
    /// An earlier send may be on its way, and none of the chosen coins is one of its coins,
    /// so this send would not conflict with it. Kinglet does not add one on its own.
    case selectionMissesEarlierSend
    /// The change cannot pay the higher fee, and no single coin that may be added can either.
    case notEnoughToSpeedUp
    /// The send's coins hold too little to pay the fee of a cancel and leave more than dust.
    case notEnoughToCancel
    /// The built PSBT failed the app's own checks; nothing is shown to the signer.
    case failedSelfCheck(String)
    /// The transaction to speed up or cancel is confirmed, replaced or gone since the screen
    /// was opened.
    case noLongerWaiting
    /// A payment to the wallet itself: there is nothing to cancel.
    case cancelToSelf
    /// The recipient's address, or the wallet's new change address, could not be turned into
    /// a script. Not expected to happen: both came from the wallet itself.
    case unreadableAddress
    /// The demo wallet has nothing to speed up or cancel.
    case notInDemo
    /// The wallet has no key origin, so no signer can sign for it (watch-only).
    case watchOnly
    /// A library's own error text, shown as it is.
    case other(String)
}

extension WalletEngine {
    /// Builds the unsigned PSBT. `canSpend` is the coin policy; the default spends confirmed
    /// coins, and coinbase outputs only once Knots relays a spend of them.
    public func draftPSBT(_ request: SendRequest, minimumFeeRate: SatPerVB, spendingOneOf: [String] = [],
                          canSpend: ((Coin) -> Bool)? = nil) throws(SendProblem) -> PSBTDraft {
        guard canSend else { throw .watchOnly }
        releaseDraftChange()
        let tip = wallet.latestCheckpoint().height
        let policy: (Coin) -> Bool = canSpend ?? { $0.state(tipHeight: tip == 0 ? nil : tip) == .spendable }
        let address: Address
        do {
            address = try Address(address: request.address.trimmingCharacters(in: .whitespacesAndNewlines),
                                  network: .bitcoin)
        } catch {
            throw .invalidAddress
        }
        guard request.feeRate >= minimumFeeRate else { throw .feeRateBelowMinimum(minimumFeeRate) }
        if let amount = request.amount, amount == 0 { throw .amountTooSmall(minimum: 0) }
        let script = address.scriptPubkey()
        if let amount = request.amount, amount < DustLimit.minimum(for: script) {
            throw .amountTooSmall(minimum: DustLimit.minimum(for: script))
        }
        let outputs = wallet.listUnspent()
        let locked = outputs.filter { !policy(coin(from: $0)) }.map(\.outpoint)
        let allowed = Set(outputs.filter { policy(coin(from: $0)) }.map { Self.id($0.outpoint) })
        // A pending send's coin that is still unspent: spending it too makes the two
        // transactions conflict, so at most one of them can ever confirm.
        let pendingCoins = outputs.filter { spendingOneOf.contains(Self.id($0.outpoint)) }
        let shared = pendingCoins.first { allowed.contains(Self.id($0.outpoint)) }
        if !pendingCoins.isEmpty && shared == nil { throw .earlierSendUnsettled }
        // The user's own choice is spent as it is: never a coin added to it, not even the
        // pending send's.
        var chosen: [OutPoint]?
        if let ids = request.coins {
            let wanted = Set(ids)
            guard !wanted.isEmpty, wanted.isSubset(of: allowed) else { throw .coinsNotSpendable }
            if !pendingCoins.isEmpty, !pendingCoins.contains(where: { wanted.contains(Self.id($0.outpoint)) }) {
                throw .selectionMissesEarlierSend
            }
            chosen = outputs.map(\.outpoint).filter { wanted.contains(Self.id($0)) }
        }
        // The last draft's coins, while the amount needs all of them: an amount lowered far
        // below them is better served by BDK's own choice.
        var preferred: [OutPoint]?
        if chosen == nil, let amount = request.amount, let ids = request.preferredCoins, !ids.isEmpty {
            let wanted = Set(ids)
            let coins = outputs.filter { wanted.contains(Self.id($0.outpoint)) }
            let values = coins.map { $0.txout.value.toSat() }
            if coins.count == wanted.count, wanted.isSubset(of: allowed),
               shared.map({ wanted.contains(Self.id($0.outpoint)) }) ?? true,
               amount > values.reduce(0, +) - (values.min() ?? 0) {
                preferred = coins.map(\.outpoint)
            }
        }
        do {
            if let preferred,
               let draft = try? draftPSBT(SendRequest(address: request.address, amount: request.amount,
                                                      feeRate: request.feeRate, coins: preferred.map(Self.id)),
                                          minimumFeeRate: minimumFeeRate, spendingOneOf: spendingOneOf, canSpend: policy) {
                return draft
            }
            var builder = try TxBuilder()
                .feeRate(feeRate: try request.feeRate.bdk())
                // SeedSigner signs with 0x21 only when every input declares it; without it,
                // it signs 0x01, which BLAKE2b accepts and bitcoin can replay.
                .sighash(sighash: Self.unifiedSighash)
                .unspendable(unspendable: locked)
            if let chosen {
                builder = builder.addUtxos(outpoints: chosen).manuallySelectedOnly()
            } else if let shared {
                builder = builder.addUtxo(outpoint: shared.outpoint)
            }
            if let amount = request.amount {
                builder = builder.addRecipient(script: script, amount: Amount.fromSat(satoshi: amount))
            } else if chosen != nil {
                // Without drainWallet, drainTo spends exactly the coins added.
                builder = builder.drainTo(script: script)
            } else {
                builder = builder.drainWallet().drainTo(script: script)
            }
            var psbt = try builder.finish(wallet: wallet)
            // Change BDK keeps but our dust limit refuses goes to the fee, as BDK does below
            // its own: the same coins and payment, one output fewer.
            var smallChange: SmallChange?
            if let amount = request.amount,
               let change = Self.dust(in: psbt).first(where: { isChange($0.scriptPubkey) }) {
                let inputs = psbt.extractTxUncheckedFeeRate().input().map(\.previousOutput)
                let fee = try psbt.fee(), left = change.value.toSat()
                psbt = try TxBuilder()
                    .feeAbsolute(feeAmount: Amount.fromSat(satoshi: fee + left))
                    .sighash(sighash: Self.unifiedSighash)
                    .addUtxos(outpoints: inputs)
                    .manuallySelectedOnly()
                    .addRecipient(script: script, amount: Amount.fromSat(satoshi: amount))
                    .finish(wallet: wallet)
                // What Review offers instead: the same coins drained to the recipient, or the
                // amount lowered until the change reaches the limit, at the same fee.
                let all = try TxBuilder()
                    .feeRate(feeRate: try request.feeRate.bdk())
                    .sighash(sighash: Self.unifiedSighash)
                    .addUtxos(outpoints: inputs)
                    .manuallySelectedOnly()
                    .drainTo(script: script)
                    .finish(wallet: wallet)
                let allFee = try all.fee()
                let limit = DustLimit.minimum(for: change.scriptPubkey)
                let lower = amount + left >= limit + DustLimit.minimum(for: script) ? amount + left - limit : nil
                smallChange = SmallChange(
                    sats: left,
                    sendAll: .init(amount: amount + left + fee - allFee, fee: allFee, change: 0),
                    keepChange: lower.map { .init(amount: $0, fee: fee, change: limit) })
            }
            if let small = Self.dust(in: psbt).first {
                // A send of everything whose amount is left below the limit.
                guard small.scriptPubkey.toBytes() != script.toBytes() else {
                    throw SendProblem.amountTooSmall(minimum: DustLimit.minimum(for: script))
                }
                throw SendProblem.failedSelfCheck("an output of \(small.value.toSat()) is below the dust limit")
            }
            try Self.selfCheck(psbt, allowed: allowed)
            let spent = Set(psbt.extractTxUncheckedFeeRate().input().map { Self.id($0.previousOutput) })
            // With a choice, the check below covers it: the choice holds a pending coin.
            if chosen == nil, let shared, !spent.contains(Self.id(shared.outpoint)) {
                throw SendProblem.failedSelfCheck("does not spend \(Self.id(shared.outpoint)) of the pending send")
            }
            if let chosen, spent != Set(chosen.map(Self.id)) {
                throw SendProblem.failedSelfCheck("spends other coins than the \(chosen.count) chosen")
            }
            var draft = try summarize(psbt, recipient: script, address: "\(address)")
            draft.smallChange = smallChange
            draft.sendsAll = request.amount == nil
            if let amount = request.amount, draft.amount != amount {
                throw SendProblem.failedSelfCheck("recipient gets \(draft.amount), asked \(amount)")
            }
            return draft
        } catch let problem as SendProblem {
            throw problem
        } catch CreateTxError.CoinSelection, CreateTxError.InsufficientFunds, CreateTxError.NoUtxosSelected {
            throw .insufficientFunds
        } catch CreateTxError.OutputBelowDustLimit {
            throw .amountTooSmall(minimum: DustLimit.minimum(for: script))
        } catch {
            throw .other("\(error)")
        }
    }

    /// "txid:vout", as `Coin.outpoint`.
    static func id(_ outpoint: OutPoint) -> String { "\(outpoint.txid):\(outpoint.vout)" }

    /// The outputs below our dust limit, which BDK, at Core's lower one, lets through.
    static func dust(in psbt: Psbt) -> [TxOut] {
        psbt.extractTxUncheckedFeeRate().output().filter { $0.value.toSat() < DustLimit.minimum(for: $0.scriptPubkey) }
    }

    /// PsbtSighashType string for ALL | UNIFIED (0x21), and how BDK prints it back.
    static let unifiedSighash = "0x21"
    static let unifiedSighashName = "SIGHASH_ALL|SIGHASH_UNIFIED"

    /// Checks the PSBT as built, independently of how it was built: every input declares
    /// 0x21 and spends a coin the policy allows.
    static func selfCheck(_ psbt: Psbt, allowed: Set<String>) throws(SendProblem) {
        let inputs = psbt.input()
        let spent = psbt.extractTxUncheckedFeeRate().input().map { id($0.previousOutput) }
        guard !inputs.isEmpty, inputs.count == spent.count else { throw .failedSelfCheck("no inputs") }
        for (input, outpoint) in zip(inputs, spent) {
            guard input.sighashType == unifiedSighashName else {
                throw .failedSelfCheck("input \(outpoint) declares \(input.sighashType ?? "no sighash")")
            }
            guard allowed.contains(outpoint) else { throw .failedSelfCheck("input \(outpoint) is not spendable") }
        }
    }

    func summarize(_ psbt: Psbt, recipient: Script, address: String) throws -> PSBTDraft {
        let tx = psbt.extractTxUncheckedFeeRate()
        var amount: UInt64 = 0, change: UInt64 = 0
        for output in tx.output() {
            if output.scriptPubkey.toBytes() == recipient.toBytes() {
                amount += output.value.toSat()
            } else {
                change += output.value.toSat()
            }
        }
        let base64 = psbt.serialize()
        return PSBTDraft(psbt: Data(base64Encoded: base64) ?? Data(), base64: base64, recipient: address,
                         amount: amount, fee: try psbt.fee(), change: change, recipientIsOwn: wallet.isMine(script: recipient),
                         inputCount: tx.input().count, weight: try signedWeight(tx),
                         spentCoins: tx.input().map { Self.id($0.previousOutput) })
    }

    /// The weight `tx` will have once signed, as BDK counts it for the fee: every input with
    /// the longest satisfaction its descriptor allows, plus the segwit marker, flag and each
    /// input's witness count, which an unsigned transaction does not serialize. BDK counts
    /// those for pkh too (3 units more than it needs for one input), so the same is done here.
    func signedWeight(_ tx: Transaction) throws -> UInt64 {
        let descriptor = try Descriptor(descriptor: wallet.publicDescriptor(keychain: .external), networkKind: .main)
        let inputs = UInt64(tx.input().count)
        return tx.weight() + 2 + inputs * (try descriptor.maxWeightToSatisfy() + 1)
    }
}

/// Fee rates from the user's server.
public struct FeeInfo: Equatable, Sendable {
    /// The node's relay minimum (Electrum blockchain.relayfee). The app's only floor.
    public let minimum: SatPerVB
    /// The node's estimate for confirmation within 6 blocks, never below `minimum`.
    public let suggested: SatPerVB?
    /// Within 2 blocks, the shortest target Knots estimates for.
    public let fast: SatPerVB?
    /// Within 24 blocks, about four hours.
    public let slow: SatPerVB?

    public init(minimum: SatPerVB, suggested: SatPerVB?, fast: SatPerVB? = nil, slow: SatPerVB? = nil) {
        self.minimum = minimum
        self.suggested = suggested.map { max($0, minimum) }
        self.fast = fast.map { max($0, minimum) }
        self.slow = slow.map { max($0, minimum) }
    }

    /// A fee rate to offer, and the server's target for it.
    public struct Choice: Equatable, Hashable, Sendable {
        public let name: String
        public let rate: SatPerVB
        /// nil for the bare minimum, which has no estimate behind it.
        public let blocks: Int?
    }

    /// The estimates as choices, fastest first, never below `floor` or the minimum. Equal rates
    /// are offered once, under the shortest target, so there is never a choice that is not
    /// one. With no estimate at all, only the minimum.
    public func choices(atLeast floor: SatPerVB = 0) -> [Choice] {
        let lowest = max(floor, minimum)
        var seen = Set<SatPerVB>()
        let estimates = [("Fast", 2, fast), ("Normal", 6, suggested), ("Slow", 24, slow)]
            .compactMap { name, blocks, rate in rate.map { Choice(name: name, rate: max($0, lowest), blocks: blocks) } }
            .filter { seen.insert($0.rate).inserted }
        return estimates.isEmpty ? [Choice(name: "Minimum", rate: lowest, blocks: nil)] : estimates
    }

    /// The choice to start from: the one for about 6 blocks, or the closest above it.
    public func preferred(atLeast floor: SatPerVB = 0) -> Choice {
        let choices = choices(atLeast: floor)
        let normal = suggested.map { max($0, floor, minimum) }
        return choices.last { choice in normal.map { choice.rate >= $0 } ?? true } ?? choices[0]
    }

    /// BTC/kB to sat/vB, rounded up to a tenth: for the relay minimum, never below what the
    /// node relays. Via whole sat/kB first, so 0.001 is exactly 100.
    static func satPerVbyte(btcPerKb: Double) -> SatPerVB? {
        satPerKb(btcPerKb).map { SatPerVB(tenths: ($0 + 99) / 100) }
    }

    /// BTC/kB to sat/vB, rounded to the nearest tenth: for an estimate, which is no floor.
    /// Rounding 1.007 up would offer 1.1 as a faster choice that is not one.
    static func estimateSatPerVbyte(btcPerKb: Double) -> SatPerVB? {
        satPerKb(btcPerKb).map { SatPerVB(tenths: max(($0 + 50) / 100, 1)) }
    }

    private static func satPerKb(_ btcPerKb: Double) -> UInt64? {
        // Above all the coins there are, a kB can't cost that: nonsense, and past UInt64 a trap.
        guard btcPerKb.isFinite, btcPerKb > 0, btcPerKb <= 21_000_000 else { return nil }
        let satPerKb = UInt64((btcPerKb * 100_000_000).rounded())
        return satPerKb > 0 ? satPerKb : nil
    }
}

/// The smallest output Kinglet makes. BDK refuses only below Bitcoin Core's default dust
/// relay fee of 3 sat/vB, but nodes on the BLAKE2b chain raise it (Jason Sopko recommends
/// 4.964, and the user's node refused 300 sats to P2WPKH on 9 Nov), and the Electrum protocol
/// does not tell the wallet its server's. So Kinglet counts at 5 sat/vB (db-d34).
public enum DustLimit {
    /// Sats per 1 000 vbytes.
    public static let relayFee: UInt64 = 5_000

    /// Bitcoin Core's GetDustThreshold (policy.cpp): the output's size plus the size of an
    /// input spending it (67 vbytes for a witness program, 148 otherwise), at `relayFee`
    /// rounded up as CFeeRate::GetFee does.
    public static func minimum(for script: Script, relayFee: UInt64 = relayFee) -> UInt64 {
        let bytes = script.toBytes()
        let compactSize = bytes.count < 0xfd ? 1 : 3
        let spend = isWitnessProgram(bytes) ? 32 + 4 + 1 + 107 / 4 + 4 : 32 + 4 + 1 + 107 + 4
        return (UInt64(8 + compactSize + bytes.count + spend) * relayFee + 999) / 1000
    }

    /// Core's CScript::IsWitnessProgram: a version opcode (OP_0, OP_1...OP_16) and one push
    /// of 2 to 40 bytes.
    static func isWitnessProgram(_ s: Data) -> Bool {
        guard s.count >= 4, s.count <= 42 else { return false }
        let version = s[s.startIndex], push = s[s.startIndex + 1]
        guard version == 0x00 || (0x51...0x60).contains(version) else { return false }
        return Int(push) + 2 == s.count
    }
}
