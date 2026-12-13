import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// The wallet export vectors of blake-bdk/import-qr/make_vectors.py: QR frames made by
/// SeedSigner's own encoders, by urtypes the way Shrike builds its crypto-output, and by
/// Coinkite's BBQr reference; expected addresses derived with embit (and equal to the
/// BIP44/49/84/86 test vectors). Key: the BIP39 test mnemonic, never a real wallet.
struct WalletQRScannerTests {
    struct Vectors: Decodable {
        let cases: [Case]
    }
    struct Case: Decodable, CustomTestStringConvertible {
        let name: String
        let frames: [String]
        let expect: Expect?
        let accounts: [Expect]?
        let refuse: String?
        var testDescription: String { name }
    }
    struct Expect: Decodable {
        let scriptType: String
        /// Nil for a watch-only wallet, imported without key origin.
        let fingerprint: String?
        let receive0: String
        let change0: String
    }

    static let vectors: [Case] = {
        guard let url = Bundle.module.url(forResource: "import-vectors", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let v = try? JSONDecoder().decode(Vectors.self, from: data)
        else { return [] }
        return v.cases
    }()

    @Test func vectorsAreLoaded() {
        #expect(Self.vectors.count == 110)
    }

    static func scanner(_ frames: [String]) -> WalletQRScanner {
        let scanner = WalletQRScanner()
        for frame in frames {
            if case .scanning = scanner.receive(frame) { continue }
            break
        }
        return scanner
    }

    static func scan(_ frames: [String]) -> WalletQRScanner.State { scanner(frames).state }

    static func check(_ d: WalletDescriptors, _ expect: Expect) throws {
        #expect(d.scriptType.rawValue == expect.scriptType)
        #expect(d.fingerprint == expect.fingerprint)
        let engine = try WalletEngine.inMemory(d)
        #expect(engine.receiveAddress(index: 0) == expect.receive0)
        #expect("\(engine.wallet.peekAddress(keychain: .internal, index: 0).address)" == expect.change0)
    }

    @Test(arguments: vectors.filter { $0.expect != nil })
    func exportIsImported(_ c: Case) throws {
        let expect = try #require(c.expect)
        guard case .found(let d) = Self.scan(c.frames) else {
            Issue.record("\(c.name): \(Self.scan(c.frames)) \(String(describing: Self.scanner(c.frames).problem))")
            return
        }
        try Self.check(d, expect)
    }

    @Test(arguments: vectors.filter { $0.accounts != nil })
    func accountExportGivesEveryAccount(_ c: Case) throws {
        let expected = try #require(c.accounts)
        guard case .foundAccounts(let list) = Self.scan(c.frames) else {
            Issue.record("\(c.name): \(Self.scan(c.frames)) \(String(describing: Self.scanner(c.frames).problem))")
            return
        }
        try #require(list.count == expected.count)
        for (d, e) in zip(list, expected) { try Self.check(d, e) }
    }

    @Test(arguments: vectors.filter { $0.refuse != nil })
    func badExportIsRefused(_ c: Case) {
        let scanner = Self.scanner(c.frames)
        guard case .scanning = scanner.state, let problem = scanner.problem else {
            Issue.record("\(c.name): not refused, \(scanner.state)")
            return
        }
        #expect(problem.reason == c.refuse, "\(c.name)")
    }

    /// The same text pasted gives the same wallet as scanned.
    @Test(arguments: vectors.filter { $0.expect != nil && $0.frames.count == 1 && !$0.frames[0].hasPrefix("B$") && !$0.frames[0].lowercased().hasPrefix("ur:") })
    func pastedTextIsImported(_ c: Case) throws {
        let d = try DescriptorImport.parse(c.frames[0])
        #expect(d.fingerprint == c.expect?.fingerprint)
        #expect(d.scriptType.rawValue == c.expect?.scriptType)
    }

    @Test func unrelatedQRDoesNotFinish() {
        let scanner = WalletQRScanner()
        scanner.receive("UR:CRYPTO-ACCOUNT/1-11/LPADBDCSJKCYKPBWWMSSGROEADCYJKSKTNBKAOLYTAADIYHLJNGD")
        guard case .scanning = scanner.state, scanner.problem == nil else {
            Issue.record("one part of eleven cannot finish or fail")
            return
        }
    }
}

extension WalletQRScanner.Problem {
    /// The reason names used by make_vectors.py.
    var reason: String {
        switch self {
        case .descriptor(let p):
            switch p {
            case .empty: "empty"
            case .containsPrivateKey: "containsPrivateKey"
            case .missingOrigin: "missingOrigin"
            case .unsupportedType: "unsupportedType"
            case .notAWalletPair: "notAWalletPair"
            case .scriptTypeMismatch: "scriptTypeMismatch"
            case .ambiguousScriptType: "ambiguousScriptType"
            case .testnet: "testnet"
            case .invalid: "invalid"
            }
        case .notAWallet: "notAWallet"
        case .severalWallets: "severalWallets"
        case .corruptQR: "corruptQR"
        }
    }
}
