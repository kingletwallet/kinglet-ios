import BlakeUR
import Foundation
import Testing
@testable import KingletKit

/// The signed-answer screen's steps, with SeedSigner's own signed answers (psbt-in-vectors)
/// shown as QR parts by the same encoder as SeedSigner's, and a broadcast that only records.
@MainActor
struct SignedSendTests {
    static let server = ServerConfig(url: "ssl://192.168.1.10:50002", trust: .publicCertificate)

    /// What the broadcast was asked to send, and what it answers.
    @MainActor
    final class Recorder {
        var sent: [String] = []
        var answers: [Result<String, BroadcastProblem>]

        init(_ answers: [Result<String, BroadcastProblem>]) { self.answers = answers }

        var broadcast: SignedSend.Broadcast {
            { ready, _ throws(BroadcastProblem) in
                self.sent.append(ready.txid)
                return try self.answers.removeFirst().get()
            }
        }
    }

    static func vector(_ name: String) throws -> SignedPSBTTests.Case {
        try #require(SignedPSBTTests.cases.first { $0.name == name })
    }

    static func draft(_ c: SignedPSBTTests.Case) throws -> PSBTDraft {
        let psbt = try #require(Data(base64Encoded: c.unsigned))
        return PSBTDraft(psbt: psbt, base64: c.unsigned, recipient: "", amount: 0, fee: 0, change: 0,
                         recipientIsOwn: false, inputCount: 1)
    }

    /// Shows the answer to `send` the way the signer does until it is read.
    static func scan(_ c: SignedPSBTTests.Case, into send: SignedSend) throws {
        let encoder = try QRTransport.encoder(for: try #require(Data(base64Encoded: c.signed)))
        for _ in 0..<(encoder.seqLen * 3) {
            send.receive(encoder.nextPart())
            if case .scanning = send.phase { continue }
            return
        }
        Issue.record("never read")
    }

    @Test func aGoodAnswerIsReadyAndSentOnce() async throws {
        let c = try Self.vector("wpkh-two-inputs")
        let recorder = Recorder([.success(c.txid!)])
        let send = SignedSend(draft: try Self.draft(c))
        try Self.scan(c, into: send)
        guard case .ready(let ready) = send.phase else { Issue.record("\(send.phase)"); return }
        #expect(ready.txid == c.txid)
        #expect(recorder.sent.isEmpty)

        await send.send(to: Self.server, via: recorder.broadcast)
        guard case .sent(let txid) = send.phase else { Issue.record("\(send.phase)"); return }
        #expect(txid == c.txid)
        #expect(send.isFinal)

        // Send again once sent: nothing more goes out.
        await send.send(to: Self.server, via: recorder.broadcast)
        #expect(recorder.sent == [c.txid!])
    }

    @Test(arguments: ["other-transaction", "changed-output", "no-signatures", "broken-signature", "finalized-broken-signature",
                      "legacy-0x01", "mixed-0x21-0x01", "tr-sighash-default"])
    func aRefusedAnswerIsNeverSent(name: String) async throws {
        let c = try Self.vector(name)
        let recorder = Recorder([.success("x")])
        let send = SignedSend(draft: try Self.draft(c))
        try Self.scan(c, into: send)
        guard case .refused = send.phase else { Issue.record("\(send.phase)"); return }

        await send.send(to: Self.server, via: recorder.broadcast)
        #expect(recorder.sent.isEmpty)
        guard case .refused = send.phase else { Issue.record("\(send.phase)"); return }
    }

    @Test func anAnswerForAnotherDraftIsRefused() async throws {
        // A good signature, but for the other vector's transaction.
        let recorder = Recorder([.success("x")])
        let send = SignedSend(draft: try Self.draft(try Self.vector("shwpkh")))
        try Self.scan(try Self.vector("wpkh-two-inputs"), into: send)

        guard case .refused(.differentTransaction) = send.phase else { Issue.record("\(send.phase)"); return }
        await send.send(to: Self.server, via: recorder.broadcast)
        #expect(recorder.sent.isEmpty)
    }

    @Test func tryAgainSendsTheSameTransaction() async throws {
        let c = try Self.vector("wpkh-two-inputs")
        let recorder = Recorder([.failure(.outcomeUnknown("connection broke")), .success(c.txid!)])
        let send = SignedSend(draft: try Self.draft(c))
        try Self.scan(c, into: send)

        await send.send(to: Self.server, via: recorder.broadcast)
        guard case .failed(.outcomeUnknown, _) = send.phase else { Issue.record("\(send.phase)"); return }
        #expect(!send.isFinal)

        await send.send(to: Self.server, via: recorder.broadcast)
        guard case .sent = send.phase else { Issue.record("\(send.phase)"); return }
        #expect(recorder.sent == [c.txid!, c.txid!])
    }

    @Test func framesAfterTheAnswerAreIgnored() async throws {
        let c = try Self.vector("wpkh-two-inputs")
        let send = SignedSend(draft: try Self.draft(c))
        try Self.scan(c, into: send)

        // The camera keeps running; another answer must not replace the one shown.
        let other = try QRTransport.encoder(for: try #require(Data(base64Encoded: try Self.vector("legacy-0x01").signed)))
        for _ in 0..<(other.seqLen * 3) { send.receive(other.nextPart()) }
        guard case .ready(let ready) = send.phase else { Issue.record("\(send.phase)"); return }
        #expect(ready.txid == c.txid)
    }

    @Test func framesAfterSendingAreIgnored() async throws {
        let c = try Self.vector("wpkh-two-inputs")
        let recorder = Recorder([.success(c.txid!), .success(c.txid!)])
        let send = SignedSend(draft: try Self.draft(c))
        try Self.scan(c, into: send)
        await send.send(to: Self.server, via: recorder.broadcast)

        // A late frame of the same answer must not bring back Send.
        let encoder = try QRTransport.encoder(for: try #require(Data(base64Encoded: c.signed)))
        for _ in 0..<(encoder.seqLen * 3) { send.receive(encoder.nextPart()) }
        guard case .sent = send.phase else { Issue.record("\(send.phase)"); return }
        await send.send(to: Self.server, via: recorder.broadcast)
        #expect(recorder.sent == [c.txid!])
    }

    @Test func aCodeThatIsNotATransactionIsSaidAndScanningGoesOn() throws {
        let c = try Self.vector("wpkh-two-inputs")
        let send = SignedSend(draft: try Self.draft(c))
        send.receive("ur:crypto-account/oeadcy")
        #expect(send.scanProblem == .notAPSBT)
        guard case .scanning = send.phase else { Issue.record("\(send.phase)"); return }

        try Self.scan(c, into: send)
        #expect(send.scanProblem == nil)
        guard case .ready = send.phase else { Issue.record("\(send.phase)"); return }
    }

    @Test func scanAgainOnlyAfterARefusal() async throws {
        let good = try Self.vector("wpkh-two-inputs")
        let send = SignedSend(draft: try Self.draft(good))
        try Self.scan(try Self.vector("legacy-0x01"), into: send)
        guard case .refused = send.phase else { Issue.record("\(send.phase)"); return }

        send.scanAgain()
        guard case .scanning = send.phase else { Issue.record("\(send.phase)"); return }
        try Self.scan(good, into: send)
        guard case .ready = send.phase else { Issue.record("\(send.phase)"); return }

        // Ready stays ready: a verified answer is not thrown away by Scan again.
        send.scanAgain()
        guard case .ready = send.phase else { Issue.record("\(send.phase)"); return }
    }
}
