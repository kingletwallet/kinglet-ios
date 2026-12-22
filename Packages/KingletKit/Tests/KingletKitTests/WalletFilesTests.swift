import Foundation
import Testing
@testable import KingletKit

/// The files notes and history leave in, and the notes coming back (db-52).
@MainActor
struct WalletFilesTests {
    static let a = String(repeating: "a", count: 64)
    static let b = String(repeating: "b", count: 64)

    static func label(_ type: String, _ ref: String, _ label: String) -> String {
        #"{"type":"\#(type)","ref":"\#(ref)","label":"\#(label)"}"#
    }

    // MARK: The note file

    @Test func notesAreWrittenAsBIP329Lines() {
        let notes = WalletNotes(coins: ["\(Self.b):1": "Exchange"], transactions: [Self.a: "Rent"])
        #expect(NoteFile.text(notes) == """
            {"label":"Rent","ref":"\(Self.a)","type":"tx"}
            {"label":"Exchange","ref":"\(Self.b):1","type":"output"}

            """)
    }

    @Test func noNotesAreAnEmptyFile() { #expect(NoteFile.text(WalletNotes()) == "") }

    @Test func notesComeBackUnchanged() {
        let notes = WalletNotes(coins: ["\(Self.b):0": #"Quote " and åäö / 🐦"#], transactions: [Self.a: "Back\\slash"])
        #expect(NoteFile.notes(in: Data(NoteFile.text(notes).utf8)) == notes)
    }

    @Test func aFileFromAnotherWalletKeepsTransactionsAndCoins() {
        // As Sparrow writes one: other types, other fields, and CRLF line ends.
        let lines = [
            #"{"type":"xpub","ref":"xpub661MyMwAqRbcF","label":"Account"}"#,
            #"{"type":"addr","ref":"bc1qexample","label":"Shop"}"#,
            #"{"type":"tx","ref":"\#(Self.a)","label":"Rent","origin":"wpkh([d34db33f/84'/0'/0'])"}"#,
            #"{"type":"output","ref":"\#(Self.b):3","label":"Exchange","spendable":false}"#,
        ]
        let notes = NoteFile.notes(in: Data(lines.joined(separator: "\r\n").utf8))
        #expect(notes == WalletNotes(coins: ["\(Self.b):3": "Exchange"], transactions: [Self.a: "Rent"]))
    }

    @Test func aFileOfOnlyOtherTypesIsANoteFileWithoutNotes() {
        #expect(NoteFile.notes(in: Data(Self.label("addr", "bc1qexample", "Shop").utf8)) == WalletNotes())
    }

    @Test func aBrokenLineIsSkipped() {
        let text = "not json\n" + Self.label("tx", Self.a, "Rent") + "\n{\"type\":\"tx\"\n"
        #expect(NoteFile.notes(in: Data(text.utf8)) == WalletNotes(transactions: [Self.a: "Rent"]))
    }

    @Test func aByteOrderMarkIsNoProblem() {
        let text = "\u{FEFF}" + Self.label("tx", Self.a, "Rent")
        #expect(NoteFile.notes(in: Data(text.utf8)) == WalletNotes(transactions: [Self.a: "Rent"]))
    }

    @Test func otherFilesAreNotNoteFiles() {
        #expect(NoteFile.notes(in: Data()) == nil)
        #expect(NoteFile.notes(in: Data("Date,Type\n2026,Sent\n".utf8)) == nil)
        #expect(NoteFile.notes(in: Data([0xff, 0xfe, 0x00])) == nil)
    }

    @Test func aFileTooLargeIsNotRead() {
        let line = Self.label("tx", Self.a, "Rent") + "\n"
        let large = String(repeating: line, count: NoteFile.maximumSize / line.utf8.count + 1)
        #expect(NoteFile.notes(in: Data(large.utf8)) == nil)
    }

    @Test func aRefIsReadOrLeftOut() {
        let lines = [
            Self.label("tx", Self.a.uppercased(), "Upper case"),
            Self.label("tx", "abc", "Too short"),
            Self.label("output", Self.b, "No index"),
            Self.label("output", "\(Self.b):x", "Not a number"),
            Self.label("output", "\(Self.b):99999999999", "Too large"),
            Self.label("output", "\(Self.b):+1", "Signed"),
            Self.label("output", "\(Self.b):٣", "Other digits"),
            Self.label("output", "\(Self.b):007", "Leading zeros"),
        ]
        let notes = NoteFile.notes(in: Data(lines.joined(separator: "\n").utf8))
        #expect(notes == WalletNotes(coins: ["\(Self.b):7": "Leading zeros"], transactions: [Self.a: "Upper case"]))
    }

    @Test func aLabelBecomesANote() {
        let long = String(repeating: "a", count: UserNote.maximumLength + 20)
        let lines = [Self.label("tx", Self.a, long), Self.label("tx", Self.b, "   "), Self.label("output", "\(Self.a):0", #"One\nTwo"#)]
        let notes = NoteFile.notes(in: Data(lines.joined(separator: "\n").utf8))
        #expect(notes?.transactions[Self.a]?.count == UserNote.maximumLength)
        #expect(notes?.transactions[Self.b] == nil)
        #expect(notes?.coins["\(Self.a):0"] == "One Two")
    }

    @Test func theFirstOfTwoLabelsCounts() {
        let lines = [Self.label("tx", Self.a, "First"), Self.label("tx", Self.a, "Second")]
        #expect(NoteFile.notes(in: Data(lines.joined(separator: "\n").utf8))?.transactions[Self.a] == "First")
    }

    // MARK: Into the wallet

    static func synced() async throws -> (f: WalletStoreTests.Fixture, txid: String, coin: Coin) {
        let f = try WalletStoreTests.imported()
        let funded = f.engine.snapshot()
        f.source.syncAnswer = .success(WalletSnapshot(coins: funded.coins, history: funded.history, syncedHeight: 1))
        await f.store.sync(WalletStoreTests.server)
        let coin = try #require(f.store.snapshot?.coins.first)
        return (f, coin.txid, coin)
    }

    static func file(_ lines: String...) -> Data { Data(lines.joined(separator: "\n").utf8) }

    @Test func notesForTheWalletAreAddedAndStored() async throws {
        let (f, txid, coin) = try await Self.synced()
        let result = f.store.importNotes(Self.file(Self.label("tx", txid, "Rent"), Self.label("output", coin.outpoint, "Exchange")))
        #expect(result == .added(2))
        #expect(f.store.note(forTransaction: txid) == "Rent")
        #expect(f.store.note(for: coin) == "Exchange")
        #expect(f.storage.notes == f.store.notes)
    }

    @Test func aNoteAlreadyThereStays() async throws {
        let (f, txid, coin) = try await Self.synced()
        f.store.setNote("Mine", forTransaction: txid)
        f.store.setNote("Mine too", for: [coin])
        let result = f.store.importNotes(Self.file(Self.label("tx", txid, "Old"), Self.label("output", coin.outpoint, "Old")))
        #expect(result == .added(0))
        #expect(f.store.note(forTransaction: txid) == "Mine")
        #expect(f.store.note(for: coin) == "Mine too")
    }

    @Test func notesForOtherWalletsAreLeftOut() async throws {
        let (f, _, _) = try await Self.synced()
        let result = f.store.importNotes(Self.file(Self.label("tx", Self.a, "Not here"), Self.label("output", "\(Self.b):0", "Nor here")))
        #expect(result == .added(0))
        #expect(f.store.notes.isEmpty)
    }

    @Test func aSpentCoinCountsByItsTransaction() async throws {
        let (f, txid, _) = try await Self.synced()
        // No coin has this index, but the transaction is the wallet's, as for a spent coin.
        #expect(f.store.importNotes(Self.file(Self.label("output", "\(txid):999", "Spent"))) == .added(1))
        #expect(f.store.notes.coins["\(txid):999"] == "Spent")
    }

    @Test func aWalletNotSyncedImportsNothing() async throws {
        #expect(WalletStore(storage: MemoryStorage()).importNotes(Self.file(Self.label("tx", Self.a, "Rent"))) == .notSynced)
        let f = try WalletStoreTests.imported()
        f.source.syncAnswer = .success(WalletSnapshot(coins: [], history: [], syncedHeight: nil))
        await f.store.sync(WalletStoreTests.server)
        #expect(f.store.importNotes(Self.file(Self.label("tx", Self.a, "Rent"))) == .notSynced)
        #expect(f.store.notes.isEmpty)
    }

    @Test func anotherFileChangesNothing() async throws {
        let (f, txid, _) = try await Self.synced()
        f.store.setNote("Mine", forTransaction: txid)
        #expect(f.store.importNotes(Data("Date,Type\n".utf8)) == .notANotesFile)
        #expect(f.store.note(forTransaction: txid) == "Mine")
    }

    @Test func exportedNotesFillANewImport() async throws {
        let (f, txid, coin) = try await Self.synced()
        f.store.setNote("Rent", forTransaction: txid)
        f.store.setNote("Exchange", for: [coin])
        let exported = NoteFile.text(f.store.notes)

        let (new, _, _) = try await Self.synced()
        #expect(new.store.importNotes(Data(exported.utf8)) == .added(2))
        #expect(new.store.notes == f.store.notes)
    }

    // MARK: The history file

    @Test func theHistoryKnowsWhatASendPaid() throws {
        let (engine, _, send) = try SpeedUpTests.waiting(SendRequest(address: PSBTDraftTests.recipient,
                                                                     amount: 20_000_000, feeRate: 1))
        let entries = engine.history()
        let entry = try #require(entries.first { $0.txid == send.txid })
        #expect(entry.fee == send.fee)
        #expect(entries.filter { $0.txid != send.txid }.allSatisfy { $0.fee == nil })
    }

    static let stockholm = TimeZone(identifier: "Europe/Stockholm")!
    static let noon = Date(timeIntervalSince1970: 1_793_448_000) // 2026-10-31 12:00 UTC

    static func rows(_ entries: [HistoryEntry], notes: WalletNotes = WalletNotes()) -> [String] {
        let text = HistoryFile.text(entries, notes: notes, timeZone: stockholm)
        #expect(text.hasPrefix("\u{FEFF}" + HistoryFile.header + "\n"))
        return Array(text.dropFirst().split(separator: "\n").dropFirst().map(String.init))
    }

    @Test func aReceiptShowsWhatCameIn() {
        let entry = HistoryEntry(txid: Self.a, received: 123_456_789, sent: 0, confirmationHeight: 979_000, time: Self.noon)
        #expect(Self.rows([entry]) == ["2026-10-31 13:00:00,Received,1.23456789,,123456789,,979000,\(Self.a),"])
    }

    @Test func aSendSplitsAmountAndFee() {
        let entry = HistoryEntry(txid: Self.a, received: 40_000_000, sent: 100_000_000, confirmationHeight: 5,
                                 time: Self.noon, fee: 1_500)
        #expect(Self.rows([entry])[0].contains(",Sent,-0.59998500,0.00001500,-59998500,1500,5,"))
    }

    @Test func aSendWithoutAKnownFeeShowsAllThatLeft() {
        let entry = HistoryEntry(txid: Self.a, received: 0, sent: 5_000, confirmationHeight: 5, time: Self.noon)
        #expect(Self.rows([entry])[0].contains(",Sent,-0.00005000,,-5000,,5,"))
    }

    @Test func aMoveToYourselfCostsOnlyTheFee() {
        let entry = HistoryEntry(txid: Self.a, received: 99_000, sent: 100_000, confirmationHeight: 5, time: Self.noon,
                                 toSelf: true, fee: 1_000)
        #expect(Self.rows([entry])[0].contains(",To yourself,0.00000000,0.00001000,0,1000,5,"))
    }

    @Test func aWaitingTransactionHasNoBlock() {
        let entry = HistoryEntry(txid: Self.a, received: 1, sent: 0, confirmationHeight: nil, time: nil)
        #expect(Self.rows([entry]) == [",Received,0.00000001,,1,,,\(Self.a),"])
    }

    @Test func theFeeNeverPassesWhatLeft() {
        let entry = HistoryEntry(txid: Self.a, received: 0, sent: 100, confirmationHeight: 5, time: nil, fee: 900)
        #expect(Self.rows([entry])[0].contains(",Sent,0.00000000,0.00000900,0,900,"))
    }

    @Test func aNoteIsQuotedWhenItMustBe() {
        let entries = ["Plain", "Rent, October", #"The "shop""#].enumerated().map {
            HistoryEntry(txid: "\($0.offset)", received: 1, sent: 0, confirmationHeight: 1, time: nil)
        }
        let notes = WalletNotes(transactions: ["0": "Plain", "1": "Rent, October", "2": #"The "shop""#])
        let rows = Self.rows(entries, notes: notes)
        #expect(rows[0].hasSuffix(",0,Plain"))
        #expect(rows[1].hasSuffix(#",1,"Rent, October""#))
        #expect(rows[2].hasSuffix(#",2,"The ""shop""""#))
    }

