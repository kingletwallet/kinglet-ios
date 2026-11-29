import Testing
@testable import KingletKit

/// The chooser against fake syncs: which account is taken given which have history.
struct AccountChooserTests {
    static let xpub = "xpub6CatWdiZiodmUeTDp8LT5or8nmbKNcuyvz7WyksVFkKB4RHwCD3XyuvPEbvqAQY3rAPshWcMLoP2fMFMKHPJ4ZeZXYVUhLv1VMrjPC7PW6V"
    static func account(_ wrapper: String, _ purpose: Int) throws -> WalletDescriptors {
        try DescriptorImport.parse(String(format: wrapper, "[73c5da0a/\(purpose)h/0h/0h]\(xpub)/<0;1>/*"))
    }
    static func all() throws -> [WalletDescriptors] {
        [try account("wpkh(%@)", 84), try account("sh(wpkh(%@))", 49), try account("pkh(%@)", 44)]
    }

    static let used = HistoryEntry(txid: String(repeating: "ab", count: 32), received: 5000, sent: 0,
                                   confirmationHeight: 976_000, time: nil)

    static func fake(usedTypes: Set<DescriptorImport.ScriptType>) -> AccountChooser.Sync {
        { d throws(ConnectionProblem) in
            WalletSnapshot(coins: [], history: usedTypes.contains(d.scriptType) ? [used] : [], syncedHeight: 976_100)
        }
    }

    @Test(arguments: [DescriptorImport.ScriptType.wpkh, .shWpkh, .pkh])
    func theOneWithHistoryIsChosen(type: DescriptorImport.ScriptType) async throws {
        let outcome = try await AccountChooser.choose(try Self.all(), sync: Self.fake(usedTypes: [type]))
        guard case .chosen(let c) = outcome else { Issue.record("\(outcome)"); return }
        #expect(c.descriptors.scriptType == type)
        #expect(c.hasHistory)
    }

    @Test func noHistoryMeansNativeSegwit() async throws {
        let outcome = try await AccountChooser.choose(try Self.all(), sync: Self.fake(usedTypes: []))
        guard case .chosen(let c) = outcome else { Issue.record("\(outcome)"); return }
        #expect(c.descriptors == (try Self.account("wpkh(%@)", 84)))
        #expect(!c.hasHistory)
    }

    @Test func noHistoryAndNoWpkhTakesTheFirst() async throws {
        let only = [try Self.account("pkh(%@)", 44)]
        let outcome = try await AccountChooser.choose(only, sync: Self.fake(usedTypes: []))
        guard case .chosen(let c) = outcome else { Issue.record("\(outcome)"); return }
        #expect(c.descriptors == only[0])
    }

    @Test func severalWithHistoryAreOffered() async throws {
        let outcome = try await AccountChooser.choose(try Self.all(), sync: Self.fake(usedTypes: [.wpkh, .pkh]))
        guard case .several(let list) = outcome else { Issue.record("\(outcome)"); return }
        #expect(list.map(\.descriptors.scriptType) == [.wpkh, .pkh])
    }

    @Test func aFailedSyncIsReported() async throws {
        let failing: AccountChooser.Sync = { _ throws(ConnectionProblem) in throw .unreachable("down") }
        await #expect(throws: ConnectionProblem.self) {
            _ = try await AccountChooser.choose(try Self.all(), sync: failing)
        }
    }
}
