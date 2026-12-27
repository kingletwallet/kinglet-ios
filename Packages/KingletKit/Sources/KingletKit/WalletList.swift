import Foundation
import Observation

/// One wallet in the list. The id names where it is stored and never changes; the name is
/// the user's.
public struct WalletEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    /// Left out of the list and of every sum on it. Shown again from Organize.
    public var hidden: Bool

    public init(id: String, name: String, hidden: Bool = false) {
        self.id = id
        self.name = name
        self.hidden = hidden
    }

    /// A file from before hiding (24 November 2026) has no "hidden".
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
    }
}

/// A heading the user puts among the wallets. The wallets under it, up to the next one,
/// are its own.
public struct WalletCategory: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// A category or a wallet, in the order the list keeps them.
public enum WalletListRow: Equatable, Identifiable, Sendable {
    case category(WalletCategory)
    case wallet(WalletEntry)

    public var id: String {
        switch self {
        case .category(let category): "category." + category.id
        case .wallet(let entry): "wallet." + entry.id
        }
    }
}

/// The wallets under one category, or above the first, as the list shows them.
public struct WalletSection: Equatable, Identifiable, Sendable {
    /// Nil for the wallets above the first category.
    public let category: WalletCategory?
    public let entries: [WalletEntry]

    public var id: String { category.map { "category." + $0.id } ?? "top" }
}

/// What is kept about the list itself: the wallets in the user's order, and the categories
/// among them. The app starts in the only wallet or on the list (`opening`), so which one
/// was open last is not kept. A file from before still has "lastOpened", which decoding
/// passes over.
public struct WalletListState: Codable, Equatable, Sendable {
    public var wallets: [WalletEntry] = []
    public var categories: [PlacedCategory] = []

    /// A category and how many wallets come before it.
    public struct PlacedCategory: Codable, Equatable, Sendable {
        public var category: WalletCategory
        public var position: Int

        public init(category: WalletCategory, position: Int) {
            self.category = category
            self.position = position
        }
    }

    public init(wallets: [WalletEntry] = [], categories: [PlacedCategory] = []) {
        self.wallets = wallets
        self.categories = categories
    }

    /// A file from before categories (24 November 2026) has none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        wallets = try container.decode([WalletEntry].self, forKey: .wallets)
        categories = try container.decodeIfPresent([PlacedCategory].self, forKey: .categories) ?? []
    }

    /// Wallets and categories as one list. A position past the end puts the category last.
    var rows: [WalletListRow] {
        var rows: [WalletListRow] = []
        for index in 0...wallets.count {
            for placed in categories where min(max(placed.position, 0), wallets.count) == index {
                rows.append(.category(placed.category))
            }
            if index < wallets.count { rows.append(.wallet(wallets[index])) }
        }
        return rows
    }

    init(rows: [WalletListRow]) {
        for row in rows {
            switch row {
            case .category(let category): categories.append(PlacedCategory(category: category, position: wallets.count))
            case .wallet(let entry): wallets.append(entry)
            }
        }
    }
}

/// Where the list and its wallets are kept. The app's keeps each wallet in a folder of its
/// own (`FolderWalletListStorage`); tests keep them in memory.
@MainActor
public protocol WalletListStorage {
    func loadState() -> WalletListState
    func saveState(_ state: WalletListState)
    /// Where the wallet with `id` is kept. Each wallet has its own descriptors, database,
    /// pending sends and notes.
    func storage(for id: String) -> WalletStorage
}

public enum AddWalletProblem: Error, Equatable, Sendable {
    /// The wallet, or one with the same coins, is in the list already. Two copies would each
    /// keep their own pending sends, and a coin one of them may have sent could be sent
    /// again from the other (db-33).
    case alreadyAdded(name: String)
    /// A listed wallet's keys cannot be read now (a locked Keychain), so the new wallet
    /// cannot be told apart from it. Try again once they can.
    case keysUnreadable(name: String)
    case couldNotOpen(String)
}

/// The user's wallets (db-33). Each is a `WalletStore` of its own, with its own pending
/// sends, so the guard against paying twice holds per wallet. That is why the list refuses
/// a wallet whose coins another one already watches.
@MainActor
@Observable
public final class WalletList {
    /// Categories and wallets in the user's order, as one list.
    public private(set) var rows: [WalletListRow]
    private var stores: [String: WalletStore] = [:]
    private let storage: WalletListStorage
    private let newID: () -> String

    public init(storage: WalletListStorage, newID: @escaping () -> String = { UUID().uuidString }) {
        self.storage = storage
        self.newID = newID
        rows = storage.loadState().rows
        for entry in entries {
            let store = WalletStore(storage: storage.storage(for: entry.id))
            // Listed, so imported once: no descriptors and no read error means they are gone.
            if store.descriptors == nil, store.keysProblem == nil { store.keysProblem = .missing }
            stores[entry.id] = store
        }
    }

