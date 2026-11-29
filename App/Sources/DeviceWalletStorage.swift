import KingletKit
import Foundation
import Security

/// The wallets on this phone (db-33): in folders under Application Support, excluded from
/// backups, with each wallet's descriptors in the Keychain (this device only, not in backups).
/// A restored phone has neither, so it imports again and syncs.
enum DeviceWallets {
    @MainActor
    static func storage() -> FolderWalletListStorage {
        FolderWalletListStorage(root: .applicationSupportDirectory,
                                secrets: KeychainSecrets(service: "com.kingletwallet.descriptors"),
                                open: open)
    }

    @MainActor
    private static func open(_ descriptors: WalletDescriptors, at url: URL) throws -> WalletSource {
        let engine = try WalletEngine.open(descriptors, at: url)
        #if DEBUG
        if let fault = BroadcastFault.current {
            return FaultyBroadcast(engine, descriptors: descriptors, fault: fault)
        }
        #endif
        return engine
    }
}

/// Keeps nothing. The store behind the start screen and the demo, which is never stored.
struct NoWalletStorage: WalletStorage {
    struct NoWallet: Error {}

    func loadDescriptors() -> String? { nil }
    func saveDescriptors(_ text: String) {}
    func openWallet(_ descriptors: WalletDescriptors) throws -> WalletSource { throw NoWallet() }
    func forgetWallet() {}
    func loadPendingSends() -> [PendingSend] { [] }
    func savePendingSends(_ sends: [PendingSend]) {}
    func loadNotes() -> WalletNotes { WalletNotes() }
    func saveNotes(_ notes: WalletNotes) {}
}

extension WalletStore {
    /// The server to talk to: the user's, or the demo's stand-in that is never contacted.
    func server(_ store: ServerStore) -> ServerConfig? {
        isDemo ? DemoWallet.noServer : store.config
    }
}

struct KeychainFailure: Error {
    let status: OSStatus
}

/// Generic password items, one per account, holding descriptor text.
private struct KeychainSecrets: SecretStore {
    let service: String

    private func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: service,
         kSecAttrAccount: account]
    }

    func read(_ account: String) throws -> String? {
        var q = query(account)
        q[kSecReturnData] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        // Anything else, such as before the first unlock, may hide an item that is there.
        guard status == errSecSuccess, let data = item as? Data, let text = String(data: data, encoding: .utf8) else {
            throw KeychainFailure(status: status)
        }
        return text
    }

    func write(_ text: String, account: String) throws {
        delete(account)
        var q = query(account)
        q[kSecValueData] = Data(text.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainFailure(status: status) }
    }

    func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
