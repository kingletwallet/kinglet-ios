import BitcoinDevKit
import Foundation

/// Runs the PSBT corpus (Knots regtest as the oracle, sha256 7f28780b… for the real one)
/// through the app's own path: QR transport round trip, then finalize and verify.
///
/// A case is right when a genuine PSBT yields exactly the corpus transaction and a
/// tampered one is rejected. The real corpus must give 32 of 32; the red one 30 of 32.
public enum CorpusSelfCheck {
    struct Corpus: Decodable {
        let cases: [Case]
    }

    struct Case: Decodable {
        let id: String
        let expect: String
        let psbt: String
        let txHex: String?

        enum CodingKeys: String, CodingKey {
            case id, expect, psbt
            case txHex = "tx_hex"
        }
    }

    public struct Report: Sendable {
        public let lines: [String]
        public let right: Int
        public let total: Int
        public var allRight: Bool { right == total && total > 0 }

        public init(lines: [String], right: Int, total: Int) {
            self.lines = lines
            self.right = right
            self.total = total
        }
    }

    public static func run(corpusJSON: Data, maxFragmentLen: Int = QRTransport.fragmentSizes.medium) -> Report {
        let corpus: Corpus
        do {
            corpus = try JSONDecoder().decode(Corpus.self, from: corpusJSON)
        } catch {
            return Report(lines: ["corpus unreadable: \(error)"], right: 0, total: 0)
        }
        var lines: [String] = []
        var right = 0
        for c in corpus.cases {
            let accept = c.expect == "accept"
            let (ok, text) = judge(c, accept: accept, maxFragmentLen: maxFragmentLen)
            if ok { right += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(c.id) expected \(accept ? "accept" : "reject") · \(text)")
        }
        lines.append("\(right) of \(corpus.cases.count) right")
        return Report(lines: lines, right: right, total: corpus.cases.count)
    }

    private static func judge(_ c: Case, accept: Bool, maxFragmentLen: Int) -> (Bool, String) {
        guard let bytes = Data(base64Encoded: c.psbt) else { return (false, "corpus PSBT is not base64") }
        let roundTripped: Data
        do {
            let encoder = try QRTransport.encoder(for: bytes, maxFragmentLen: maxFragmentLen)
            let parts = (0..<encoder.seqLen).map { _ in encoder.nextPart() }
            roundTripped = try QRTransport.decodePSBT(parts: parts)
        } catch {
            return (false, "QR round trip failed: \(error)")
        }
        guard roundTripped == bytes else { return (false, "QR round trip changed the PSBT") }

        let psbt: Psbt
        do {
            psbt = try Psbt(psbtBase64: roundTripped.base64EncodedString())
        } catch {
            return (!accept, "unreadable PSBT: \(error)")
        }
        do {
            let tx = try PSBTFinalizer.finalizeAndVerify(psbt)
            let same = Data(tx.serialize()).hexString == c.txHex
            return (accept && same, same ? "accepted, tx identical" : "accepted, tx DIFFERS")
        } catch {
            return (!accept, "rejected: \(error)")
        }
    }
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
