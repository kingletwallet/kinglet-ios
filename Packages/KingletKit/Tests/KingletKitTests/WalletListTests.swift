import Foundation
import Testing
@testable import KingletKit

/// Several wallets (db-33): the list, and its refusal of a wallet whose coins another one
/// watches.
@MainActor
struct WalletListTests {
    static let walletA = WalletStoreTests.walletA
    /// Wallet A's key under another fingerprint: another text, the same coins.
    static let walletAElsewhere = WalletStoreTests.walletB
    /// Wallet A's key as Taproot: other addresses, other coins.
    static let walletC = "tr([73c5da0a/86h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)"
    /// Wallet A's key as nested SegWit: a third set of coins.
    static let walletD = "sh(wpkh([73c5da0a/49h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*))"

    static func parsed(_ text: String) throws -> WalletDescriptors { try DescriptorImport.parse(text) }

    /// A list in memory whose wallets open on `engine`, and ids 1, 2, 3...
    static func list(_ storage: MemoryListStorage = MemoryListStorage()) throws -> (WalletList, MemoryListStorage) {
        var n = 0
        let list = WalletList(storage: storage, newID: { n += 1; return "id\(n)" })
        return (list, storage)
    }

    @Test func addedWalletsAreNamedInTurnAndAddedLast() throws {
        let (list, storage) = try Self.list()
        let first = try list.add(Self.parsed(Self.walletA))
        let second = try list.add(Self.parsed(Self.walletC))
        #expect(list.entries.map(\.name) == ["Wallet 1", "Wallet 2"])
        #expect(list.entries.last == second)
        #expect(storage.state == WalletListState(wallets: [first, second]))
        #expect(list.store(first.id)?.descriptors == (try Self.parsed(Self.walletA)))
    }

    @Test func aGivenNameIsKept() throws {
        let (list, _) = try Self.list()
        #expect(list.nextName == "Wallet 1")
        #expect(try list.add(Self.parsed(Self.walletA), name: " Savings\n").name == "Savings")
        #expect(list.nextName == "Wallet 1")
        #expect(try list.add(Self.parsed(Self.walletC), name: "  ").name == "Wallet 1")
    }

