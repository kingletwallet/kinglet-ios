import BlakeUR
import Foundation
import Testing
@testable import KingletKit

/// Reading the signer's answer frame by frame. The parts come from QRTransport's encoder,
/// which blake-bdk/qr/diff shows to be identical to SeedSigner's own.
struct PSBTScannerTests {
    static let signed = Data(base64Encoded: SignedPSBTTests.cases.first { $0.name == "wpkh-two-inputs" }!.signed)!

    @Test(arguments: [QRTransport.fragmentSizes.low, QRTransport.fragmentSizes.medium, QRTransport.fragmentSizes.high])
    func animatedAnswerIsRead(fragment: Int) throws {
        let encoder = try QRTransport.encoder(for: Self.signed, maxFragmentLen: fragment)
        let scanner = PSBTScanner()
        var state = PSBTScanner.State.scanning(progress: nil)
        for _ in 0..<(encoder.seqLen * 3) {
            state = scanner.receive(encoder.nextPart())
            if case .done = state { break }
        }
        #expect(state == .done(.psbt(Self.signed)))
        #expect(scanner.problem == nil)
    }

    @Test func otherCodesInBetweenAreIgnored() throws {
        let encoder = try QRTransport.encoder(for: Self.signed)
        let scanner = PSBTScanner()
        var state = PSBTScanner.State.scanning(progress: nil)
        for _ in 0..<(encoder.seqLen * 3) {
            scanner.receive("bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu")
            state = scanner.receive(encoder.nextPart())
            if case .done = state { break }
        }
        #expect(state == .done(.psbt(Self.signed)))
    }

    @Test func aWalletExportIsNotAPSBT() throws {
        let ur = try UR(type: "crypto-account", bytes: Data([1, 2, 3]))
        let scanner = PSBTScanner()
        let state = scanner.receive(UREncoder.encode(ur))
        #expect(state == .scanning(progress: nil))
        #expect(scanner.problem == .notAPSBT)
    }

    @Test func aBrokenPartIsSkipped() throws {
        let encoder = try QRTransport.encoder(for: Self.signed, maxFragmentLen: QRTransport.fragmentSizes.low)
        let scanner = PSBTScanner()
        var part = encoder.nextPart()
        part.removeLast(4)
        scanner.receive(part)
        var state = PSBTScanner.State.scanning(progress: nil)
        for _ in 0..<(encoder.seqLen * 3) {
            state = scanner.receive(encoder.nextPart())
            if case .done = state { break }
        }
        #expect(state == .done(.psbt(Self.signed)))
    }
}
