#if DEBUG
import KingletKit
import Foundation
import SwiftUI

/// Debug builds only: wallets in fixed states for SwiftUI previews. Each is the demo wallet's
/// public BIP84 test key with made-up coins (`DemoWallet`), never a real wallet, and nothing
/// here touches the network.
enum PreviewState {
    /// No wallet imported.
    case noWallet
    /// Imported, never synced.
    case notSynced
    /// The first sync is running and never ends.
    case syncing
    /// Synced, no coins and no history.
    case empty
    /// Synced, with the demo's coins and history.
    case funded
    /// Funded, imported without key origin.
    case watchOnly
    /// The demo's coins and history from an earlier sync; the latest one fails.
    case syncFailed(ConnectionProblem)
    /// Funded, a send whose outcome is unknown, and the server still unreachable.
    case pendingSend
    /// The built-in demo wallet, as Help starts it.
    case demo
    /// Funded, and a payment to the wallet waiting for a block.
    case receiving
    /// In the list, but its keys are not in the Keychain; and there but unreadable.
    case keysMissing, keysUnreadable
    /// Funded, and a send of the same payment as `.receiving` waiting for a block: two
    /// wallets in these states show one Moving row.
    case sendingToReceiving
    /// Every coin spent by a transaction made elsewhere, still unconfirmed.
    case spentElsewhere
    /// Funded, and a send to the wallet itself made with another app, still unconfirmed.
    case toSelfElsewhere
    /// Funded, and a mining reward still locked; the same with a payment in waiting for a
    /// block; and only the locked reward.
    case lockedRewards, lockedRewardsUnconfirmed, lockedOnly
}

extension WalletStore {
    @MainActor
    static func preview(_ state: PreviewState) -> WalletStore {
        let store = WalletStore(storage: PreviewStorage(state: state))
        if case .demo = state { store.startDemo() }
        return store
    }
}

extension View {
    /// The wallet in `state` and the server, as the app's root gives them to every view. A
    /// wallet in a state with one is the list's only wallet, "Wallet 1"; the screens inside a
    /// wallet see its store.
    func previewing(_ state: PreviewState, server: ServerConfig? = .preview) -> some View {
        let wallets: [(String, PreviewState)]
        switch state {
        case .noWallet, .demo: wallets = []
        default: wallets = [("Wallet 1", state)]
        }
        return previewing(wallets, noWallet: state, server: server)
    }

    /// Several wallets in the list, each in its own state.
    func previewing(_ wallets: [(name: String, state: PreviewState)], categories: [(name: String, position: Int)] = [],
                    noWallet: PreviewState = .noWallet, server: ServerConfig? = .preview) -> some View {
        let list = WalletList(storage: PreviewListStorage(wallets: wallets, categories: categories))
        let shown = list.entries.first.flatMap { list.store($0.id) } ?? WalletStore.preview(noWallet)
        return environment(shown)
            .environment(list)
            .environment(ServerStore(preview: server))
    }
}

/// The list in previews: the given wallets, by index, and nothing kept.
@MainActor
private struct PreviewListStorage: WalletListStorage {
    let wallets: [(name: String, state: PreviewState)]
    /// Each before the wallet at `position`.
    let categories: [(name: String, position: Int)]

    func loadState() -> WalletListState {
        WalletListState(wallets: wallets.indices.map { WalletEntry(id: "\($0)", name: wallets[$0].name) },
                        categories: categories.indices.map {
                            .init(category: WalletCategory(id: "c\($0)", name: categories[$0].name),
                                  position: categories[$0].position)
                        })
    }

    func saveState(_ state: WalletListState) {}

    func storage(for id: String) -> WalletStorage {
        PreviewStorage(state: Int(id).map { wallets[$0].state } ?? .noWallet)
    }
}

/// Shows `content` with an unsigned PSBT that pays BIP173's example address
/// (bc1qw508d6…, a published test vector) 0.1 XBT from the demo wallet's coins, or why
/// none could be built.
struct WithPreviewDraft<Content: View>: View {
    var amount: UInt64 = 10_000_000
    var feeRate: SatPerVB = 2
    @ViewBuilder let content: (PSBTDraft) -> Content

    var body: some View {
        switch Self.draft(amount: amount, feeRate: feeRate) {
        case .success(let draft): content(draft)
        case .failure(let error): Text("No preview draft: \(String(describing: error))").foregroundStyle(.red)
        }
    }

