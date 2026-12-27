import BitcoinDevKit
import Foundation

/// A transaction whose broadcast ended without an answer: the connection broke and the
/// server could not be asked afterwards, so it may or may not have it.
///
/// Until a sync settles it, every new send spends one of its coins too. Two transactions
/// that spend the same coin can never both confirm, so the user can never pay twice, even
/// if they give up on this one and send again.
public struct PendingSend: Codable, Equatable, Sendable {
    public let txid: String
    public let rawTransaction: Data
    /// The coins it spends, as "txid:vout".
    public let inputs: [String]
    public let date: Date
    /// A payment to someone, which every new payment must conflict with. A consolidation,
    /// speed up or cancel pays no one new, so it binds nothing (db-18).
    public let binds: Bool

    public init(_ ready: SignedPSBT.Ready, binds: Bool = true, date: Date = .now) {
        txid = ready.txid
        rawTransaction = ready.transaction.serialize()
        inputs = ready.transaction.input().map { "\($0.previousOutput.txid):\($0.previousOutput.vout)" }
        self.binds = binds
        self.date = date
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        txid = try c.decode(String.self, forKey: .txid)
        rawTransaction = try c.decode(Data.self, forKey: .rawTransaction)
        inputs = try c.decode([String].self, forKey: .inputs)
        date = try c.decode(Date.self, forKey: .date)
        // Stored before 0.1.11 without it: a payment, as every pending send was taken to be.
        binds = try c.decodeIfPresent(Bool.self, forKey: .binds) ?? true
    }

    public enum Settled: Equatable, Sendable {
        /// The server has it: it is in the wallet's history.
        case sent
        /// The server does not have it, so nothing was sent.
        case notSent
    }

    /// After a sync that succeeded. The sync fetched every transaction, in blocks and in the
    /// server's mempool, that touches the wallet's addresses, and this one spends the
    /// wallet's coins: if it is not in the history, the server does not have it.
    public func settle(after snapshot: WalletSnapshot) -> Settled {
        snapshot.history.contains { $0.txid == txid } ? .sent : .notSent
    }

    /// The same, already verified transaction, to send again.
    public func ready() throws -> SignedPSBT.Ready {
        let tx = try Transaction(transactionBytes: rawTransaction)
        return SignedPSBT.Ready(transaction: tx, txid: tx.computeTxid().description)
    }
}

/// What the server says when asked for a transaction after a broadcast failed.
enum BroadcastLookup: Equatable, Sendable {
    case found
    case notFound
    /// The server could not be asked.
    case unreachable(String)
}
