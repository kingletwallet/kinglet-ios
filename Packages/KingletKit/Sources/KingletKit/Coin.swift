import CryptoKit
import Foundation

/// An unspent output of the wallet, in the app's own terms.
public struct Coin: Equatable, Hashable, Sendable {
    public let txid: String
    public let vout: UInt32
    public let value: UInt64
    public let isCoinbase: Bool
    /// nil while in the mempool.
    public let confirmationHeight: UInt32?
    public let isChange: Bool
    /// Block time when confirmed, otherwise when last seen in the mempool.
    public let time: Date?

    public init(txid: String, vout: UInt32, value: UInt64, isCoinbase: Bool, confirmationHeight: UInt32?,
                isChange: Bool, time: Date?) {
        self.txid = txid
        self.vout = vout
        self.value = value
        self.isCoinbase = isCoinbase
        self.confirmationHeight = confirmationHeight
        self.isChange = isChange
        self.time = time
    }

    /// "txid:vout", the key the app's own records use for a coin.
    public var outpoint: String { "\(txid):\(vout)" }

    public enum State: Sendable {
        case spendable, unconfirmed, lockedCoinbase
    }

    /// First height of the 180 day rule (chainparams.cpp, CoinbaseMaturityLongStartHeight).
    public static let rollingMaturityHeight: UInt32 = 979_919
    /// 979920 - 973440 (CoinbaseMaturityBeforeRolling).
    public static let maturityBeforeRolling: UInt32 = 6480
    /// 180 * 144 (CoinbaseMaturityLong).
    public static let rollingMaturity: UInt32 = 25_920

    /// Confirmations a coinbase output needs before Knots v29.4.3 relays a spend of it
    /// (CoinbaseMaturityPolicy, tx_verify.cpp), which depends on the height it was mined
    /// at. Older rewards can be consensus valid sooner; a send only goes through once the
    /// node relays it, so that is the rule shown. Knots drops to 100 for rewards whose
    /// parent has a median time past at or after RDTS expiry (1 September 2027) unless a
    /// later soft fork changes that. Kept at 25920 here: it can never unlock too early, and
    /// what follows RDTS is undecided. Revisit when it is.
    public static func coinbaseMaturity(height: UInt32) -> UInt32 {
        height < rollingMaturityHeight ? maturityBeforeRolling : rollingMaturity
    }

    /// Depth is tip + 1 - height, as Knots counts it (CheckTxInputs: nSpendHeight -
    /// coin.nHeight, with the mempool spending at tip + 1). A coinbase output without a
    /// known depth stays locked. `coinbaseMaturity` overrides the mainnet rule for regtest.
    public func state(tipHeight: UInt32?, coinbaseMaturity: UInt32? = nil) -> State {
        guard isCoinbase else { return confirmationHeight == nil ? .unconfirmed : .spendable }
        guard let confirmationHeight, let tipHeight, tipHeight >= confirmationHeight,
              tipHeight - confirmationHeight + 1 >= coinbaseMaturity ?? Coin.coinbaseMaturity(height: confirmationHeight)
        else { return .lockedCoinbase }
        return .spendable
    }

    /// The first tip height at which a coinbase output can be spent; nil if not coinbase or
    /// unconfirmed.
    public var coinbaseSpendableFrom: UInt32? {
        guard isCoinbase, let confirmationHeight else { return nil }
        return confirmationHeight + Coin.coinbaseMaturity(height: confirmationHeight) - 1
    }

    /// sha256 over the sorted "txid:vout sats\n" lines: the format of blake-bdk/sync-bdk and
    /// node-scan.sh, so a sync can be compared with the node's scantxoutset without
    /// outpoints in any log.
    public static func digest(_ coins: [Coin]) -> String {
        let lines = coins.map { "\($0.txid):\($0.vout) \($0.value)\n" }.sorted()
        return SHA256.hash(data: Data(lines.joined().utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The wallet's balance, split the way the app shows it.
public struct Balance: Equatable, Sendable {
    public var spendable: UInt64 = 0
    public var unconfirmed: UInt64 = 0
    public var lockedCoinbase: UInt64 = 0
    public var total: UInt64 { spendable + unconfirmed + lockedCoinbase }

    public init(spendable: UInt64 = 0, unconfirmed: UInt64 = 0, lockedCoinbase: UInt64 = 0) {
        self.spendable = spendable
        self.unconfirmed = unconfirmed
        self.lockedCoinbase = lockedCoinbase
    }

    public init(coins: [Coin], tipHeight: UInt32?) {
        for coin in coins {
            switch coin.state(tipHeight: tipHeight) {
            case .spendable: spendable += coin.value
            case .unconfirmed: unconfirmed += coin.value
            case .lockedCoinbase: lockedCoinbase += coin.value
            }
        }
    }
}
