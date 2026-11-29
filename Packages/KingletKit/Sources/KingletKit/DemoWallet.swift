import BitcoinDevKit
import Foundation

/// The built-in example wallet for App Store review and for trying the app without a
/// server. It is the BIP84 test key ("abandon ... about"), public and nobody's wallet,
/// funded by two regtest transactions. Coins and history are BDK's own, shown as confirmed
/// at made-up heights. Nothing here touches the network, and broadcast always refuses.
public final class DemoWallet: WalletSource, @unchecked Sendable {
    /// Stands in for a server where the app's plumbing asks for one; the demo never connects.
    public static let noServer = ServerConfig(url: "demo:", caCertificatePEM: "")

    public let descriptors: WalletDescriptors
    private let engine: WalletEngine
    /// Made-up chain state: a tip, and the height and time each funding transaction "confirmed".
    static let tipHeight: UInt32 = 976_500
    static let confirmed: [(height: UInt32, time: Date)] = [
        (976_102, Date(timeIntervalSince1970: 1_791_000_000)),
        (976_431, Date(timeIntervalSince1970: 1_791_200_000)),
    ]

    public init() throws {
        descriptors = try DescriptorImport.parse(
            "wpkh([73c5da0a/84h/0h/0h]xpub6CatWdiZiodmUeTDp8LT5or8nmbKNcuyvz7WyksVFkKB4RHwCD3XyuvPEbvqAQY3rAPshWcMLoP2fMFMKHPJ4ZeZXYVUhLv1VMrjPC7PW6V/<0;1>/*)")
        engine = try WalletEngine.inMemory(descriptors)
        let txs = try Self.funding.map { hex in
            UnconfirmedTx(tx: try Transaction(transactionBytes: Self.bytes(hex)), lastSeen: 1)
        }
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: txs)
    }

    public func snapshot() -> WalletSnapshot {
        let order = Self.fundingTxids
        func when(_ txid: String) -> (height: UInt32, time: Date)? {
            order.firstIndex(of: txid).map { Self.confirmed[$0] }
        }
        let coins = engine.coins().map {
            Coin(txid: $0.txid, vout: $0.vout, value: $0.value, isCoinbase: $0.isCoinbase,
                 confirmationHeight: when($0.txid)?.height, isChange: $0.isChange, time: when($0.txid)?.time)
        }
        let history = engine.history().map {
            HistoryEntry(txid: $0.txid, received: $0.received, sent: $0.sent,
                         confirmationHeight: when($0.txid)?.height, time: when($0.txid)?.time, toSelf: $0.toSelf,
                         inputCount: $0.inputCount)
        }
        .sorted { ($0.confirmationHeight ?? .max) > ($1.confirmationHeight ?? .max) }
        return WalletSnapshot(coins: coins, history: history, syncedHeight: Self.tipHeight)
    }

    public func sync(_ server: ServerConfig, progress: @escaping SyncProgress) async throws(ConnectionProblem) -> WalletSnapshot { snapshot() }

    public func nextReceiveAddress() -> String { engine.nextReceiveAddress() }

    public func consolidationAddress() -> String { engine.consolidationAddress() }

    public func feeInfo(_ server: ServerConfig) async throws(ConnectionProblem) -> FeeInfo {
        FeeInfo(minimum: 1, suggested: 2, fast: 5, slow: 1)
    }

    /// A real unsigned PSBT, built as for any wallet; only the coin policy accepts the
    /// demo's coins, which BDK holds as unconfirmed.
    public func draft(_ request: SendRequest, minimumFeeRate: SatPerVB, spendingOneOf: [String]) throws(SendProblem) -> PSBTDraft {
        try engine.draftPSBT(request, minimumFeeRate: minimumFeeRate, spendingOneOf: spendingOneOf,
                             canSpend: { !$0.isCoinbase })
    }

    public func draftSpeedUp(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB, adding: String?) throws(SendProblem) -> PSBTDraft {
        throw .notInDemo
    }

    public func speedUpCoins(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> [SpeedUpCoin] {
        throw .notInDemo
    }

    public func cancelMinimumFeeRate(_ txid: String, minimumFeeRate: SatPerVB) throws(SendProblem) -> SatPerVB {
        throw .notInDemo
    }

    public func draftCancel(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> PSBTDraft {
        throw .notInDemo
    }

    public func broadcast(_ ready: SignedPSBT.Ready, server: ServerConfig) async throws(BroadcastProblem) -> String {
        throw .refused("The demo wallet never sends.")
    }

    static var fundingTxids: [String] {
        funding.compactMap { try? Transaction(transactionBytes: bytes($0)).computeTxid().description }
    }

    private static func bytes(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).compactMap {
            let i = hex.index(hex.startIndex, offsetBy: $0)
            return UInt8(hex[i..<hex.index(i, offsetBy: 2)], radix: 16)
        })
    }

    // Regtest transactions paying the BIP84 test key 0.3 and 0.5: valid in form, on no real chain.
    static let funding = [
        "020000000143b5a986d3a3d8d082e197cc47f0f6b9f3ce014dc4a9a72aa5a06c4ba574df2b000000006a47304402202f541b6719995da9434eeae105245340a0b1a37b34c4e26f65c4192176651fc30220315d6db4b80dff5b5979da477e14d07f9e19123cdb653ab7b9102ec5b86c8a9d212103d9cc106abb2afd3a944cb50398f820aee1eb9ecb3cb683ff66148361a8b1cc27fdffffff0280c3c901000000001600149c90f934ea51fa0f6504177043e0908da6929983d4253c28010000001976a914bea63fe8fa5c72ade5d4cfe74cb94e0533eeb30588ac00000000",
        "02000000014e44a306260b0a35d6de96c7a35a7038fc228e12825be19e2848d63f04f66214010000006a47304402207b9482b05aca5074064cc9dc05bd1317554401963fec5e958124191c32487a030220749db0afb6132578141879bf9dcc7cb461a18093b54081fe6553f5da2b0ccc40212102694b9a9e79cea0286b481d5a83b759b55813d5650dfa663586028af37fa80e2cfdffffff028451330f010000001976a9146d649b3182235193513033f0558f8c1c4be8dac788ac80f0fa0200000000160014c0cebcd6c3d3ca8c75dc5ec62ebe55330ef910e200000000",
    ]
}
