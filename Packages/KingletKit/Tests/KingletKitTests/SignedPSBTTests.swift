import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// The signer's answer, from blake-bdk/psbt-in/make_vectors.py: SeedSigner's own code signs
/// and trims the app's unsigned PSBTs, Knots regtest combines, finalizes and runs
/// testmempoolaccept, and reads each signature's hash type. Red cases are built from the
/// same PSBTs.
struct SignedPSBTTests {
    struct Case: Decodable, CustomTestStringConvertible {
        let name: String
        let unsigned: String
        let signed: String
        let expect: String
        let txid: String?
        let hashTypes: [UInt8?]?
        var testDescription: String { name }
    }

    static let cases: [Case] = {
        struct File: Decodable { let cases: [Case] }
        guard let url = Bundle.module.url(forResource: "psbt-in-vectors", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.cases
    }()

    @Test func allCasesAreLoaded() {
        #expect(Self.cases.count == 13)
    }

    @Test(arguments: cases)
    func answerIsJudgedAsKnotsJudgesIt(c: Case) throws {
        let signed = try #require(Data(base64Encoded: c.signed))
        let draft = try #require(Data(base64Encoded: c.unsigned))
        let result = Result { () throws(SignedPSBT.Problem) in try SignedPSBT.verify(signed: signed, draft: draft) }
        switch (c.expect, result) {
        case ("ok", .success(let ready)):
            #expect(ready.txid == c.txid)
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

    @Test func garbageIsNotAPSBT() {
        #expect(throws: SignedPSBT.Problem.notAPSBT) {
            try SignedPSBT.verify(signed: Data("hello".utf8), draft: Data(base64Encoded: Self.cases[0].unsigned)!)
        }
    }

    /// A one-input transaction without witness, with `scriptSig` as given.
    private static func legacy(_ scriptSig: [UInt8]) throws -> Transaction {
        var raw: [UInt8] = [2, 0, 0, 0, 1] + Array(repeating: 0xab, count: 32) + [0, 0, 0, 0]
        raw += [UInt8(scriptSig.count)] + scriptSig + [0xff, 0xff, 0xff, 0xff]
        raw += [1] + [0xe8, 0x03, 0, 0, 0, 0, 0, 0] + [1, 0x51] + [0, 0, 0, 0]
        return try Transaction(transactionBytes: Data(raw))
    }

    /// P2PKH's own form gives the signature's byte. A push in front of the signature, or
    /// anything after the key, gives none: the byte must come from the signature checked
    /// (Kimi's review, 28 Nov).
    @Test func p2pkhHashTypeComesOnlyFromItsOwnForm() throws {
        let signature = [0x30] + Array(repeating: UInt8(0x11), count: 70) + [0x01]
        let key = [0x02] + Array(repeating: UInt8(0x22), count: 32)
        let canonical = [UInt8(signature.count)] + signature + [UInt8(key.count)] + key
        #expect(SignedPSBT.hashTypes(of: try Self.legacy(canonical)) == [0x01])
        #expect(SignedPSBT.hashTypes(of: try Self.legacy([0x01, 0x21, 0x75] + canonical)) == [nil])
        #expect(SignedPSBT.hashTypes(of: try Self.legacy([0x01, 0x21] + canonical)) == [nil])
        #expect(SignedPSBT.hashTypes(of: try Self.legacy(canonical + [0x51])) == [nil])
        #expect(SignedPSBT.hashTypes(of: try Self.legacy([UInt8(signature.count)] + signature)) == [nil])
    }
}