    /// Every wallet, hidden ones too, in the user's order.
    public var entries: [WalletEntry] {
        rows.compactMap { if case .wallet(let entry) = $0 { entry } else { nil } }
    }

    /// The wallets the list shows, under their categories. A category with nothing shown is
    /// left out, and so are the wallets above the first category when none of them is shown.
    public var sections: [WalletSection] {
        var sections: [WalletSection] = []
        var category: WalletCategory?
        var shown: [WalletEntry] = []
        func close() {
            if !shown.isEmpty { sections.append(WalletSection(category: category, entries: shown)) }
            shown = []
        }
        for row in rows {
            switch row {
            case .category(let next):
                close()
                category = next
            case .wallet(let entry) where !entry.hidden:
                shown.append(entry)
            case .wallet:
                break
            }
        }
        close()
        return sections
    }

    /// There are wallets, and the list shows none of them.
    public var allHidden: Bool {
        !entries.isEmpty && entries.allSatisfy(\.hidden)
    }

    public func store(_ id: String) -> WalletStore? { stores[id] }

    /// Every wallet whose keys could not be read tries again.
    public func retryKeys() {
        for store in stores.values { store.retryKeys() }
    }

    /// The wallet to start in: the only one. With two or more the app starts on the list,
    /// where the total is, as a bank app starts on its accounts (db-d20).
    public var opening: WalletEntry? {
        entries.count == 1 ? entries.first : nil
    }

    /// Another wallet in the list that `address` belongs to, for Review to name it. Never the
    /// sending wallet itself, and never a hidden one (db-d47).
    public func wallet(receiving address: String, from senderID: String?) -> WalletEntry? {
        entries.first { $0.id != senderID && !$0.hidden && stores[$0.id]?.owns(address: address) == true }
    }

    /// The entry of a store in the list, for the screens that only know their store.
    public func entry(of store: WalletStore) -> WalletEntry? {
        entries.first { stores[$0.id] === store }
    }

    /// The watch-only wallet that `parsed` would become if added: the same coins without
    /// a key origin, where `parsed` has one. Import then shows its name.
    public func watchOnlyCopy(of parsed: WalletDescriptors) -> WalletEntry? {
        guard parsed.canSend, let addresses = try? parsed.firstAddresses() else { return nil }
        return entries.first { entry in
            guard let other = stores[entry.id]?.descriptors else { return false }
            return Self.isWatchOnlyCopy(other, of: parsed, addresses: addresses)
        }
    }

    /// `other` holds the same coins as `parsed` (`addresses` its first ones) without the key
    /// origin `parsed` has.
    private static func isWatchOnlyCopy(_ other: WalletDescriptors, of parsed: WalletDescriptors,
                                        addresses: Set<String>) -> Bool {
        guard !other.canSend, parsed.canSend, other.scriptType == parsed.scriptType,
              let theirs = try? other.firstAddresses() else { return false }
        return !theirs.isDisjoint(with: addresses)
    }

    /// Adds the wallet at the end of the list. Without a name it gets the next free one,
    /// "Wallet 2".
    @discardableResult
    public func add(_ parsed: WalletDescriptors, name: String = "") throws(AddWalletProblem) -> WalletEntry {
        let addresses: Set<String>
        do {
            addresses = try parsed.firstAddresses()
        } catch {
            throw .couldNotOpen("\(error)")
        }
        // Keys unreadable at launch may be readable by now, such as after the first unlock.
        retryKeys()
        for entry in entries {
            if stores[entry.id]?.keysProblem == .unreadable { throw .keysUnreadable(name: entry.name) }
            // Keys that are gone: that wallet can neither sync nor send, nothing to compare.
            guard let other = stores[entry.id]?.descriptors else { continue }
            // Checked by address rather than by text: the same key under another fingerprint
            // in its origin is a different text but the same coins.
            if let theirs = try? other.firstAddresses(), !theirs.isDisjoint(with: addresses) {
                // The watch-only copy of this wallet, now with its key origin: it becomes the
                // wallet that can send, with its notes, rather than a second copy. Import shows
                // its name (watchOnlyCopy), so a name given here is its new one.
                if Self.isWatchOnlyCopy(other, of: parsed, addresses: addresses), let store = stores[entry.id] {
                    try store.addOrigin(parsed)
                    rename(entry.id, to: name)
                    return entries.first { $0.id == entry.id } ?? entry
                }
                throw .alreadyAdded(name: entry.name)
            }
        }
        let entry = WalletEntry(id: newID(), name: UserNote.normalized(name) ?? nextName)
        let store = WalletStore(storage: storage.storage(for: entry.id))
        store.adopt(parsed)
        if store.descriptors == nil {
            let problem = store.openProblem ?? "the wallet did not open"
            store.remove()
            throw .couldNotOpen(problem)
        }
        stores[entry.id] = store
        rows.append(.wallet(entry))
        save()
        return entry
    }