    @Test func aNoteCannotRunAsAFormula() {
        for start in ["=SUM(A1)", "+1", "-1", "@x"] {
            let entry = HistoryEntry(txid: "t", received: 1, sent: 0, confirmationHeight: 1, time: nil)
            #expect(Self.rows([entry], notes: WalletNotes(transactions: ["t": start]))[0].hasSuffix(",t,'\(start)"))
        }
    }
}

/// The JSON files a wallet keeps its pending sends and notes in.
struct JSONFileTests {
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "jsonfile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A file that cannot be read is not lost on the next write: it is set aside, so a
    /// pending send in it is not overwritten without a trace.
    @Test func anUnreadableFileIsSetAsideNotOverwritten() throws {
        let folder = try Self.folder()
        let file = JSONFile<[String]>(url: folder.appending(path: "pending-sends.json"))
        try Data("{ broken".utf8).write(to: file.url)
        #expect(file.read() == nil)
        try file.write(["new"])
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let aside = try #require(names.first { $0.hasPrefix("pending-sends.json.unreadable") })
        #expect(try String(contentsOf: folder.appending(path: aside), encoding: .utf8) == "{ broken")
        #expect(file.read() == ["new"])
    }

    /// A write that fails says so instead of passing quietly.
    @Test func aFailedWriteThrows() throws {
        let folder = try Self.folder()
        // A file where the folder should be: the write cannot make its folder.
        let blocker = folder.appending(path: "wallet")
        try Data().write(to: blocker)
        let file = JSONFile<[String]>(url: blocker.appending(path: "pending-sends.json"))
        #expect(throws: (any Error).self) { try file.write(["x"]) }
    }
}
