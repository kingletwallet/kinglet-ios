import Foundation
import Testing
@testable import KingletKit

/// What the list of wallets shows under On the way (db-d40).
struct WalletSnapshotTests {
    static func entry(_ txid: String, received: UInt64, sent: UInt64, height: UInt32?, toSelf: Bool = false) -> HistoryEntry {
        HistoryEntry(txid: txid, received: received, sent: sent, confirmationHeight: height, time: nil, toSelf: toSelf)
    }

    @Test func incomingIsOnlyUnconfirmedPaymentsToTheWallet() {
        let history = [
            Self.entry("paid-to-us", received: 10_000, sent: 0, height: nil),
            Self.entry("own-send-with-change", received: 4_000, sent: 9_000, height: nil),
            Self.entry("consolidation", received: 8_800, sent: 9_000, height: nil, toSelf: true),
            Self.entry("confirmed", received: 5_000, sent: 0, height: 100),
            Self.entry("also-paid", received: 1, sent: 0, height: nil),
        ]
        let snapshot = WalletSnapshot(coins: [], history: history, syncedHeight: 120)
        #expect(snapshot.incoming.map(\.txid) == ["paid-to-us", "also-paid"])
    }

    /// A send made elsewhere, such as a channel a Lightning node opened with the same keys,
    /// is outgoing. Kinglet's own sends are in `waiting`, and a consolidation costs only the fee.
    @Test func outgoingIsUnconfirmedSpendingNotInWaiting() {
        let history = [
            Self.entry("channel-open", received: 0, sent: 50_195_760, height: nil),
            Self.entry("own-send", received: 4_000, sent: 9_000, height: nil),
            Self.entry("consolidation", received: 8_800, sent: 9_000, height: nil, toSelf: true),
            Self.entry("confirmed-send", received: 0, sent: 5_000, height: 100),
            Self.entry("paid-to-us", received: 10_000, sent: 0, height: nil),
        ]
        let own = WaitingSend(txid: "own-send", recipient: "bc1q", amount: 4_800, fee: 200, vsize: 141,
                              sendsAll: false, minimumFeeRate: 2, seen: nil, toSelf: false)
        let snapshot = WalletSnapshot(coins: [], history: history, syncedHeight: 120, waiting: [own])
        #expect(snapshot.outgoing.map(\.txid) == ["channel-open"])
    }

    @Test func nothingIncomingWhenAllIsConfirmed() {
        let snapshot = WalletSnapshot(coins: [], history: [Self.entry("a", received: 5, sent: 0, height: 1)], syncedHeight: 2)
        #expect(snapshot.incoming.isEmpty)
    }
}
