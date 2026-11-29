import Foundation
import Testing
@testable import KingletKit

struct XBTAmountTests {
    @Test(arguments: [
        ("1", UInt64(100_000_000)), ("0.00000001", 1), ("0.0123", 1_230_000), ("0,5", 50_000_000),
        ("12345678.12345678", 1_234_567_812_345_678), (" 0.1 ", 10_000_000), ("2.", 200_000_000),
        // No leading zero, as typed on a Swedish keypad.
        (".5", 50_000_000), (",000003", 300), ("0,000003", 300),
        // Grouped as Kinglet shows amounts, or with thousands spaces.
        ("0.00 001 172", 1_172), ("0.00\u{202F}001\u{202F}172", 1_172), ("0.00\u{00A0}001\u{00A0}172", 1_172), ("10 000 000", 1_000_000_000_000_000),
    ])
    func parsesDecimalXBT(text: String, sats: UInt64) {
        #expect(XBTAmount.parse(text) == sats)
    }

    @Test(arguments: ["", "0", "0.0", ".", ",", "1.123456789", "-1", "1e3", "abc", "123456789", "1,000.5", "1..5"])
    func refusesAnythingElse(text: String) {
        #expect(XBTAmount.parse(text) == nil)
    }

    /// Grouped from the right in threes, so the last six digits read as sats: 0.00 001 172 is
    /// 1 172 sats, the number SeedSigner shows.
    @Test(arguments: [(UInt64(0), "0 XBT"), (1, "0.00 000 001 XBT"), (1_172, "0.00 001 172 XBT"),
                      (3_957_733, "0.03 957 733 XBT"), (100_000_000, "1.00 000 000 XBT"),
                      (1_000_000_000_000_000, "10 000 000.00 000 000 XBT")])
    func formatsGroupedSoSatsRead(sats: UInt64, text: String) {
        #expect(XBTAmount.format(sats, decimalSeparator: ".").replacing("\u{00A0}", with: " ") == text)
    }

    /// The phone's decimal separator; the groups stay spaces.
    @Test func formatsWithTheRegionsDecimalSeparator() {
        #expect(XBTAmount.format(1_172, decimalSeparator: ",").replacing("\u{00A0}", with: " ") == "0,00 001 172 XBT")
        #expect(XBTAmount.parse(XBTAmount.format(1_172, decimalSeparator: ",")) == nil)  // " XBT" is not an amount
        #expect(XBTAmount.parse(String(XBTAmount.format(1_172, decimalSeparator: ",").dropLast(4))) == 1_172)
    }

    @Test(arguments: [(UInt64(1), "1 sat"), (300, "300 sats"), (1_172, "1 172 sats"), (21_000_000, "21 000 000 sats")])
    func formatsSats(sats: UInt64, text: String) {
        #expect(XBTAmount.formatSats(sats).replacing("\u{00A0}", with: " ") == text)
    }
}

/// The amount field groups as it is typed, like the rest of the app: thousands in the whole
/// part, and the decimals 2 + 3 + 3 from the separator, so eight of them end as sats.
struct XBTAmountTypingTests {
    @Test(arguments: [
        ("", ""), ("1", "1"), ("10000", "10 000"), ("10000000", "10 000 000"),
        ("0,", "0,"), ("0,000003", "0,00 000 3"), ("0,00000300", "0,00 000 300"), (",000003", ",00 000 3"),
        ("0.00001172", "0.00 001 172"), ("1000.5", "1 000.5"),
        // Already grouped text, as the field holds it, groups the same.
        ("10 0000", "100 000"), ("0,00 000 3001", nil),
    ])
    func groupsAsTyped(text: String, grouped: String?) {
        #expect(XBTAmount.typing(text)?.replacing("\u{00A0}", with: " ") == grouped)
    }

    @Test(arguments: ["a", "1,2,3", "1.2,3", "123456789", "0,123456789", "-1"])
    func refusesWhatCannotBeAnAmount(text: String) {
        #expect(XBTAmount.typing(text) == nil)
    }

