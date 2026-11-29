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

    @Test func nothingIncomingWhenAllIsConfirmed() {
        let snapshot = WalletSnapshot(coins: [], history: [Self.entry("a", received: 5, sent: 0, height: 1)], syncedHeight: 2)
        #expect(snapshot.incoming.isEmpty)
    }
}