    /// An empty name keeps the old one.
    public func rename(_ id: String, to name: String) {
        guard let new = UserNote.normalized(name) else { return }
        updateWallet(id) { $0.name = new }
    }

    public func setHidden(_ id: String, _ hidden: Bool) {
        updateWallet(id) { $0.hidden = hidden }
    }

    /// Forgets the wallet with its database, pending sends and notes.
    public func remove(_ id: String) {
        guard let index = rows.firstIndex(of: id) else { return }
        stores[id]?.remove()
        stores[id] = nil
        rows.remove(at: index)
        save()
    }

    /// A new category last in the list, so the wallets above it stay where they are.
    @discardableResult
    public func addCategory() -> WalletCategory {
        let category = WalletCategory(
            id: newID(),
            name: String(localized: "Category", bundle: .module, comment: "Name of a new category of wallets"))
        rows.append(.category(category))
        save()
        return category
    }

    /// An empty name keeps the old one.
    public func renameCategory(_ id: String, to name: String) {
        guard let new = UserNote.normalized(name) else { return }
        for (index, row) in rows.enumerated() {
            if case .category(var category) = row, category.id == id {
                category.name = new
                rows[index] = .category(category)
                save()
                return
            }
        }
    }

    /// Every wallet, hidden ones too, in groups as Organize shows them: first the wallets
    /// above any category, even when there are none, then each category with its wallets.
    public var groups: [WalletSection] {
        var groups = [WalletSection(category: nil, entries: [])]
        for row in rows {
            switch row {
            case .category(let category):
                groups.append(WalletSection(category: category, entries: []))
            case .wallet(let entry):
                let last = groups.removeLast()
                groups.append(WalletSection(category: last.category, entries: last.entries + [entry]))
            }
        }
        return groups
    }

    /// Puts the wallet at `index` in group `group` of `groups`, counted after it is taken out.
    public func moveWallet(_ id: String, toGroup group: Int, at index: Int) {
        var groups = groups.map { ($0.category, $0.entries) }
        guard groups.indices.contains(group),
              let from = groups.firstIndex(where: { $0.1.contains { $0.id == id } }),
              let at = groups[from].1.firstIndex(where: { $0.id == id }) else { return }
        let entry = groups[from].1.remove(at: at)
        groups[group].1.insert(entry, at: min(max(index, 0), groups[group].1.count))
        setGroups(groups)
    }

    /// Moves a category with its wallets past `offset` other categories, up when negative.
    /// The wallets above the first category stay first.
    public func moveCategory(_ id: String, by offset: Int) {
        var groups = groups.map { ($0.category, $0.entries) }
        guard let from = groups.firstIndex(where: { $0.0?.id == id }) else { return }
        let to = min(max(from + offset, 1), groups.count - 1)
        groups.insert(groups.remove(at: from), at: to)
        setGroups(groups)
    }

    private func setGroups(_ groups: [(WalletCategory?, [WalletEntry])]) {
        rows = groups.flatMap { category, entries in
            (category.map { [WalletListRow.category($0)] } ?? []) + entries.map { .wallet($0) }
        }
        save()
    }

    /// Only the heading goes. Its wallets join the category above, or the top of the list.
    public func removeCategory(_ id: String) {
        rows.removeAll { if case .category(let category) = $0 { category.id == id } else { false } }
        save()
    }

    private func updateWallet(_ id: String, _ change: (inout WalletEntry) -> Void) {
        guard let index = rows.firstIndex(of: id), case .wallet(var entry) = rows[index] else { return }
        change(&entry)
        rows[index] = .wallet(entry)
        save()
    }

    /// One after the other, in the list's order.
    public func syncAll(_ server: ServerConfig) async {
        for entry in entries {
            await stores[entry.id]?.sync(server)
        }
    }

    /// The wallets to sync after a send from `senderID` to `address`: every other wallet,
    /// the receiving one first, so a payment between two wallets shows as Moving on the list
    /// without a pull. Hidden wallets too, since Moving needs them. `owns` knows BDK's
    /// lookahead, 25 addresses past the last one revealed, and a sync looks no further than
    /// 20 past the last one used, so a payment a sync can find is found by address too. The
    /// rest sync as well, for anything else the send changed. The sender is left out, since
    /// its own send already updated it.
    public func syncOrder(afterSendFrom senderID: String?, to address: String) -> [String] {
        let receiving = receivingWallets(of: address, from: senderID)
        return receiving + entries.map(\.id).filter { $0 != senderID && !receiving.contains($0) }
    }