    /// A pasted "." shows as the region's separator, like every other amount.
    @Test func takesTheRegionsSeparatorWhenGiven() {
        #expect(XBTAmount.typing("0.000003", decimalSeparator: ",")?.replacing("\u{00A0}", with: " ") == "0,00 000 3")
        #expect(XBTAmount.typing("10000", decimalSeparator: ",")?.replacing("\u{00A0}", with: " ") == "10 000")
    }

    /// What the field shows reads back as the same amount.
    @Test func groupedTextParses() {
        #expect(XBTAmount.parse(XBTAmount.typing("0,00000300")!) == 300)
        #expect(XBTAmount.parse(XBTAmount.typing("10000")!) == 1_000_000_000_000)
    }
}

/// Sats as a unit (db-35): whole numbers, so nothing typed for XBT can pass as sats.
struct SatsUnitTests {
    @Test(arguments: [("1", UInt64(1)), ("1172", 1_172), ("1 172", 1_172), ("1\u{00A0}234\u{00A0}567", 1_234_567),
                      ("9999999999999999", 9_999_999_999_999_999), (" 21 ", 21)])
    func parsesWholeSats(text: String, sats: UInt64) {
        #expect(XBTAmount.parse(text, in: .sats) == sats)
    }

    /// Above all an XBT amount: "0,5" or "0.00001172" must never become 5 or 1 172 sats.
    @Test(arguments: ["", "0", "000", "0,5", "0.5", "0.00001172", "1,000", "1.000", "1e3", "-1", "abc",
                      "1 172 sats", "10000000000000000", "١٢٣"])
    func refusesAnythingButWholeSats(text: String) {
        #expect(XBTAmount.parse(text, in: .sats) == nil)
    }

    @Test(arguments: [("", ""), ("1", "1"), ("1172", "1 172"), ("1234567", "1 234 567"), ("1 23", "123"),
                      ("0", "0")])
    func groupsAsTyped(text: String, grouped: String) {
        #expect(XBTAmount.typing(text, in: .sats)?.replacing("\u{00A0}", with: " ") == grouped)
    }

    @Test(arguments: ["1,", "1.", "0,5", "01", "00", "a", "-1", "12345678901234567"])
    func refusesKeystrokesThatCannotBeSats(text: String) {
        #expect(XBTAmount.typing(text, in: .sats) == nil)
    }

    /// What the field shows reads back as the same amount, in both units.
    @Test(arguments: [UInt64(1), 546, 1_172, 1_234_567, 100_000_000, 2_100_000_000_000_000])
    func eachUnitReadsBackItsOwnText(sats: UInt64) {
        let asSats = XBTAmount.typing(String(sats), in: .sats)!
        #expect(XBTAmount.parse(asSats, in: .sats) == sats)
        let asXBT = String(XBTAmount.format(sats, decimalSeparator: ",").dropLast(4))
        #expect(XBTAmount.parse(asXBT, in: .xbt) == sats)
        // The other unit's text is refused or a different amount, never silently the same.
        #expect(XBTAmount.parse(asXBT, in: .sats) == nil)
    }

    @Test func showsTheChosenUnit() {
        #expect(XBTAmount.string(1_172, in: .sats).replacing("\u{00A0}", with: " ") == "1 172 sats")
        #expect(XBTAmount.string(1_172, in: .xbt) == XBTAmount.format(1_172))
        #expect(XBTAmount.string(1, in: .sats) == "1 sat")
    }

    /// Its own defaults: the standard ones are shared with tests running alongside.
    @Test func unitIsReadFromSettings() throws {
        let name = "SatsUnitTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AmountUnit.stored(in: defaults) == .xbt)
        defaults.set("sats", forKey: AmountUnit.key)
        #expect(AmountUnit.stored(in: defaults) == .sats)
        defaults.set("nonsense", forKey: AmountUnit.key)
        #expect(AmountUnit.stored(in: defaults) == .xbt)
    }
}
