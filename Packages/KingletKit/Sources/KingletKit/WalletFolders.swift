import Foundation

/// Secret text by account name. The app's keeps it in the Keychain, on this device only and
/// not in backups; tests keep it in memory.
@MainActor
public protocol SecretStore {
    /// Nil when there is no such secret. Throws when there may be one that cannot be read now.
    func read(_ account: String) throws -> String?
    /// Throws when the secret was not stored.
    func write(_ text: String, account: String) throws
    func delete(_ account: String)
}

/// Opens, or creates, a wallet's database at a path. The app's may wrap the engine, e.g.
/// with a Debug broadcast fault.
public typealias WalletOpener = @MainActor (WalletDescriptors, URL) throws -> WalletSource

/// The wallets on the device, under `root` (Application Support in the app):
///
///     wallets.json                  the list: ids, names, the one open last
///     wallets/<id>/wallet.sqlite    BDK's database
///     wallets/<id>/pending-sends.json
///     wallets/<id>/notes.json
///
/// and each wallet's descriptors as the secret `descriptors.<id>`. Everything is excluded
/// from backups: a restored phone has no Keychain items, so it imports again and syncs.
@MainActor
public struct FolderWalletListStorage: WalletListStorage {
    public let root: URL
    let secrets: SecretStore
    let open: WalletOpener

    public init(root: URL, secrets: SecretStore, open: @escaping WalletOpener) {
        self.root = root
        self.secrets = secrets
        self.open = open
    }

    private var list: JSONFile<WalletListState> { JSONFile(url: root.appending(path: "wallets.json")) }

    public func loadState() -> WalletListState { list.read() ?? WalletListState() }

    public func saveState(_ state: WalletListState) {
        list.write(state)
    }

    public func storage(for id: String) -> WalletStorage {
        FolderWalletStorage(folder: root.appending(path: "wallets").appending(path: id),
                            account: "descriptors.\(id)", secrets: secrets, open: open)
    }
}

/// One wallet's folder and secret.
@MainActor
struct FolderWalletStorage: WalletStorage {
    let folder: URL
    let account: String
    let secrets: SecretStore
    let open: WalletOpener

    private var pending: JSONFile<[PendingSend]> { JSONFile(url: folder.appending(path: "pending-sends.json")) }
    private var notes: JSONFile<WalletNotes> { JSONFile(url: folder.appending(path: "notes.json")) }

    func loadDescriptors() throws -> String? { try secrets.read(account) }

    func saveDescriptors(_ text: String) throws { try secrets.write(text, account: account) }

    func openWallet(_ descriptors: WalletDescriptors) throws -> WalletSource {
        try Self.makeFolder(folder)
        return try open(descriptors, folder.appending(path: "wallet.sqlite"))
    }

    func forgetWallet() {
        secrets.delete(account)
        try? FileManager.default.removeItem(at: folder)
    }

    func loadPendingSends() -> [PendingSend] { pending.read() ?? [] }

    func savePendingSends(_ sends: [PendingSend]) { pending.write(sends.isEmpty ? nil : sends) }

    func loadNotes() -> WalletNotes { notes.read() ?? WalletNotes() }

    func saveNotes(_ notes: WalletNotes) { self.notes.write(notes.isEmpty ? nil : notes) }

    /// Creates the folder, excluded from backups with all it holds.
    static func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var folder = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }
}

/// A JSON file, excluded from backups.
struct JSONFile<Value: Codable> {
    let url: URL

    func read() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    /// nil removes the file.
    func write(_ value: Value?) {
        guard let value else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        var file = url
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? JSONEncoder().encode(value).write(to: file, options: .atomic)) != nil else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }
}
