import Testing
@testable import KingletKit

struct ScannedAddressTests {
    static let segwit = "bc1qc6ccyhv8lcgggfqp6vwr3jfrwyj5a4wd33dwka"
    static let taproot = "bc1p655uth6zecdn9qwfdyj7afd4xf5rer7ej02u5zh5dqx4l7lc5x5q4m6ylv"

    @Test func plainAddress() {
        #expect(ScannedAddress(Self.segwit) == ScannedAddress(address: Self.segwit, askedAmount: false))
        #expect(ScannedAddress(" \(Self.taproot)\n")?.address == Self.taproot)
    }

    /// Wallets put bech32 in upper case for a denser QR code.
    @Test func upperCaseBech32() {
        #expect(ScannedAddress(Self.segwit.uppercased())?.address == Self.segwit)
        #expect(ScannedAddress("BITCOIN:" + Self.taproot.uppercased())?.address == Self.taproot)
    }

    /// BIP21: the address, and an amount that is a plain decimal.
    @Test func paymentURI() {
        #expect(ScannedAddress("bitcoin:\(Self.segwit)") == ScannedAddress(address: Self.segwit, askedAmount: false))
        #expect(ScannedAddress("bitcoin:\(Self.segwit)?label=Shop&amount=0.001")
            == ScannedAddress(address: Self.segwit, askedAmount: true, amount: 100_000))
        #expect(ScannedAddress("bitcoin:\(Self.segwit)?label=Shop")?.askedAmount == false)
    }

    @Test(arguments: [("1", 100_000_000), ("20.3", 2_030_000_000), (".5", 50_000_000), ("0.00000001", 1 as UInt64),
                      ("99999999.99999999", 9_999_999_999_999_999)])
    func anAmountIsRead(text: String, sats: UInt64) {
        #expect(ScannedAddress("bitcoin:\(Self.segwit)?amount=\(text)")?.amount == sats)
    }

    /// Asked for, so the user is told, but never guessed at.
    @Test(arguments: ["0", "", ".", "0,5", "1e3", "-1", "+1", "0.123456789", "123456789", "1 000", "0%2E5", "٣",
                      "0.5&amount=0.6", "0.5&req-pay=1", "0.5&REQ-pay=1"])
    func anAmountIsNotGuessed(text: String) {
        let scanned = ScannedAddress("bitcoin:\(Self.segwit)?amount=\(text)")
        #expect(scanned?.address == Self.segwit)
        #expect(scanned?.askedAmount == true)
        #expect(scanned?.amount == nil)
    }

    @Test func theAmountShowsAsTyped() {
        #expect(XBTAmount.fieldText(100_000, in: .xbt, decimalSeparator: ",") == "0,00\u{00A0}100\u{00A0}000")
        #expect(XBTAmount.fieldText(1_234_567, in: .sats) == "1\u{00A0}234\u{00A0}567")
        for sats: UInt64 in [1, 999, 100_000, 100_000_000, 9_999_999_999_999_999] {
            for unit in AmountUnit.allCases {
                #expect(XBTAmount.fieldText(sats, in: unit).flatMap { XBTAmount.parse($0, in: unit) } == sats)
            }
        }
    }

    @Test(arguments: ["", "hello", "bitcoin:", "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx",
                      "lightning:lnbc1", "UR:CRYPTO-PSBT/1-2/LPADAOCF",
                      // One character changed: the checksum fails.
                      "bc1qc6ccyhv8lcgggfqp6vwr3jfrwyj5a4wd33dwkb"])
    func notAnAddress(_ text: String) {
        #expect(ScannedAddress(text) == nil)
    }
}
