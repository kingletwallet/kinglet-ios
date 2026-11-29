import Foundation

/// Picks the account in use from an export that holds several (Coldcard's JSON), so the user
/// is not asked a question about address types. Each account is synced against the user's
/// own server; only that server learns anything.
public enum AccountChooser {
    public struct Candidate: Equatable, Sendable {
        public let descriptors: WalletDescriptors
        public let balance: Balance
        /// True when the server knows transactions for this account.
        public let hasHistory: Bool
    }

    public enum Outcome: Equatable, Sendable {
        /// Exactly one account has history, or none has (then wpkh, the usual default).
        case chosen(Candidate)
        /// More than one account has history: the user picks, by balance.
        case several([Candidate])
    }

    public typealias Sync = @Sendable (WalletDescriptors) async throws(ConnectionProblem) -> WalletSnapshot

    public static func choose(_ accounts: [WalletDescriptors], sync: Sync) async throws(ConnectionProblem) -> Outcome {
        guard !accounts.isEmpty else { throw .other("no accounts") }
        var all: [Candidate] = []
        for d in accounts {
            all.append(try await check(d, sync: sync))
        }
        let used = all.filter(\.hasHistory)
        switch used.count {
        case 0: return .chosen(all.first { $0.descriptors.scriptType == .wpkh } ?? all[0])
        case 1: return .chosen(used[0])
        default: return .several(used)
        }
    }

    /// One account's balance and history on the server, for showing before it is imported.
    public static func check(_ d: WalletDescriptors, sync: Sync) async throws(ConnectionProblem) -> Candidate {
        let snapshot = try await sync(d)
        return Candidate(descriptors: d, balance: snapshot.balance,
                         hasHistory: !snapshot.history.isEmpty || !snapshot.coins.isEmpty)
    }

    /// Syncs a candidate in memory, without touching the stored wallet.
    public static func liveSync(_ server: ServerConfig, progress: @escaping SyncProgress = { _ in }) -> Sync {
        { d throws(ConnectionProblem) in
            let engine: WalletEngine
            do {
                engine = try WalletEngine.inMemory(d)
            } catch {
                throw .other("\(error)")
            }
            return try await engine.sync(server, progress: progress)
        }
    }
}