    @Test func theSameWalletIsRefused() throws {
        let (list, _) = try Self.list()
        try list.add(Self.parsed(Self.walletA))
        #expect(throws: AddWalletProblem.alreadyAdded(name: "Wallet 1")) {
            try list.add(Self.parsed(Self.walletA))
        }
        #expect(list.entries.count == 1)
    }

    /// A wallet imported watch-only (no key origin) and then again with its origin becomes
    /// the wallet it is: it can send now, and keeps its name and notes. Not a second copy.
    @Test func aWatchOnlyWalletImportedWithItsOriginIsUpgraded() throws {
        let watchOnly = "wpkh(\(DescriptorImportTests.xpub)/<0;1>/*)"
        let storage = MemoryListStorage()
        storage.sources[try Self.parsed(watchOnly).external] = storage.sources[try Self.parsed(Self.walletA).external]
        let (list, _) = try Self.list(storage)
        let first = try list.add(Self.parsed(watchOnly), name: "Lightning")
        let store = try #require(list.store(first.id))
        #expect(store.descriptors?.canSend == false)
        store.setNote("Channel", forTransaction: String(repeating: "a", count: 64))
        let again = try list.add(Self.parsed(Self.walletA))
        #expect(again == first)
        #expect(list.entries == [first])
        #expect(store.descriptors == (try Self.parsed(Self.walletA)))
        #expect(store.descriptors?.canSend == true)
        #expect(store.note(forTransaction: String(repeating: "a", count: 64)) == "Channel")
        #expect(storage.wallets[first.id]?.databaseForgotten == 1)
    }

    /// Import shows the watch-only copy's name, not "Wallet 2", and a name typed there is
    /// the wallet's new name; an empty one keeps the old (27 Dec).
    @Test func anUpgradeShowsAndTakesTheName() throws {
        let watchOnly = "wpkh(\(DescriptorImportTests.xpub)/<0;1>/*)"
        let storage = MemoryListStorage()
        storage.sources[try Self.parsed(watchOnly).external] = storage.sources[try Self.parsed(Self.walletA).external]
        let (list, _) = try Self.list(storage)
        #expect(list.watchOnlyCopy(of: try Self.parsed(Self.walletA)) == nil)
        let first = try list.add(Self.parsed(watchOnly), name: "Lightning")
        #expect(list.watchOnlyCopy(of: try Self.parsed(Self.walletA)) == first)
        #expect(list.watchOnlyCopy(of: try Self.parsed(watchOnly)) == nil)
        #expect(list.watchOnlyCopy(of: try Self.parsed(Self.walletC)) == nil)
        let again = try list.add(Self.parsed(Self.walletA), name: " Lightning node ")
        #expect(again.id == first.id)
        #expect(again.name == "Lightning node")
        #expect(list.entries.map(\.name) == ["Lightning node"])
        #expect(list.watchOnlyCopy(of: try Self.parsed(Self.walletA)) == nil)
    }

    @Test func anUpgradeWithoutANameKeepsTheOld() throws {
        let watchOnly = "wpkh(\(DescriptorImportTests.xpub)/<0;1>/*)"
        let storage = MemoryListStorage()
        storage.sources[try Self.parsed(watchOnly).external] = storage.sources[try Self.parsed(Self.walletA).external]
        let (list, _) = try Self.list(storage)
        try list.add(Self.parsed(watchOnly), name: "Lightning")
        #expect(try list.add(Self.parsed(Self.walletA), name: "  ").name == "Lightning")
    }

    /// When the wallet with its origin does not open, it stays the watch-only wallet it
    /// was, on screen and in the Keychain: never a wallet with nothing to show, nor one that
    /// opens as the other at the next launch (review 26 Dec, 1).
    @Test func anUpgradeThatDoesNotOpenKeepsTheWatchOnlyWallet() throws {
        let watchOnly = "wpkh(\(DescriptorImportTests.xpub)/<0;1>/*)"
        let storage = MemoryListStorage()
        storage.sources[try Self.parsed(watchOnly).external] = storage.sources[try Self.parsed(Self.walletA).external]
        let (list, _) = try Self.list(storage)
        let first = try list.add(Self.parsed(watchOnly), name: "Lightning")
        let store = try #require(list.store(first.id))
        let walletStorage = try #require(storage.wallets[first.id])
        walletStorage.sources[try Self.parsed(Self.walletA).external] = nil
        #expect(throws: AddWalletProblem.self) { try list.add(Self.parsed(Self.walletA)) }
        #expect(store.descriptors == (try Self.parsed(watchOnly)))
        #expect(store.snapshot != nil)
        #expect(store.nextReceiveAddress() != nil)
        #expect(list.entries == [first])
        let restarted = WalletStore(storage: walletStorage)
        #expect(restarted.descriptors == (try Self.parsed(watchOnly)))
    }

    /// The other way round stays refused: a wallet that can send does not become watch-only.
    @Test func aWalletWithOriginIsNotReplacedByItsWatchOnlyImport() throws {
        let watchOnly = "wpkh(\(DescriptorImportTests.xpub)/<0;1>/*)"
        let storage = MemoryListStorage()
        storage.sources[try Self.parsed(watchOnly).external] = storage.sources[try Self.parsed(Self.walletA).external]
        let (list, _) = try Self.list(storage)
        try list.add(Self.parsed(Self.walletA))
        #expect(throws: AddWalletProblem.alreadyAdded(name: "Wallet 1")) {
            try list.add(Self.parsed(watchOnly))
        }
    }

    /// The text differs, the coins do not: two lists of pending sends for one set of coins
    /// would let a coin be sent twice.
    @Test func theSameKeyUnderAnotherFingerprintIsRefused() throws {
        let (list, _) = try Self.list()
        try list.add(Self.parsed(Self.walletA))
        #expect(throws: AddWalletProblem.alreadyAdded(name: "Wallet 1")) {
            try list.add(Self.parsed(Self.walletAElsewhere))
        }
    }

    @Test func aWalletThatSharesOnlyItsChangeIsRefused() throws {
        let (list, _) = try Self.list()
        let xpub = DescriptorImportTests.xpub
        try list.add(Self.parsed("wpkh([73c5da0a/84h/0h/0h]\(xpub)/0/*)\nwpkh([73c5da0a/84h/0h/0h]\(xpub)/1/*)"))
        let sharesChange = WalletDescriptors(
            external: "wpkh([73c5da0a/84h/0h/0h]\(xpub)/2/*)", internal: try Self.parsed(Self.walletA).internal,
            scriptType: .wpkh, fingerprint: "73c5da0a")
        #expect(throws: AddWalletProblem.alreadyAdded(name: "Wallet 1")) {
            try list.add(sharesChange)
        }
    }

    @Test func aWalletThatDoesNotOpenIsNotAdded() throws {
        let (list, storage) = try Self.list()
        storage.failingOpen = true
        #expect(throws: AddWalletProblem.self) { try list.add(Self.parsed(Self.walletA)) }
        #expect(list.entries.isEmpty)
        #expect(storage.wallets["id1"]?.text == nil)
        #expect(storage.state == WalletListState())
    }

    @Test func removingForgetsTheWallet() throws {
        let (list, storage) = try Self.list()
        let first = try list.add(Self.parsed(Self.walletA))
        let second = try list.add(Self.parsed(Self.walletC))
        list.remove(second.id)
        #expect(storage.wallets[second.id]?.text == nil)
        #expect(list.store(second.id) == nil)
        #expect(list.entries == [first])
        #expect(storage.state == WalletListState(wallets: [first]))
        // Its coins may be added again, under the name that is free.
        list.remove(first.id)
        #expect(try list.add(Self.parsed(Self.walletA)).name == "Wallet 1")
    }

    @Test func renaming() throws {
        let (list, storage) = try Self.list()
        let entry = try list.add(Self.parsed(Self.walletA))
        list.rename(entry.id, to: "  Savings \n")
        #expect(list.entries.first?.name == "Savings")
        list.rename(entry.id, to: "   ")
        #expect(list.entries.first?.name == "Savings")
        #expect(storage.state.wallets.first?.name == "Savings")
    }

    @Test func onlyTheOnlyWalletOpensOnLaunch() throws {
        let (list, _) = try Self.list()
        #expect(list.opening == nil)
        let first = try list.add(Self.parsed(Self.walletA))
        #expect(list.opening == first)
        let second = try list.add(Self.parsed(Self.walletC))
        #expect(list.opening == nil)
        list.remove(first.id)
        #expect(list.opening == second)
    }

    /// A file from before the app stopped opening the wallet used last (28 October 2026).
    @Test func aStateWithLastOpenedStillReads() throws {
        let json = #"{"wallets": [{"id": "a", "name": "Wallet 1"}], "lastOpened": "a"}"#
        let state = try JSONDecoder().decode(WalletListState.self, from: Data(json.utf8))
        #expect(state == WalletListState(wallets: [WalletEntry(id: "a", name: "Wallet 1")]))
    }

    /// Each wallet comes back with its own pending sends, so the guard holds per wallet.
    @Test func aReloadedListKeepsEachWalletsPendingSends() async throws {
        let (list, storage) = try Self.list()
        let a = try list.add(Self.parsed(Self.walletA))
        let c = try list.add(Self.parsed(Self.walletC))
        let engine = try PSBTDraftTests.fundedEngine()
        let coin = try #require(engine.coins().first { !$0.isCoinbase })
        let ready = try WalletStoreTests.send(engine, spending: WalletStoreTests.outpoint(coin))
        storage.sources[try Self.parsed(Self.walletA).external]?.broadcastAnswer = .failure(.outcomeUnknown("timeout"))
        _ = try? await list.store(a.id)?.broadcast(ready, server: WalletStoreTests.server)

        let (again, _) = try Self.list(storage)
        #expect(again.entries == [a, c])
        #expect(again.store(a.id)?.pendingSends.map(\.txid) == [ready.txid])
        #expect(again.store(c.id)?.pendingSends.isEmpty == true)
    }

    @Test func totalCountsSyncedWalletsAndNamesTheOthers() async throws {
        let (list, storage) = try Self.list()
        let a = try list.add(Self.parsed(Self.walletA))
        try list.add(Self.parsed(Self.walletC))
        #expect(list.total == WalletList.Total(balance: Balance(), unknown: 2))
        let source = try #require(storage.sources[try Self.parsed(Self.walletA).external])
        let local = source.engine.snapshot()
        let answer = WalletSnapshot(coins: local.coins, history: local.history, syncedHeight: 1_000)
        source.syncAnswer = .success(answer)
        await list.store(a.id)?.sync(WalletStoreTests.server)
        #expect(answer.balance.total > 0)
        #expect(list.total == WalletList.Total(balance: answer.balance, unknown: 1))
    }

    /// The total keeps each wallet's split, so the list shows what can be spent, as a
    /// wallet's own page does, with unconfirmed and locked coins beside it (db-d32).
    @Test func totalAddsTheSplitOfEachWallet() async throws {
        let (list, storage) = try Self.list()
        let a = try list.add(Self.parsed(Self.walletA))
        let c = try list.add(Self.parsed(Self.walletC))
        func coin(_ value: UInt64, coinbase: Bool = false, height: UInt32? = nil, vout: UInt32) -> Coin {
            Coin(txid: String(repeating: "ab", count: 32), vout: vout, value: value, isCoinbase: coinbase,
                 confirmationHeight: height, isChange: false, time: nil)
        }
        let answers = [
            (a, Self.walletA, [coin(100, height: 5, vout: 0), coin(20, vout: 1)]),
            (c, Self.walletC, [coin(1_000, height: 6, vout: 0), coin(7, coinbase: true, height: 999_000, vout: 1)]),
        ]
        for (entry, wallet, coins) in answers {
            let source = try #require(storage.sources[try Self.parsed(wallet).external])
            source.syncAnswer = .success(WalletSnapshot(coins: coins, history: [], syncedHeight: 1_000_000))
            await list.store(entry.id)?.sync(WalletStoreTests.server)
        }
        #expect(list.total == WalletList.Total(balance: Balance(spendable: 1_100, unconfirmed: 20, lockedCoinbase: 7),
                                               unknown: 0))
    }

    @Test func theEntryOfAStore() throws {
        let (list, _) = try Self.list()
        let a = try list.add(Self.parsed(Self.walletA))
        let c = try list.add(Self.parsed(Self.walletC))
        #expect(list.entry(of: try #require(list.store(c.id))) == c)
        #expect(list.entry(of: try #require(list.store(a.id))) == a)
        #expect(list.entry(of: WalletStore(storage: MemoryStorage())) == nil)
    }

    @Test func aFailedSyncMarksTheListStaleUntilASyncGoesThrough() async throws {
        let (list, storage) = try Self.list()
        let a = try list.add(Self.parsed(Self.walletA))
        let c = try list.add(Self.parsed(Self.walletC))
        #expect(list.stale == nil)
        await list.syncAll(WalletStoreTests.server)
        #expect(list.stale == nil)
        let updated = try #require(list.store(a.id)?.syncedAt)

        let sourceA = try #require(storage.sources[try Self.parsed(Self.walletA).external])
        sourceA.syncAnswer = .failure(.torUnavailable("no Tor"))
        await list.syncAll(WalletStoreTests.server)
        #expect(list.stale == WalletList.Stale(problem: .torUnavailable("no Tor"), since: updated))
        #expect(list.store(c.id)?.syncProblem == nil)

        sourceA.syncAnswer = nil
        await list.store(a.id)?.sync(WalletStoreTests.server)
        #expect(list.stale == nil)
    }

    @Test func aWalletNeverUpdatedThisSessionHasNoTime() async throws {
        let (list, storage) = try Self.list()
        let a = try list.add(Self.parsed(Self.walletA))
        let source = try #require(storage.sources[try Self.parsed(Self.walletA).external])
        source.syncAnswer = .failure(.torUnavailable("no Tor"))
        await list.store(a.id)?.sync(WalletStoreTests.server)
        #expect(list.stale == WalletList.Stale(problem: .torUnavailable("no Tor"), since: nil))
    }

    @Test func syncAllSyncsEveryWallet() async throws {
        let (list, _) = try Self.list()
        let a = try list.add(Self.parsed(Self.walletA))
        let c = try list.add(Self.parsed(Self.walletC))
        await list.syncAll(WalletStoreTests.server)
        #expect(list.store(a.id)?.syncedAt != nil)
        #expect(list.store(c.id)?.syncedAt != nil)
    }
}