    private static func draft(amount: UInt64, feeRate: SatPerVB) -> Result<PSBTDraft, any Error> {
        Result {
            try DemoWallet().draft(SendRequest(address: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4",
                                               amount: amount, feeRate: feeRate),
                                   minimumFeeRate: 1, spendingOneOf: [])
        }
    }
}

extension ServerConfig {
    /// A stand-in server for previews; nothing connects to it.
    static let preview = ServerConfig(url: "ssl://electrum.example:50002", caCertificatePEM: "")
}

/// Keeps nothing: what it loads follows from the state.
@MainActor
struct PreviewStorage: WalletStorage {
    let state: PreviewState

    struct Unreadable: Error {}

    func loadDescriptors() throws -> String? {
        if case .noWallet = state { return nil }
        if case .demo = state { return nil }
        if case .keysMissing = state { return nil }
        if case .keysUnreadable = state { throw Unreadable() }
        guard let demo = try? DemoWallet() else { return nil }
        if case .watchOnly = state { return Self.withoutOrigin(demo.descriptors) }
        return "\(demo.descriptors.external)\n\(demo.descriptors.internal)"
    }

    func saveDescriptors(_ text: String) {}

    /// The demo wallet's descriptors with origin and checksum taken out.
    static func withoutOrigin(_ d: WalletDescriptors) -> String {
        [d.external, d.internal].map { $0.replacing(/\[[^\]]*\]/, with: "").replacing(/#.*$/, with: "") }
            .joined(separator: "\n")
    }

    func openWallet(_ descriptors: WalletDescriptors) throws -> WalletSource {
        try PreviewWallet(state: state)
    }

    func forgetWallet() {}

    func loadPendingSends() -> [PendingSend] {
        guard case .pendingSend = state else { return [] }
        // PendingSend is made from a signed transaction; a preview only needs one to exist,
        // spending the demo's first coin so Coins marks it.
        let coin = (try? DemoWallet().snapshot().coins.first?.outpoint) ?? "\(String(repeating: "cd", count: 32)):0"
        let json = """
            [{"txid": "\(String(repeating: "ab", count: 32))", "rawTransaction": "", \
            "inputs": ["\(coin)"], "date": 0}]
            """
        return (try? JSONDecoder().decode([PendingSend].self, from: Data(json.utf8))) ?? []
    }

    func savePendingSends(_ sends: [PendingSend]) {}

    /// One noted coin and transaction in a funded wallet, so the lists show a row with a note.
    func loadNotes() -> WalletNotes {
        guard case .funded = state, let snapshot = try? DemoWallet().snapshot(),
              let coin = snapshot.coins.first, let entry = snapshot.history.first else { return WalletNotes() }
        return WalletNotes(coins: [coin.outpoint: "Pool payouts"], transactions: [entry.txid: "Rent"])
    }

    func saveNotes(_ notes: WalletNotes) {}
}

/// The demo wallet with its snapshot and sync set by the state.
private final class PreviewWallet: WalletSource, @unchecked Sendable {
    /// The payment `.receiving` waits for and `.sendingToReceiving` sends.
    static let movedTxid = String(repeating: "ef", count: 32)
    static let elsewhereTxid = String(repeating: "cd", count: 32)
    static let rewardTxid = String(repeating: "ba", count: 32)
    private let demo: DemoWallet
    private let state: PreviewState

    init(state: PreviewState) throws {
        demo = try DemoWallet()
        self.state = state
    }

