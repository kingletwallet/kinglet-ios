import Foundation
import Testing
@testable import KingletKit

/// Headers at the first BLAKE2b height from the user's own nodes:
/// blake-961640.hex from the Blake node (.49), btc-961640.hex from the bitcoin node (.117).
struct ChainCheckTests {
    private func header(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "hex"))
        let hex = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return Data(stride(from: 0, to: hex.count, by: 2).map {
            let i = hex.index(hex.startIndex, offsetBy: $0)
            return UInt8(hex[i..<hex.index(i, offsetBy: 2)], radix: 16)!
        })
    }

    @Test func blakeHeaderIsTheCheckpoint() throws {
        #expect(ChainCheck.verify(rawHeaderAtCheckpoint: try header("blake-961640")) == .blake2b)
    }

    @Test func bitcoinHeaderIsTheWrongChain() throws {
        let raw = try header("btc-961640")
        #expect(raw.count == 80)
        guard case .wrongChain = ChainCheck.verify(rawHeaderAtCheckpoint: raw) else {
            Issue.record("a bitcoin header at 961640 must be rejected")
            return
        }
    }

    @Test func tamperedBlakeHeaderIsRejected() throws {
        var raw = try header("blake-961640")
        raw[raw.count - 1] ^= 1  // last byte of mm_rhs, covered by the BLAKE2b hash
        guard case .wrongChain = ChainCheck.verify(rawHeaderAtCheckpoint: raw) else {
            Issue.record("a header with another hash must be rejected")
            return
        }
    }

    @Test(arguments: [Data(), Data(repeating: 0, count: 80), Data(repeating: 0xff, count: 164)])
    func garbageIsRejected(raw: Data) {
        #expect(ChainCheck.verify(rawHeaderAtCheckpoint: raw) != .blake2b)
    }
}