/// Categories and hidden wallets, set on Organize (24 November 2026).
@MainActor
struct WalletCategoryTests {
    /// Wallets 1, 2 and 3 with ids id1, id2, id3; the next id is id4.
    static func three(_ storage: MemoryListStorage = MemoryListStorage())
        throws -> (WalletList, MemoryListStorage, [WalletEntry]) {
        let (list, storage) = try WalletListTests.list(storage)
        let entries = try [WalletListTests.walletA, WalletListTests.walletC, WalletListTests.walletD].map {
            try list.add(WalletListTests.parsed($0))
        }
        return (list, storage, entries)
    }

    static func names(_ list: WalletList) -> [String] {
        list.rows.map {
            switch $0 {
            case .category(let category): "# " + category.name
            case .wallet(let entry): entry.name
            }
        }
    }

    @Test func aListWithoutCategoriesIsOneSectionWithoutHeading() throws {
        let (list, _, entries) = try Self.three()
        #expect(list.sections == [WalletSection(category: nil, entries: entries)])
    }

    @Test func aNewCategoryGoesLastAndTakesTheWalletsMovedInto() throws {
        let (list, storage, entries) = try Self.three()
        let category = list.addCategory()
        #expect(category == WalletCategory(id: "id4", name: "Category"))
        #expect(Self.names(list) == ["Wallet 1", "Wallet 2", "Wallet 3", "# Category"])
        list.moveWallet(entries[1].id, toGroup: 1, at: 0)
        list.moveWallet(entries[2].id, toGroup: 1, at: 1)
        #expect(Self.names(list) == ["Wallet 1", "# Category", "Wallet 2", "Wallet 3"])
        #expect(storage.state.categories == [.init(category: category, position: 1)])
    }

