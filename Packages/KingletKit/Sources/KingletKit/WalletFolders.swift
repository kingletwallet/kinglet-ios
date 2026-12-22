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
///     wallets/<id>/sends-all.json   txids of the sends of everything, for their speed up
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
        list.save(state)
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
    private var sendsAll: JSONFile<[String]> { JSONFile(url: folder.appending(path: "sends-all.json")) }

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

    func savePendingSends(_ sends: [PendingSend]) { pending.save(sends.isEmpty ? nil : sends) }

    func loadNotes() -> WalletNotes { notes.read() ?? WalletNotes() }

    func saveNotes(_ notes: WalletNotes) { self.notes.save(notes.isEmpty ? nil : notes) }

    func loadSendsAll() -> Set<String> { Set(sendsAll.read() ?? []) }

    func forgetDatabase() {
        for name in ["wallet.sqlite", "wallet.sqlite-wal", "wallet.sqlite-shm"] {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    func saveSendsAll(_ txids: Set<String>) { sendsAll.save(txids.isEmpty ? nil : txids.sorted()) }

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

    /// Nil when there is no file. A file that is there but cannot be read is set aside
    /// first, so the next write does not overwrite it without a trace: it may hold a send
    /// that went out.
    func read() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            let aside = url.appendingPathExtension("unreadable-\(Int(Date.now.timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: url, to: aside)
            DebugLog.log("\(url.lastPathComponent) unreadable, set aside: \(error)")
            return nil
        }
    }

    /// nil removes the file. Throws when the file could not be written.
    func write(_ value: Value?) throws {
        guard let value else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        var file = url
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    /// For the store's saves, which cannot do more than say so: the value stays in memory,
    /// and the next save tries again.
    func save(_ value: Value?) {
        do { try write(value) } catch { DebugLog.log("\(url.lastPathComponent) not saved: \(error)") }
    }
}
