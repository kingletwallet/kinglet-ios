import BitcoinDevKit
import BlakeUR
import Foundation
import Testing
@testable import KingletKit

/// Whatever a camera, the clipboard or a signer hands over: valid input with random damage,
/// repeatable by seed. A crash ends the run, which is the test. Where the result can be judged,
/// damaged input must not come out as something else.
/// `KINGLET_FUZZ_ROUNDS` runs longer than the default.
struct FuzzTests {
    static let rounds = Int(ProcessInfo.processInfo.environment["KINGLET_FUZZ_ROUNDS"] ?? "") ?? 1500

    /// A random number generator that repeats for a seed (SplitMix64).
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return z ^ (z >> 31)
        }
    }

    static func damaged(_ data: Data, using random: inout Seeded) -> Data {
        var bytes = [UInt8](data)
        for _ in 0..<Int.random(in: 1...4, using: &random) {
            guard !bytes.isEmpty else { return Data([UInt8.random(in: 0...255, using: &random)]) }
            let at = Int.random(in: 0..<bytes.count, using: &random)
            switch Int.random(in: 0..<7, using: &random) {
            case 0: bytes[at] ^= 1 << UInt8.random(in: 0...7, using: &random)
            case 1: bytes[at] = [0, 1, 0x7f, 0x80, 0xfd, 0xfe, 0xff].randomElement(using: &random)!
            case 2: bytes.removeSubrange(at..<min(at + Int.random(in: 1...16, using: &random), bytes.count))
            case 3: bytes.insert(UInt8.random(in: 0...255, using: &random), at: at)
            case 4: bytes.removeLast(Int.random(in: 0...(bytes.count - 1), using: &random))
            case 5: bytes.insert(contentsOf: bytes[at..<min(at + 32, bytes.count)], at: at)
            default: bytes[at] = UInt8.random(in: 0...255, using: &random)
            }
        }
        return Data(bytes)
    }

    /// Damage that keeps text mostly text, and numbers too long for any integer type.
    static func damaged(_ text: String, using random: inout Seeded) -> String {
        var result = String(decoding: damaged(Data(text.utf8), using: &random), as: UTF8.self)
        if Int.random(in: 0..<4, using: &random) == 0,
           let digits = result.firstMatch(of: /[0-9]+/) {
            result.replaceSubrange(digits.range, with: String(repeating: "9", count: 40))
        }
        return result
    }

    static var walletFrames: [[String]] { WalletQRScannerTests.vectors.map(\.frames) }

    @Test func walletCodes() {
        var random = Seeded(state: 1)
        let extra = [["p99999999999999999999999of3 abc"], ["p1of99999999999999999999999 abc"], ["p0of0 "],
                     ["ur:crypto-output/"], ["ur:crypto-account/1-99999999999/x"], ["B$2U9999"], ["B$"]]
        let frames = Self.walletFrames + extra
        for _ in 0..<Self.rounds {
            let scanner = WalletQRScanner()
            for frame in frames.randomElement(using: &random)! {
                _ = scanner.receive(Bool.random(using: &random) ? Self.damaged(frame, using: &random) : frame)
            }
        }
    }

    @Test func signedAnswerCodes() throws {
        var random = Seeded(state: 2)
        let encoder = try QRTransport.encoder(for: PSBTScannerTests.signed, maxFragmentLen: QRTransport.fragmentSizes.low)
        let parts = (0..<(encoder.seqLen * 2)).map { _ in encoder.nextPart() }
        for _ in 0..<Self.rounds {
            let scanner = PSBTScanner()
            for part in parts.shuffled(using: &random).prefix(8) {
                let state = scanner.receive(Self.damaged(part, using: &random))
                // A CRC guards a whole message: a damaged part must not complete another one.
                if case .done(let answer) = state { #expect(answer == .psbt(PSBTScannerTests.signed)) }
            }
        }
    }

    @Test func pastedText() {
        var random = Seeded(state: 3)
        let xpub = DescriptorImportTests.xpub
        let samples = ["wpkh([73c5da0a/84h/0h/0h]\(xpub)/<0;1>/*)", "tr([73c5da0a/86h/0h/0h]\(xpub)/0/*)",
                       "[73c5da0a/84h/0h/0h]\(xpub)", "pkh([73c5da0a/44'/0'/0']\(xpub)/0/*)\npkh([73c5da0a/44'/0'/0']\(xpub)/1/*)",
                       PSBTDraftTests.recipient, "bitcoin:\(PSBTDraftTests.recipient)?amount=0.1", "0.12345678", "1 000 000",
                       "sha256 Fingerprint=AB:CD:EF"]
        for _ in 0..<Self.rounds {
            let text = Self.damaged(samples.randomElement(using: &random)!, using: &random)
            _ = try? DescriptorImport.parse(text)
            _ = ScannedAddress(text)
            _ = XBTAmount.parse(text)
            _ = XBTAmount.parse(text, in: .sats)
            _ = XBTAmount.typing(text, in: .xbt)
            _ = XBTAmount.typing(text, in: .sats)
            _ = CertificateFingerprint(text)
            _ = CertificateFingerprint.all(in: text)
        }
    }

    @Test func noteFiles() {
        let txid = String(repeating: "ab", count: 32)
        let file = #"{"type":"tx","ref":"\#(txid)","label":"Rent"}"# + "\n"
            + #"{"type":"output","ref":"\#(txid):1","label":"Exchange","spendable":true}"# + "\n"
            + #"{"type":"addr","ref":"bc1qexample","label":"Shop"}"#
        var random = Seeded(state: 8)
        for _ in 0..<Self.rounds {
            guard let notes = NoteFile.notes(in: Self.damaged(Data(file.utf8), using: &random)) else { continue }
            // Whatever came through is what the store could have written itself.
            for note in Array(notes.transactions.values) + Array(notes.coins.values) {
                #expect(UserNote.normalized(note) == note)
            }
            #expect(notes.transactions.keys.allSatisfy { $0.count == 64 })
            #expect(NoteFile.notes(in: Data(NoteFile.text(notes).utf8)) ?? WalletNotes() == notes)
        }
    }

    @Test func amountsSurviveFormatting() {
        var random = Seeded(state: 4)
        for _ in 0..<Self.rounds {
            let sats = UInt64.random(in: 0...2_100_000_000_000_000, using: &random)
            guard sats > 0 else { continue }
            #expect(XBTAmount.parse(String(XBTAmount.format(sats, decimalSeparator: ".").dropLast(4))) == sats)
        }
        _ = XBTAmount.format(.max, decimalSeparator: ".")
        _ = XBTAmount.formatSats(.max)
    }

    /// Damage must never produce another transaction than the one that was reviewed.
    @Test func signersAnswers() throws {
        var random = Seeded(state: 5)
        let good = SignedPSBTTests.cases.filter { $0.txid != nil }
        for _ in 0..<Self.rounds {
            let sample = try #require(good.randomElement(using: &random))
            let draft = try #require(Data(base64Encoded: sample.unsigned))
            let answer = try #require(Data(base64Encoded: sample.signed))
            let original = try? SignedPSBT.verify(signed: answer, draft: draft)
            if let ready = try? SignedPSBT.verify(signed: Self.damaged(answer, using: &random), draft: draft) {
                #expect(ready.txid == original?.txid)
            }
            _ = try? SignedPSBT.verify(signed: answer, draft: Self.damaged(draft, using: &random))
        }
    }

    /// The same for a signer that answers with the final transaction (Coldcard).
    @Test func signersTransactions() throws {
        var random = Seeded(state: 7)
        let good = SignedTransactionTests.cases.filter { $0.expect == "ok" }
        for _ in 0..<Self.rounds {
            let sample = try #require(good.randomElement(using: &random))
            let draft = try #require(Data(base64Encoded: sample.unsigned))
            let tx = try #require(PSBTScanner.hex(sample.tx))
            if let ready = try? SignedPSBT.verify(transaction: Self.damaged(tx, using: &random), draft: draft) {
                #expect(ready.txid == sample.txid)
            }
            _ = try? SignedPSBT.verify(transaction: tx, draft: Self.damaged(draft, using: &random))
        }
    }

    /// Damaged BBQr and hex frames, shuffled: BBQr has no checksum, so a damaged part can
    /// complete as other bytes, but never as a transaction that verifies as another one.
    @Test func signersCodes() throws {
        var random = Seeded(state: 8)
        let sample = try #require(SignedTransactionTests.cases.first { $0.name == "wpkh-two-inputs" })
        let draft = try #require(Data(base64Encoded: sample.unsigned))
        let tx = try #require(PSBTScanner.hex(sample.tx))
        let frames = try BBQr.frames(fileType: "T", data: tx, maxChars: 100) + [sample.tx.uppercased()]
        for _ in 0..<Self.rounds {
            let scanner = PSBTScanner()
            for frame in frames.shuffled(using: &random).prefix(8) {
                let state = scanner.receive(Bool.random(using: &random) ? Self.damaged(frame, using: &random) : frame)
                guard case .done(let answer) = state else { continue }
                if let ready = try? SignedPSBT.verify(answer: answer, draft: draft) {
                    #expect(ready.txid == sample.txid)
                }
                break
            }
        }
    }

    /// Only the real checkpoint header passes; a server chooses these bytes.
    @Test func checkpointHeaders() throws {
        var random = Seeded(state: 6)
        let url = try #require(Bundle.module.url(forResource: "blake-961640", withExtension: "hex"))
        let hex = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let header = Data(hex: hex)
        #expect(ChainCheck.verify(rawHeaderAtCheckpoint: header) == .blake2b)
        for _ in 0..<Self.rounds {
            let damaged = Self.damaged(header, using: &random)
            guard damaged != header else { continue }
            #expect(ChainCheck.verify(rawHeaderAtCheckpoint: damaged) != .blake2b)
        }
    }
}