    @Test func theOrderAndCategoriesComeBackAfterARestart() throws {
        let (list, storage, entries) = try Self.three()
        let category = list.addCategory()
        list.moveWallet(entries[1].id, toGroup: 0, at: 0)
        list.moveWallet(entries[2].id, toGroup: 1, at: 0)
        list.setHidden("id3", true)
        let (again, _) = try WalletListTests.list(storage)
        #expect(again.rows == list.rows)
        #expect(again.entries.map(\.id) == ["id2", "id1", "id3"])
        #expect(again.rows[2] == .category(category))
        #expect(again.entries.last?.hidden == true)
    }

    /// Positions are counted in wallets, so several categories in a row keep their order,
    /// also last in the list.
    @Test func emptyCategoriesKeepTheirOrder() throws {
        let (list, storage, _) = try Self.three()
        list.addCategory()
        list.addCategory()
        #expect(try WalletListTests.list(storage).0.rows.suffix(2).map(\.id) == ["category.id4", "category.id5"])
        list.moveCategory("id5", by: -1)
        #expect(list.rows.suffix(2).map(\.id) == ["category.id5", "category.id4"])
        #expect(try WalletListTests.list(storage).0.rows == list.rows)
    }

    @Test func hiddenWalletsLeaveTheListAndEverySum() async throws {
        let (list, storage, entries) = try Self.three()
        for text in [WalletListTests.walletA, WalletListTests.walletC, WalletListTests.walletD] {
            let source = try #require(storage.sources[try WalletListTests.parsed(text).external])
            let local = source.engine.snapshot()
            source.syncAnswer = .success(WalletSnapshot(coins: local.coins, history: local.history, syncedHeight: 1_000))
        }
        await list.syncAll(WalletStoreTests.server)
        let one = list.total(of: [entries[0]])
        #expect(one.unknown == 0 && one.balance.total > 0)
        #expect(list.total.balance.total == 3 * one.balance.total)
        let category = list.addCategory()
        list.moveWallet(entries[2].id, toGroup: 1, at: 0)
        list.setHidden(entries[1].id, true)
        #expect(list.sections.map(\.category) == [nil, category])
        #expect(list.sections.first?.entries.map(\.id) == [entries[0].id])
        list.setHidden(entries[2].id, true)
        #expect(list.sections.map(\.category) == [nil])
        #expect(list.total == one)

        // Wallet 2 is above the category, and the category has nothing shown.
        list.setHidden(entries[1].id, false)
        #expect(list.sections == [WalletSection(category: nil, entries: [entries[0], entries[1]])])
        #expect(!list.allHidden)
        list.setHidden(entries[0].id, true)
        list.setHidden(entries[1].id, true)
        #expect(list.allHidden)
        #expect(list.sections.isEmpty)
        let none = list.total
        #expect(none.balance.total == 0 && none.unknown == 0)
        #expect(storage.state.wallets.allSatisfy { $0.hidden })
    }