    func snapshot() -> WalletSnapshot {
        switch state {
        case .noWallet, .notSynced, .syncing, .keysMissing, .keysUnreadable:
            WalletSnapshot(coins: [], history: [], syncedHeight: nil)
        case .empty:
            WalletSnapshot(coins: [], history: [], syncedHeight: demo.snapshot().syncedHeight)
        case .funded, .watchOnly, .syncFailed, .pendingSend, .demo:
            demo.snapshot()
        case .receiving:
            {
                let funded = demo.snapshot()
                let payment = HistoryEntry(txid: Self.movedTxid, received: 10_000_000, sent: 0,
                                           confirmationHeight: nil, time: nil)
                return WalletSnapshot(coins: funded.coins, history: [payment] + funded.history,
                                      syncedHeight: funded.syncedHeight)
            }()
        case .spentElsewhere:
            {
                let funded = demo.snapshot()
                let spent = HistoryEntry(txid: Self.elsewhereTxid, received: 0, sent: 50_195_760,
                                         confirmationHeight: nil, time: nil, fee: 1_210, inputCount: 1)
                return WalletSnapshot(coins: [], history: [spent] + funded.history,
                                      syncedHeight: funded.syncedHeight)
            }()
        case .toSelfElsewhere:
            {
                let funded = demo.snapshot()
                let moved = HistoryEntry(txid: Self.elsewhereTxid, received: 30_000_000, sent: 30_000_282,
                                         confirmationHeight: nil, time: nil, toSelf: true, fee: 282, inputCount: 2)
                return WalletSnapshot(coins: funded.coins, history: [moved] + funded.history,
                                      syncedHeight: funded.syncedHeight)
            }()
        case .lockedRewards, .lockedRewardsUnconfirmed, .lockedOnly:
            {
                let funded = demo.snapshot()
                let tip = funded.syncedHeight ?? 0
                // A pool payout in the coinbase 100 blocks ago: locked for months yet.
                let reward = Coin(txid: Self.rewardTxid, vout: 0, value: 312_500_000, isCoinbase: true,
                                  confirmationHeight: tip - 100, isChange: false, time: nil)
                let mined = HistoryEntry(txid: Self.rewardTxid, received: 312_500_000, sent: 0,
                                         confirmationHeight: tip - 100, time: nil)
                if case .lockedOnly = state {
                    return WalletSnapshot(coins: [reward], history: [mined], syncedHeight: tip)
                }
                var coins = funded.coins + [reward]
                var history = [mined] + funded.history
                if case .lockedRewardsUnconfirmed = state {
                    coins.append(Coin(txid: Self.movedTxid, vout: 0, value: 10_000_000, isCoinbase: false,
                                      confirmationHeight: nil, isChange: false, time: nil))
                    history.insert(HistoryEntry(txid: Self.movedTxid, received: 10_000_000, sent: 0,
                                                confirmationHeight: nil, time: nil), at: 0)
                }
                return WalletSnapshot(coins: coins, history: history, syncedHeight: tip)
            }()
        case .sendingToReceiving:
            {
                let funded = demo.snapshot()
                let send = WaitingSend(txid: Self.movedTxid, recipient: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4",
                                       amount: 10_000_000, fee: 282, vsize: 141, sendsAll: false,
                                       minimumFeeRate: SatPerVB(tenths: 30), seen: nil, toSelf: false)
                return WalletSnapshot(coins: funded.coins, history: funded.history,
                                      syncedHeight: funded.syncedHeight, waiting: [send])
            }()
        }
    }

    func sync(_ server: ServerConfig, progress: @escaping SyncProgress) async throws(ConnectionProblem) -> WalletSnapshot {
        switch state {
        case .syncing:
            progress(40)
            try? await Task.sleep(for: .seconds(24 * 3600))
            return snapshot()
        case .notSynced:
            // Stays unsynced, as if no server had been asked yet.
            return snapshot()
        case .syncFailed(let problem):
            throw problem
        case .pendingSend:
            // A successful sync settles the send and it leaves the screen; the connection
            // that broke during the send is still down.
            throw .unreachable("Connection refused")
        default:
            return snapshot()
        }
    }

    func nextReceiveAddress() -> String { demo.nextReceiveAddress() }

    func consolidationAddress() -> String { demo.consolidationAddress() }

    func feeInfo(_ server: ServerConfig) async throws(ConnectionProblem) -> FeeInfo {
        try await demo.feeInfo(server)
    }

    func draft(_ request: SendRequest, minimumFeeRate: SatPerVB, spendingOneOf: [String]) throws(SendProblem) -> PSBTDraft {
        try demo.draft(request, minimumFeeRate: minimumFeeRate, spendingOneOf: spendingOneOf)
    }

    func draftSpeedUp(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB, adding: String?) throws(SendProblem) -> PSBTDraft {
        try demo.draftSpeedUp(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate, adding: adding)
    }

    func speedUpCoins(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> [SpeedUpCoin] {
        try demo.speedUpCoins(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate)
    }

    func cancelMinimumFeeRate(_ txid: String, minimumFeeRate: SatPerVB) throws(SendProblem) -> SatPerVB {
        try demo.cancelMinimumFeeRate(txid, minimumFeeRate: minimumFeeRate)
    }

    func draftCancel(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> PSBTDraft {
        try demo.draftCancel(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate)
    }

    func broadcast(_ ready: SignedPSBT.Ready, server: ServerConfig) async throws(BroadcastProblem) -> String {
        throw .refused("A preview never sends.")
    }
}
#endif
