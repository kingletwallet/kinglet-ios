import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// A signer that answers with the final transaction (Coldcard), from
/// blake-bdk/tx-in/make_vectors.py: Knots regtest finalizes SeedSigner's signatures into the
/// transaction a finalizing signer shows, and testmempoolaccept judges each case, valid or
/// broken.
struct SignedTransactionTests {
    struct Case: Decodable, CustomTestStringConvertible {
        let name: String
        let unsigned: String
        let tx: String
        let expect: String
        let txid: String?
        let hashTypes: [UInt8?]?
        var testDescription: String { name }
    }

    static let cases: [Case] = {
        struct File: Decodable { let cases: [Case] }
        guard let url = Bundle.module.url(forResource: "tx-in-vectors", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.cases
    }()

    @Test func allCasesAreLoaded() {
        #expect(Self.cases.count == 13)
    }

    @Test(arguments: cases)
    func transactionIsJudgedAsKnotsJudgesIt(c: Case) throws {
        let tx = try #require(PSBTScanner.hex(c.tx))
        let draft = try #require(Data(base64Encoded: c.unsigned))
        let result = Result { () throws(SignedPSBT.Problem) in try SignedPSBT.verify(transaction: tx, draft: draft) }
        switch (c.expect, result) {
        case ("ok", .success(let ready)):
            #expect(ready.txid == c.txid)
            #expect(ready.transaction.serialize() == tx)
            #expect(SignedPSBT.hashTypes(of: ready.transaction) == c.hashTypes)
        case ("differentTransaction", .failure(.differentTransaction)),
             ("rejected", .failure(.rejected)):
            break
        case ("notReplayProtected", .failure(.notReplayProtected(let types))):
            #expect(types == c.hashTypes)
        default:
            Issue.record("expected \(c.expect), got \(result)")
        }
    }

    /// The same transaction as one QR of hex, as the Q shows it below 920 bytes, through the
    /// whole send flow up to Ready.
    @MainActor
    @Test func hexAnswerReachesReady() throws {
        let c = try #require(Self.cases.first { $0.name == "wpkh-two-inputs" })
        let psbt = try #require(Data(base64Encoded: c.unsigned))
        let draft = PSBTDraft(psbt: psbt, base64: c.unsigned, recipient: "", amount: 0, fee: 0, change: 0,
                              recipientIsOwn: false, inputCount: 2)
        let send = SignedSend(draft: draft)
        send.receive(c.tx.uppercased())
        guard case .ready(let ready) = send.phase else {
            Issue.record("expected ready, got \(send.phase)")
            return
        }
        #expect(ready.txid == c.txid)
    }

    @Test func garbageIsNotATransaction() throws {
        let draft = try #require(Data(base64Encoded: Self.cases[0].unsigned))
        #expect(throws: SignedPSBT.Problem.notAPSBT) {
            try SignedPSBT.verify(transaction: Data(repeating: 0xab, count: 80), draft: draft)
        }
    }

    /// Final fields already in the app's PSBT are replaced by the signer's, never kept.
    @Test func finalFieldsInTheDraftAreReplaced() throws {
        let c = try #require(Self.cases.first { $0.name == "wpkh-two-inputs" })
        let draft = try #require(Data(base64Encoded: c.unsigned))
        let tx = try #require(PSBTScanner.hex(c.tx))
        let inputs = try Transaction(transactionBytes: tx).input()
        let once = try PSBTFinals.insert(into: draft, scriptSigs: inputs.map { $0.scriptSig.toBytes() }, witnesses: inputs.map(\.witness))
        let broken = inputs.map { _ in [Data(repeating: 1, count: 71), Data(repeating: 2, count: 33)] }
        let stale = try PSBTFinals.insert(into: draft, scriptSigs: inputs.map { _ in Data() }, witnesses: broken)
        let twice = try PSBTFinals.insert(into: stale, scriptSigs: inputs.map { $0.scriptSig.toBytes() }, witnesses: inputs.map(\.witness))
        #expect(twice == once)
    }
}