    @Test func aHiddenWalletStillSyncs() async throws {
        let (list, _, entries) = try Self.three()
        list.setHidden(entries[0].id, true)
        await list.syncAll(WalletStoreTests.server)
        #expect(list.store(entries[0].id)?.syncedAt != nil)
    }

    @Test func removingACategoryKeepsItsWallets() throws {
        let (list, _, entries) = try Self.three()
        let category = list.addCategory()
        list.moveWallet(entries[1].id, toGroup: 1, at: 0)
        list.moveWallet(entries[2].id, toGroup: 1, at: 1)
        list.removeCategory(category.id)
        #expect(list.entries == entries)
        #expect(list.rows.count == 3)
    }

    @Test func anEmptyCategoryNameKeepsTheOldOne() throws {
        let (list, _, _) = try Self.three()
        let category = list.addCategory()
        list.renameCategory(category.id, to: "  ")
        #expect(list.rows.last == .category(category))
    }

    @Test func renamingAndRemovingAWalletKeepTheCategories() throws {
        let (list, _, entries) = try Self.three()
        list.addCategory()
        list.moveWallet(entries[1].id, toGroup: 1, at: 0)
        list.moveWallet(entries[2].id, toGroup: 1, at: 1)
        list.rename(entries[1].id, to: "Mining")
        list.remove(entries[0].id)
        #expect(Self.names(list) == ["# Category", "Mining", "Wallet 3"])
    }

    /// A file from before categories and hiding.
    @Test func aStateFromBeforeReads() throws {
        let json = #"{"wallets": [{"id": "a", "name": "Savings"}, {"id": "b", "name": "Mining"}]}"#
        let state = try JSONDecoder().decode(WalletListState.self, from: Data(json.utf8))
        #expect(state == WalletListState(wallets: [WalletEntry(id: "a", name: "Savings"), WalletEntry(id: "b", name: "Mining")]))
        #expect(state.rows.count == 2)
    }

    /// A position no list could have written still puts the category somewhere.
    @Test func aPositionOutOfRangeIsClamped() {
        let category = WalletCategory(id: "c", name: "Odd")
        let state = WalletListState(wallets: [WalletEntry(id: "a", name: "A")],
                                    categories: [.init(category: category, position: 7),
                                                 .init(category: WalletCategory(id: "d", name: "Neg"), position: -2)])
        #expect(state.rows.map(\.id) == ["category.d", "wallet.a", "category.c"])
    }

    /// Organize as sections: the top group comes first even when empty, hidden wallets too.
    @Test func groupsHoldEveryWalletUnderItsCategory() throws {
        let (list, _, entries) = try Self.three()
        #expect(list.groups == [WalletSection(category: nil, entries: entries)])
        let savings = list.addCategory()
        list.setHidden(entries[2].id, true)
        list.moveWallet(entries[2].id, toGroup: 1, at: 0)
        list.moveWallet(entries[0].id, toGroup: 1, at: 0)
        #expect(list.groups.map(\.category) == [nil, savings])
        #expect(list.groups.map { $0.entries.map(\.id) } == [[entries[1].id], [entries[0].id, entries[2].id]])
        list.moveWallet(entries[1].id, toGroup: 1, at: 1)
        #expect(list.groups.map { $0.entries.map(\.id) } == [[], [entries[0].id, entries[1].id, entries[2].id]])
        #expect(Self.names(list) == ["# Category", "Wallet 1", "Wallet 2", "Wallet 3"])
    }

    /// Within its own group the index counts the others, as a table's move reports it.
    @Test func aWalletMovesWithinItsGroupAndBackToTheTop() throws {
        let (list, storage, entries) = try Self.three()
        list.moveWallet(entries[0].id, toGroup: 0, at: 2)
        #expect(list.entries.map(\.id) == [entries[1].id, entries[2].id, entries[0].id])
        list.addCategory()
        list.moveWallet(entries[1].id, toGroup: 1, at: 0)
        list.moveWallet(entries[1].id, toGroup: 0, at: 1)
        #expect(Self.names(list) == ["Wallet 3", "Wallet 2", "Wallet 1", "# Category"])
        #expect(try WalletListTests.list(storage).0.rows == list.rows)
        // An index past the end puts it last; a group that does not exist changes nothing.
        list.moveWallet(entries[2].id, toGroup: 1, at: 9)
        list.moveWallet(entries[0].id, toGroup: 5, at: 0)
        #expect(Self.names(list) == ["Wallet 2", "Wallet 1", "# Category", "Wallet 3"])
    }

