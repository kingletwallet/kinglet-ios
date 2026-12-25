#if DEBUG
import KingletKit
import Foundation

/// Debug builds only: a send ends as if the connection broke and the server could not be
/// asked afterwards, so the screens for an unknown outcome (db-34) can be tried with a real
/// transaction. Launch with `-broadcastFault sent` (it goes out, the app is not told) or
/// `-broadcastFault notSent` (it never goes out); launched from the home screen it is off.
enum BroadcastFault: String {
    case sent, notSent

    static var current: BroadcastFault? {
        UserDefaults.standard.string(forKey: "broadcastFault").flatMap(BroadcastFault.init)
    }
}

/// The wallet with broadcast replaced by the fault; everything else is the wallet's own.
final class FaultyBroadcast: WalletSource, @unchecked Sendable {
    private let wallet: WalletSource
    private let descriptors: WalletDescriptors
    private let fault: BroadcastFault

    init(_ wallet: WalletSource, descriptors: WalletDescriptors, fault: BroadcastFault) {
        self.wallet = wallet
        self.descriptors = descriptors
        self.fault = fault
    }

    func knowSendsAll(_ txids: Set<String>) { wallet.knowSendsAll(txids) }


    func snapshot() -> WalletSnapshot { wallet.snapshot() }

    func sync(_ server: ServerConfig, progress: @escaping SyncProgress) async throws(ConnectionProblem) -> WalletSnapshot {
        try await wallet.sync(server, progress: progress)
    }

    func nextReceiveAddress() -> String { wallet.nextReceiveAddress() }

    func consolidationAddress() -> String { wallet.consolidationAddress() }

    func owns(address: String) -> Bool { wallet.owns(address: address) }

    func feeInfo(_ server: ServerConfig) async throws(ConnectionProblem) -> FeeInfo {
        try await wallet.feeInfo(server)
    }

    func draft(_ request: SendRequest, minimumFeeRate: SatPerVB, spendingOneOf: [String]) throws(SendProblem) -> PSBTDraft {
        DebugLog.log("draft: must spend one of \(spendingOneOf.count) pending coins")
        return try wallet.draft(request, minimumFeeRate: minimumFeeRate, spendingOneOf: spendingOneOf)
    }

    func draftSpeedUp(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB, adding: String?) throws(SendProblem) -> PSBTDraft {
        try wallet.draftSpeedUp(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate, adding: adding)
    }

    func speedUpCoins(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> [SpeedUpCoin] {
        try wallet.speedUpCoins(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate)
    }

    func cancelMinimumFeeRate(_ txid: String, minimumFeeRate: SatPerVB) throws(SendProblem) -> SatPerVB {
        try wallet.cancelMinimumFeeRate(txid, minimumFeeRate: minimumFeeRate)
    }

    func draftCancel(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> PSBTDraft {
        try wallet.draftCancel(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate)
    }

    /// For `sent`, the transaction goes out through a throwaway copy of the wallet: a
    /// successful broadcast adds it to the wallet it went through, and then the next sync
    /// would find it there even if the server never got it.
    func broadcast(_ ready: SignedPSBT.Ready, server: ServerConfig) async throws(BroadcastProblem) -> String {
        if fault == .sent {
            let throwaway: WalletEngine
            do {
                throwaway = try WalletEngine.inMemory(descriptors)
            } catch {
                throw .refused("fault: \(error)")
            }
            _ = try await throwaway.broadcast(ready, server: server)
        }
        DebugLog.log("broadcast: fault \(fault.rawValue), reported as outcome unknown")
        throw .outcomeUnknown("broadcast fault (\(fault.rawValue))")
    }
}
#endif
