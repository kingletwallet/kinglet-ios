import Foundation

/// A payment still in the mempool, as the list of wallets shows it under On the way (db-d40).
public struct OnTheWayItem: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case receiving
        case sending
        /// Between two of the wallets in Kinglet. `to` is the receiving wallet's name when
        /// the list shows it, nil when that wallet is hidden.
        case moving(to: String?)
        /// A send to the sending wallet itself: nothing leaves it but the fee.
        case toSelf
    }

    public let txid: String
    /// The wallet the row opens: the sender's, where a send can be sped up.
    public let walletID: String
    public let name: String
    public let kind: Kind
    public let sats: UInt64
    /// A send the server no longer had at the last sync; it is not waiting for a block.
    public let dropped: Bool
    public var id: String { walletID + ":" + txid }

    /// The rows for `wallets`, given in the list's order with the hidden ones too, so that a
    /// payment between two of them is Moving. A hidden wallet has no row of its own and its
    /// name is never shown: a move to or from one shows only the other wallet's name.
    public static func list(_ wallets: [(entry: WalletEntry, snapshot: WalletSnapshot?)]) -> [OnTheWayItem] {
        var senders: [String: WalletEntry] = [:]
        var receivers: [String: (entry: WalletEntry, received: UInt64)] = [:]
        for (entry, snapshot) in wallets {
            for send in snapshot?.waiting ?? [] where !send.toSelf { senders[send.txid] = entry }
            for payment in snapshot?.incoming ?? [] { receivers[payment.txid] = (entry, payment.received) }
        }
        var items: [OnTheWayItem] = []
        for (entry, snapshot) in wallets where !entry.hidden {
            guard let snapshot else { continue }
            for payment in snapshot.incoming {
                if let sender = senders[payment.txid], sender.id != entry.id {
                    // The sender's row has it, unless the sender is hidden.
                    guard sender.hidden else { continue }
                    items.append(OnTheWayItem(txid: payment.txid, walletID: entry.id, name: entry.name,
                                              kind: .moving(to: nil), sats: payment.received, dropped: false))
                } else {
                    items.append(OnTheWayItem(txid: payment.txid, walletID: entry.id, name: entry.name,
                                              kind: .receiving, sats: payment.received, dropped: false))
                }
            }
            // Spent elsewhere: Sending, with what left the wallet. Not Moving even when another
            // wallet in Kinglet receives part of it, since the rest may leave Kinglet.
            for spent in snapshot.outgoing {
                items.append(OnTheWayItem(txid: spent.txid, walletID: entry.id, name: entry.name,
                                          kind: .sending, sats: UInt64(-spent.net), dropped: false))
            }
            // Sent to itself elsewhere: what comes back, as Kinglet's own send to itself.
            for moved in snapshot.toSelfElsewhere {
                items.append(OnTheWayItem(txid: moved.txid, walletID: entry.id, name: entry.name,
                                          kind: .toSelf, sats: moved.received, dropped: false))
            }
            for send in snapshot.waiting {
                let kind: Kind
                var sats = send.amount
                if send.toSelf {
                    kind = .toSelf
                } else if let receiver = receivers[send.txid], receiver.entry.id != entry.id {
                    kind = .moving(to: receiver.entry.hidden ? nil : receiver.entry.name)
                    sats = receiver.received
                } else {
                    kind = .sending
                }
                items.append(OnTheWayItem(txid: send.txid, walletID: entry.id, name: entry.name, kind: kind,
                                          sats: sats, dropped: send.dropped))
            }
        }
        return items
    }
}

extension [OnTheWayItem] {
    /// What comes in from outside Kinglet, the only part of the total that can still vanish:
    /// change and moves between the wallets stay the user's whether they confirm or not.
    public var incomingFromOthers: UInt64 {
        filter { $0.kind == .receiving }.reduce(0) { $0 + $1.sats }
    }
}

extension WalletList {
    /// What waits for a block in the wallets the list shows (db-d40).
    public var onTheWay: [OnTheWayItem] {
        OnTheWayItem.list(entries.map { ($0, store($0.id)?.snapshot) })
    }
}