    @Test func aCategoryMovesWithItsWalletsAndNeverAboveTheTop() throws {
        let (list, _, entries) = try Self.three()
        let a = list.addCategory()
        list.renameCategory(a.id, to: "A")
        let b = list.addCategory()
        list.renameCategory(b.id, to: "B")
        list.moveWallet(entries[1].id, toGroup: 1, at: 0)
        list.moveWallet(entries[2].id, toGroup: 2, at: 0)
        #expect(Self.names(list) == ["Wallet 1", "# A", "Wallet 2", "# B", "Wallet 3"])
        list.moveCategory(b.id, by: -1)
        #expect(Self.names(list) == ["Wallet 1", "# B", "Wallet 3", "# A", "Wallet 2"])
        list.moveCategory(b.id, by: -1)
        #expect(Self.names(list) == ["Wallet 1", "# B", "Wallet 3", "# A", "Wallet 2"])
        list.moveCategory(b.id, by: 5)
        #expect(Self.names(list) == ["Wallet 1", "# A", "Wallet 2", "# B", "Wallet 3"])
    }
}

/// The folders on disk.
@MainActor
struct FolderWalletListStorageTests {
    let root: URL
    let secrets = MemorySecrets()
    let sources: [String: FakeSource]

    init() throws {
        root = URL.temporaryDirectory.appending(path: "wallets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let engine = try PSBTDraftTests.fundedEngine()
        sources = [
            try WalletListTests.parsed(WalletListTests.walletA).external: FakeSource(engine),
            try WalletListTests.parsed(WalletListTests.walletC).external: FakeSource(engine),
        ]
    }

    var storage: FolderWalletListStorage {
        let sources = sources
        return FolderWalletListStorage(root: root, secrets: secrets) { descriptors, _ in
            guard let source = sources[descriptors.external] else { throw MemoryStorage.NoSuchWallet() }
            return source
        }
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: path).path(percentEncoded: false))
    }

    /// Three wallets on fake sources over real engines, so `owns` knows their addresses:
    /// Savings sends, Daily may receive, Other is the third.
    func threeForASend() throws -> (list: WalletList, log: SyncLog, savings: WalletEntry, daily: WalletEntry,
                                    other: WalletEntry, toDaily: String, dailySource: FakeSource) {
        let log = SyncLog()
        var made: [String: FakeSource] = [:]
        let names = [try WalletListTests.parsed(WalletListTests.walletA).external: "Savings",
                     try WalletListTests.parsed(WalletListTests.walletC).external: "Daily",
                     try WalletListTests.parsed(WalletListTests.walletD).external: "Other"]
        let real = FolderWalletListStorage(root: root, secrets: secrets) { descriptors, url in
            let source = FakeSource(try WalletEngine.open(descriptors, at: url))
            source.name = names[descriptors.external] ?? "?"
            source.syncLog = log
            made[descriptors.external] = source
            return source
        }
        var n = 0
        let list = WalletList(storage: real, newID: { n += 1; return "id\(n)" })
        let savings = try list.add(WalletListTests.parsed(WalletListTests.walletA), name: "Savings")
        let daily = try list.add(WalletListTests.parsed(WalletListTests.walletC), name: "Daily")
        let other = try list.add(WalletListTests.parsed(WalletListTests.walletD), name: "Other")
        let toDaily = try #require(list.store(daily.id)?.nextReceiveAddress())
        let dailySource = try #require(made[try WalletListTests.parsed(WalletListTests.walletC).external])
        return (list, log, savings, daily, other, toDaily, dailySource)
    }

    static func seen(_ txid: String?) -> WalletSnapshot {
        let history = txid.map { [HistoryEntry(txid: $0, received: 1_000, sent: 0, confirmationHeight: nil, time: nil)] } ?? []
        return WalletSnapshot(coins: [], history: history, syncedHeight: 100)
    }

    /// The server has not indexed a new send at once (seen on the phone 26 Dec): the receiving
    /// wallet syncs again until it has the payment, then the others sync once.
    @Test func theReceivingWalletSyncsUntilItHasThePayment() async throws {
        let f = try threeForASend()
        f.dailySource.syncQueue = [Self.seen(nil), Self.seen(nil), Self.seen("move")]
        var waits: [Duration] = []
        await f.list.syncAfterSend("move", from: f.savings.id, to: f.toDaily, WalletStoreTests.server) { waits.append($0) }
        #expect(waits == [.seconds(1), .seconds(2), .seconds(4)])
        #expect(f.log.names == ["Daily", "Daily", "Daily", "Other"])
        #expect(f.list.store(f.daily.id)?.snapshot?.history.map(\.txid) == ["move"])
    }

    /// A payment that never shows: the waits run out, about half a minute, and the others
    /// still sync.
    @Test func theRetriesEnd() async throws {
        let f = try threeForASend()
        f.dailySource.syncAnswer = .success(Self.seen(nil))
        var waits: [Duration] = []
        await f.list.syncAfterSend("move", from: f.savings.id, to: f.toDaily, WalletStoreTests.server) { waits.append($0) }
        #expect(waits == WalletList.afterSendWaits)
        #expect(f.log.names == Array(repeating: "Daily", count: WalletList.afterSendWaits.count) + ["Other"])
    }

    /// Paid outside Kinglet, or to an address past the lookahead: one wait, then every other
    /// wallet syncs once. The sender never does, its send already updated it.
    @Test func aPaymentToNoKnownWalletSyncsTheOthersOnce() async throws {
        let f = try threeForASend()
        var waits: [Duration] = []
        await f.list.syncAfterSend("out", from: f.savings.id, to: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4",
                                   WalletStoreTests.server) { waits.append($0) }
        #expect(waits == [.seconds(4)])
        #expect(f.log.names == ["Daily", "Other"])
    }

    /// With real databases: the watch-only wallet's database is made again for the
    /// descriptors with origin, and the upgrade outlives a restart.
    @Test func aWatchOnlyUpgradeOpensANewDatabase() throws {
        let real = FolderWalletListStorage(root: root, secrets: secrets) { descriptors, url in
            try WalletEngine.open(descriptors, at: url)
        }
        let list = WalletList(storage: real, newID: { "id1" })
        let entry = try list.add(WalletListTests.parsed("wpkh(\(DescriptorImportTests.xpub)/<0;1>/*)"))
        #expect(exists("wallets/id1/wallet.sqlite"))
        _ = try list.add(WalletListTests.parsed(WalletListTests.walletA))
        #expect(list.store(entry.id)?.descriptors?.canSend == true)
        #expect(list.store(entry.id)?.openProblem == nil)
        let restarted = WalletList(storage: real)
        #expect(restarted.store(entry.id)?.descriptors == (try WalletListTests.parsed(WalletListTests.walletA)))
        #expect(restarted.store(entry.id)?.openProblem == nil)
    }

    /// Review names the wallet a send goes to when it is another wallet the list shows (db-d47).
    @Test func theWalletReceivingAnAddressIsFoundByItsAddresses() throws {
        let real = FolderWalletListStorage(root: root, secrets: secrets) { descriptors, url in
            try WalletEngine.open(descriptors, at: url)
        }
        var n = 0
        let list = WalletList(storage: real, newID: { n += 1; return "id\(n)" })
        let savings = try list.add(WalletListTests.parsed(WalletListTests.walletA), name: "Savings")
        let daily = try list.add(WalletListTests.parsed(WalletListTests.walletC), name: "Daily")
        let toDaily = try #require(list.store(daily.id)?.nextReceiveAddress())
        let toSavings = try #require(list.store(savings.id)?.nextReceiveAddress())
        #expect(list.wallet(receiving: toDaily, from: savings.id)?.name == "Daily")
        // To the sending wallet itself Review says To yourself, not its name.
        #expect(list.wallet(receiving: toSavings, from: savings.id) == nil)
        #expect(list.wallet(receiving: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4", from: savings.id) == nil)
        #expect(list.wallet(receiving: "not an address", from: savings.id) == nil)
        // A hidden wallet is never named.
        list.setHidden(daily.id, true)
        #expect(list.wallet(receiving: toDaily, from: savings.id) == nil)
    }

    /// After a send every other wallet syncs, the receiving one first, hidden ones too.
    @Test func afterASendTheReceivingWalletSyncsFirst() throws {
        let real = FolderWalletListStorage(root: root, secrets: secrets) { descriptors, url in
            try WalletEngine.open(descriptors, at: url)
        }
        var n = 0
        let list = WalletList(storage: real, newID: { n += 1; return "id\(n)" })
        let savings = try list.add(WalletListTests.parsed(WalletListTests.walletA), name: "Savings")
        let other = try list.add(WalletListTests.parsed(WalletListTests.walletD), name: "Other")
        let daily = try list.add(WalletListTests.parsed(WalletListTests.walletC), name: "Daily")
        let toDaily = try #require(list.store(daily.id)?.nextReceiveAddress())
        #expect(list.syncOrder(afterSendFrom: savings.id, to: toDaily) == [daily.id, other.id])
        list.setHidden(daily.id, true)
        #expect(list.syncOrder(afterSendFrom: savings.id, to: toDaily) == [daily.id, other.id])
        // Paid outside Kinglet: the others sync in the list's order.
        #expect(list.syncOrder(afterSendFrom: savings.id, to: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4")
                == [other.id, daily.id])
        // The receiving wallet syncs again until its history has the send.
        #expect(list.receivingWallets(of: toDaily, from: savings.id) == [daily.id])
        #expect(!list.allHave("aa", [daily.id]))
        #expect(list.allHave("aa", []))
    }

    @Test func nothingStored() {
        #expect(storage.loadState() == WalletListState())
        #expect(!exists("wallets.json"))
    }

    @Test func eachWalletHasItsOwnFolderAndSecretAndRemovingDeletesThem() throws {
        var n = 0
        let list = WalletList(storage: storage, newID: { n += 1; return "id\(n)" })
        let a = try list.add(WalletListTests.parsed(WalletListTests.walletA))
        let c = try list.add(WalletListTests.parsed(WalletListTests.walletC))
        list.store(a.id)?.setNote("Rent", forTransaction: "t")
        #expect(exists("wallets/id1/notes.json"))
        #expect(!exists("wallets/id2/notes.json"))
        #expect(Set(secrets.items.keys) == ["descriptors.id1", "descriptors.id2"])
        list.remove(a.id)
        #expect(!exists("wallets/id1"))
        #expect(Set(secrets.items.keys) == ["descriptors.id2"])
        #expect(WalletList(storage: storage).entries == [c])
    }

    @Test func aListedWalletWithoutItsKeysSaysSoAndCanBeRemoved() throws {
        try WalletList(storage: storage, newID: { "id1" }).add(WalletListTests.parsed(WalletListTests.walletA))
        secrets.items = [:]
        let list = WalletList(storage: storage)
        #expect(list.store("id1")?.descriptors == nil)
        #expect(list.store("id1")?.keysProblem == .missing)
        list.remove("id1")
        #expect(list.entries.isEmpty)
        #expect(!exists("wallets/id1"))
    }

    @Test func keysThatCannotBeReadAreNotCalledMissingAndAreTriedAgain() throws {
        try WalletList(storage: storage, newID: { "id1" }).add(WalletListTests.parsed(WalletListTests.walletA))
        secrets.failingRead = true
        let list = WalletList(storage: storage)
        #expect(list.store("id1")?.keysProblem == .unreadable)
        list.retryKeys()
        #expect(list.store("id1")?.keysProblem == .unreadable)
        secrets.failingRead = false
        list.retryKeys()
        #expect(list.store("id1")?.keysProblem == nil)
        #expect(list.store("id1")?.descriptors != nil)
    }

    /// While a listed wallet's keys cannot be read, its coins cannot be compared, so the
    /// same wallet could be added twice. The import waits instead.
    @Test func anImportWaitsWhileAListedWalletsKeysCannotBeRead() throws {
        try WalletList(storage: storage, newID: { "id1" }).add(WalletListTests.parsed(WalletListTests.walletA))
        secrets.failingRead = true
        let list = WalletList(storage: storage, newID: { "id2" })
        #expect(throws: AddWalletProblem.keysUnreadable(name: list.entries[0].name)) {
            try list.add(WalletListTests.parsed(WalletListTests.walletA))
        }
        #expect(list.entries.count == 1)
    }

    /// Keys that can be read again by the time of the import are read then, rather than
    /// the import being refused on what an earlier read said (review 26 Dec, 6).
    @Test func anImportReadsKeysThatHaveBecomeReadable() throws {
        try WalletList(storage: storage, newID: { "id1" }).add(WalletListTests.parsed(WalletListTests.walletA))
        secrets.failingRead = true
        let list = WalletList(storage: storage, newID: { "id2" })
        #expect(list.store("id1")?.keysProblem == .unreadable)
        secrets.failingRead = false
        #expect(throws: AddWalletProblem.alreadyAdded(name: list.entries[0].name)) {
            try list.add(WalletListTests.parsed(WalletListTests.walletA))
        }
        #expect(list.store("id1")?.descriptors != nil)
    }

    @Test func keysThatCannotBeSavedStopTheImport() throws {
        secrets.failingWrite = true
        let list = WalletList(storage: storage, newID: { "id1" })
        #expect(throws: AddWalletProblem.self) { try list.add(WalletListTests.parsed(WalletListTests.walletA)) }
        #expect(list.entries.isEmpty)
        #expect(WalletList(storage: storage).entries.isEmpty)
    }

    @Test func foldersAreExcludedFromBackups() throws {
        let list = WalletList(storage: storage, newID: { "id1" })
        try list.add(WalletListTests.parsed(WalletListTests.walletA))
        let values = try root.appending(path: "wallets/id1").resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        let list2 = try root.appending(path: "wallets.json").resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(list2.isExcludedFromBackup == true)
    }
}