    /// The other wallets, hidden ones too, that `address` belongs to.
    func receivingWallets(of address: String, from senderID: String?) -> [String] {
        entries.filter { $0.id != senderID && stores[$0.id]?.owns(address: address) == true }.map(\.id)
    }

    /// Whether every wallet in `ids` has `txid` in its history.
    func allHave(_ txid: String, _ ids: [String]) -> Bool {
        ids.allSatisfy { id in stores[id]?.snapshot?.history.contains { $0.txid == txid } == true }
    }

    /// The waits before each sync of the receiving wallet after a send. The server takes a
    /// moment to index a new transaction by address: a sync right after the send found
    /// nothing (seen on the phone 26 Dec, 50 ms after the send).
    static let afterSendWaits: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]

    /// After a send the server took: the other wallets learn of it (see `syncOrder`). The
    /// receiving wallet syncs until it has `txid`, then the rest sync once.
    public func syncAfterSend(_ txid: String, from senderID: String?, to address: String, _ server: ServerConfig,
                              wait: (Duration) async -> Void = { try? await Task.sleep(for: $0) }) async {
        let receiving = receivingWallets(of: address, from: senderID)
        for delay in receiving.isEmpty ? [Self.afterSendWaits[2]] : Self.afterSendWaits {
            await wait(delay)
            for id in receiving { await stores[id]?.sync(server) }
            if allHave(txid, receiving) { break }
        }
        for id in syncOrder(afterSendFrom: senderID, to: address) where !receiving.contains(id) {
            await stores[id]?.sync(server)
        }
    }

    /// Pull to refresh on the list: the system's spinner stays until every wallet is done.
    public func refreshAll(_ server: ServerConfig) async {
        for entry in entries {
            await stores[entry.id]?.refresh(server)
        }
    }

    public struct Total: Equatable, Sendable {
        /// All the wallets with a known balance together, split as a wallet's own page
        /// shows it: spendable as the number, the rest beside it (db-d32).
        public let balance: Balance
        /// Wallets not yet synced, whose balance is not in the sum.
        public let unknown: Int
    }

    /// The wallets the list shows. Hidden ones count nowhere, so the sum matches the rows.
    public var total: Total {
        total(of: entries.filter { !$0.hidden })
    }

    public func total(of entries: [WalletEntry]) -> Total {
        var sum = Balance()
        var unknown = 0
        for entry in entries {
            if let snapshot = stores[entry.id]?.snapshot, snapshot.syncedHeight != nil {
                let balance = snapshot.balance
                sum.spendable += balance.spendable
                sum.unconfirmed += balance.unconfirmed
                sum.lockedCoinbase += balance.lockedCoinbase
            } else {
                unknown += 1
            }
        }
        return Total(balance: sum, unknown: unknown)
    }

    /// Why balances on the list may be out of date: the problem of the first wallet whose
    /// last sync failed, and the oldest time a failed one was last updated.
    public struct Stale: Equatable, Sendable {
        public let problem: ConnectionProblem
        /// Nil when a wallet that failed has not been updated since the app started.
        public let since: Date?
    }

    /// Nil while every wallet's last sync, if any, went through.
    public var stale: Stale? {
        let failed = entries.compactMap { stores[$0.id] }.filter { $0.syncProblem != nil }
        guard let problem = failed.first?.syncProblem else { return nil }
        let times = failed.map(\.syncedAt)
        return Stale(problem: problem, since: times.contains(nil) ? nil : times.compactMap { $0 }.min())
    }

    /// "Wallet n" with the smallest n not in use: the name a wallet added now gets unless
    /// the user gives one, and the placeholder in the name field.
    public var nextName: String {
        let names = Set(entries.map(\.name))
        var n = 1
        while names.contains(Self.name(n)) { n += 1 }
        return Self.name(n)
    }

    /// In the phone's language when the wallet is added; the name is the user's from then on.
    private static func name(_ n: Int) -> String {
        String(localized: "Wallet \(n)", bundle: .module, comment: "Name of a new wallet the user did not name")
    }

    private func save() {
        storage.saveState(WalletListState(rows: rows))
    }
}

private extension [WalletListRow] {
    /// The row of the wallet with `id`.
    func firstIndex(of id: String) -> Int? {
        firstIndex { if case .wallet(let entry) = $0 { entry.id == id } else { false } }
    }
}

extension WalletDescriptors {
    /// The first receive and the first change address. Two wallets that share either watch
    /// the same coins.
    func firstAddresses() throws -> Set<String> {
        let engine = try WalletEngine.inMemory(self)
        return [engine.receiveAddress(index: 0), engine.changeAddress(index: 0)]
    }
}
