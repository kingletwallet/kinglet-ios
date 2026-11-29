import Foundation
import Testing
@testable import KingletKit

/// BBQr to and from Coldcard Q, from blake-bdk/bbqr/make_vectors.py: the Q's own bbqr.py
/// (cc-firmware 1.5.3QU) splits the app's PSBTs at the app's capacities and reads them back,
/// and splits final transactions the way the Q shows them.
struct BBQrTests {
    struct Vector: Decodable, CustomTestStringConvertible {
        let name: String
        let capacity: Int?
        let data: String
        let frames: [String]
        var testDescription: String { name }
        var bytes: Data { PSBTScanner.hex(data) ?? Data(hexPairs: data) }
    }

    struct File: Decodable {
        let out: [Vector]
        let `in`: [Vector]
    }

    static let file: File? = {
        guard let url = Bundle.module.url(forResource: "bbqr-vectors", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(File.self, from: data)
    }()
    static let out = file?.out ?? []
    static let shown = file?.in ?? []

    @Test func allVectorsAreLoaded() {
        #expect(Self.out.count == 24)
        #expect(Self.shown.count == 6)
    }

    @Test func densitiesAreTheVectorsCapacities() {
        #expect(Set(Self.out.compactMap(\.capacity)) == [BBQr.capacity.low, BBQr.capacity.medium, BBQr.capacity.high])
    }

    /// The app's frames are exactly the Q's own split of the same file.
    @Test(arguments: out)
    func framesAreTheQsOwn(v: Vector) throws {
        let frames = try BBQr.frames(fileType: "P", data: v.bytes, maxChars: #require(v.capacity))
        #expect(frames == v.frames)
    }

    /// What the Q shows, in any order and with repeats, is read as the transaction.
    @Test(arguments: shown)
    func qsAnswerIsRead(v: Vector) {
        let scanner = PSBTScanner()
        var state = PSBTScanner.State.scanning(progress: nil)
        for frame in v.frames.reversed() + v.frames {
            state = scanner.receive(frame)
            if case .done = state { break }
        }
        #expect(state == .done(.transaction(v.bytes)))
        #expect(scanner.problem == nil)
    }

    @Test func aPSBTInBBQrIsAPSBT() throws {
        let v = try #require(Self.out.first { $0.name == "wpkh-two-inputs-low" })
        let scanner = PSBTScanner()
        var state = PSBTScanner.State.scanning(progress: nil)
        for frame in v.frames { state = scanner.receive(frame) }
        #expect(state == .done(.psbt(v.bytes)))
    }

    @Test func progressCountsParts() throws {
        let v = try #require(Self.shown.first { $0.frames.count > 2 })
        let scanner = PSBTScanner()
        #expect(scanner.receive(v.frames[0]) == .scanning(progress: 1 / Double(v.frames.count)))
    }

    @Test func otherFileTypesAreNotAnswers() throws {
        let frames = try BBQr.frames(fileType: "U", data: Data("wpkh(...)".utf8), maxChars: BBQr.capacity.high)
        let scanner = PSBTScanner()
        #expect(scanner.receive(frames[0]) == .scanning(progress: nil))
        #expect(scanner.problem == .notAPSBT)
    }

    /// The signer switches to another code halfway: the new series is read from its start.
    @Test func anotherSeriesStartsOver() throws {
        let first = try #require(Self.out.first { $0.name == "blob-3000-low" })
        let v = try #require(Self.shown.first { $0.frames.count > 2 })
        let scanner = PSBTScanner()
        scanner.receive(first.frames[0])
        var state = PSBTScanner.State.scanning(progress: nil)
        for frame in v.frames { state = scanner.receive(frame) }
        #expect(state == .done(.transaction(v.bytes)))
    }

    @Test func aBrokenFrameIsReportedAndSkipped() throws {
        let v = try #require(Self.shown.first { $0.frames.count > 2 })
        let scanner = PSBTScanner()
        scanner.receive("B$2T" + v.frames[0].dropFirst(4).dropLast(3) + "1")
        #expect(scanner.problem == .corruptQR)
        var state = PSBTScanner.State.scanning(progress: nil)
        for frame in v.frames { state = scanner.receive(frame) }
        #expect(state == .done(.transaction(v.bytes)))
    }

    @Test func hexBelowATransactionIsIgnored() {
        let scanner = PSBTScanner()
        // A txid, which the Q also offers as a QR code.
        #expect(scanner.receive(String(repeating: "AB", count: 32)) == .scanning(progress: nil))
        #expect(scanner.problem == nil)
    }

    @Test func hexPSBTIsAPSBT() throws {
        let c = try #require(SignedPSBTTests.cases.first { $0.name == "wpkh-two-inputs" })
        let signed = try #require(Data(base64Encoded: c.signed))
        let scanner = PSBTScanner()
        #expect(scanner.receive(signed.map { String(format: "%02X", $0) }.joined()) == .done(.psbt(signed)))
    }

    @Test func tooManyPartsIsRefused() {
        #expect(throws: BBQr.Failure.tooLarge) {
            try BBQr.frames(fileType: "P", data: Data(count: 60_000), maxChars: 16)
        }
    }
}

private extension Data {
    init(hexPairs: String) {
        self.init(stride(from: 0, to: hexPairs.count, by: 2).map {
            let start = hexPairs.index(hexPairs.startIndex, offsetBy: $0)
            return UInt8(hexPairs[start..<hexPairs.index(start, offsetBy: 2)], radix: 16)!
        })
    }
}