/// The list's storage in memory. Every wallet opens on the source set up for its descriptors.
@MainActor
final class MemoryListStorage: WalletListStorage {
    var state = WalletListState()
    var wallets: [String: MemoryStorage] = [:]
    var sources: [String: FakeSource] = [:]
    /// Every wallet fails to open.
    var failingOpen = false

    init() {
        let engine = try! PSBTDraftTests.fundedEngine()
        for text in [WalletListTests.walletA, WalletListTests.walletC, WalletListTests.walletD] {
            sources[try! DescriptorImport.parse(text).external] = FakeSource(engine)
        }
    }

    func loadState() -> WalletListState { state }
    func saveState(_ state: WalletListState) { self.state = state }

    func storage(for id: String) -> WalletStorage {
        if let storage = wallets[id] { return storage }
        let storage = MemoryStorage()
        storage.sources = failingOpen ? [:] : sources
        wallets[id] = storage
        return storage
    }
}

@MainActor
final class MemorySecrets: SecretStore {
    struct Failure: Error {}
    var items: [String: String] = [:]
    /// Reads fail as the Keychain's do before the first unlock.
    var failingRead = false
    var failingWrite = false
    func read(_ account: String) throws -> String? {
        if failingRead { throw Failure() }
        return items[account]
    }
    func write(_ text: String, account: String) throws {
        if failingWrite { throw Failure() }
        items[account] = text
    }
    func delete(_ account: String) { items[account] = nil }
}
