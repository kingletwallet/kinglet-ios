import Foundation
import Testing
@testable import KingletKit

/// What the list of wallets shows under On the way: Receiving, Sending, and Moving within
/// one wallet or between two in Kinglet (db-d40).
struct OnTheWayTests {
    static let savings = WalletEntry(id: "1", name: "Savings")
    static let daily = WalletEntry(id: "2", name: "Daily")
    static let secret = WalletEntry(id: "3", name: "Secret", hidden: true)

    static func incoming(_ txid: String, _ sats: UInt64) -> HistoryEntry {
        HistoryEntry(txid: txid, received: sats, sent: 0, confirmationHeight: nil, time: nil)
    }

    static func waiting(_ txid: String, _ sats: UInt64, toSelf: Bool = false) -> WaitingSend {
        WaitingSend(txid: txid, recipient: "bc1q", amount: sats, fee: 200, vsize: 141, sendsAll: false,
                    minimumFeeRate: 2, seen: nil, toSelf: toSelf)
    }

    static func snapshot(in incoming: [HistoryEntry] = [], out waiting: [WaitingSend] = []) -> WalletSnapshot {
        WalletSnapshot(coins: [], history: incoming, syncedHeight: 100, waiting: waiting)
    }

    @Test func paymentsInAndOutOfKingletAreReceivingAndSending() {
        let items = OnTheWayItem.list([
            (Self.savings, Self.snapshot(in: [Self.incoming("in", 10_000)], out: [Self.waiting("out", 5_000)])),
        ])
        #expect(items.map(\.kind) == [.receiving, .sending])
        #expect(items.map(\.sats) == [10_000, 5_000])
    }

    /// Spent elsewhere: Sending with what left the wallet, and the part another wallet in
    /// Kinglet receives stays Receiving there, since the rest may have left Kinglet.
    @Test func aSendMadeElsewhereIsSendingWithWhatLeft() {
        let spent = HistoryEntry(txid: "channel", received: 0, sent: 50_000, confirmationHeight: nil, time: nil)
        let items = OnTheWayItem.list([
            (Self.savings, WalletSnapshot(coins: [], history: [spent], syncedHeight: 100)),
            (Self.daily, Self.snapshot(in: [Self.incoming("channel", 35_000)])),
        ])
        #expect(items.map(\.kind) == [.sending, .receiving])
        #expect(items.map(\.sats) == [50_000, 35_000])
        #expect(items.map(\.walletID) == [Self.savings.id, Self.daily.id])
    }

    /// Not Moving: nothing leaves the wallet, and a move to a hidden wallet is Moving too.
    /// The total names only payments from outside Kinglet, not a move or change.
    @Test func onlyPaymentsFromOutsideAreIncoming() {
        let items = OnTheWayItem.list([
            (Self.savings, Self.snapshot(in: [Self.incoming("in", 10_000)], out: [Self.waiting("move", 5_000)])),
            (Self.daily, Self.snapshot(in: [Self.incoming("move", 5_000)], out: [Self.waiting("self", 7_000, toSelf: true)])),
        ])
        #expect(items.incomingFromOthers == 10_000)
        #expect([OnTheWayItem]().incomingFromOthers == 0)
    }

    /// Sent to itself with another app: To self too, with what comes back.
    @Test func aSendToItselfMadeElsewhereIsToSelf() {
        let moved = HistoryEntry(txid: "sparrow", received: 8_800, sent: 9_000, confirmationHeight: nil,
                                 time: nil, toSelf: true)
        let items = OnTheWayItem.list([(Self.savings, WalletSnapshot(coins: [], history: [moved], syncedHeight: 100))])
        #expect(items.map(\.kind) == [.toSelf])
        #expect(items.map(\.sats) == [8_800])
        #expect(items.incomingFromOthers == 0)
    }

    @Test func aSendToTheWalletItselfIsToSelf() {
        let items = OnTheWayItem.list([(Self.savings, Self.snapshot(out: [Self.waiting("self", 7_000, toSelf: true)]))])
        #expect(items.map(\.kind) == [.toSelf])
    }

    @Test func aPaymentBetweenTwoWalletsIsOneMovingRowAtTheSender() {
        let items = OnTheWayItem.list([
            (Self.savings, Self.snapshot(out: [Self.waiting("move", 5_000)])),
            (Self.daily, Self.snapshot(in: [Self.incoming("move", 5_000)])),
        ])
        #expect(items.count == 1)
        #expect(items.first?.kind == .moving(to: "Daily"))
        #expect(items.first?.walletID == Self.savings.id)
    }

    @Test func aMoveToAHiddenWalletNeverNamesIt() {
        let items = OnTheWayItem.list([
            (Self.savings, Self.snapshot(out: [Self.waiting("move", 5_000)])),
            (Self.secret, Self.snapshot(in: [Self.incoming("move", 5_000)])),
        ])
        #expect(items.map(\.kind) == [.moving(to: nil)])
        #expect(items.map(\.name) == ["Savings"])
    }

    @Test func aMoveFromAHiddenWalletShowsAtTheReceiver() {
        let items = OnTheWayItem.list([
            (Self.secret, Self.snapshot(out: [Self.waiting("move", 5_000)])),
            (Self.daily, Self.snapshot(in: [Self.incoming("move", 5_000)])),
        ])
        #expect(items.map(\.kind) == [.moving(to: nil)])
        #expect(items.map(\.walletID) == [Self.daily.id])
    }

    @Test func aHiddenWalletHasNoRows() {
        let items = OnTheWayItem.list([(Self.secret, Self.snapshot(in: [Self.incoming("in", 1)], out: [Self.waiting("out", 1)]))])
        #expect(items.isEmpty)
    }

    @Test func aWalletNotYetSyncedHasNoRows() {
        #expect(OnTheWayItem.list([(Self.savings, nil)]).isEmpty)
    }
}
