import BitcoinDevKit
import Foundation

/// A fee rate in sat/vB, to a tenth. Whole sat/vB were too coarse (fee log 31 Oct–8 Nov):
/// in a flood of 1.00 sat/vB the node estimated 1.25, and rounded to 1 the payment queued
/// with the flood, while 1.5 rounded to 2 paid double for nothing.
public struct SatPerVB: Comparable, Hashable, Sendable, CustomStringConvertible,
    ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral {
    public let tenths: UInt64

    public init(tenths: UInt64) { self.tenths = tenths }

    /// Whole sat/vB.
    public init(integerLiteral value: UInt64) { tenths = value * 10 }

    /// To the nearest tenth: for tests and previews, never for a server's number.
    public init(floatLiteral value: Double) { tenths = UInt64((value * 10).rounded()) }

    /// Sat per 1 000 weight units, BDK's own unit: a tenth is exactly 25, so nothing is lost.
    var satPerKwu: UInt64 { tenths * 25 }

    /// The highest rate BDK is given: its fee times a whole block's weight (4 000 000) still
    /// fits in UInt64. Above it BDK's multiplication overflows, and it then built a
    /// transaction with no fee at all (8 Nov), so such a rate is refused before BDK.
    static let mostForBDK = SatPerVB(tenths: UInt64.max / 4_000_000 / 25)

    /// For BDK's builders, which take the fee from the weight rounded up, so a transaction
    /// never pays less than this rate.
    func bdk() throws(SendProblem) -> FeeRate {
        guard self <= Self.mostForBDK else { throw .other("A fee rate of \(self) sat/vB is more than any transaction can pay.") }
        return FeeRate.fromSatPerKwu(satKwu: satPerKwu)
    }

    /// The rate as the user reads it: "1,3" in Sweden, and whole rates without a decimal ("2").
    public func formatted(decimalSeparator: String = XBTAmount.decimalSeparator) -> String {
        tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10)\(decimalSeparator)\(tenths % 10)"
    }

    /// "1.3", for logs and tests.
    public var description: String { formatted(decimalSeparator: ".") }

    /// The fee rate field's text: digits with at most one decimal, "," or "." before it, and
    /// spaces ignored. Nil for anything else, so "1,25" is refused rather than rounded.
    public init?(_ text: String) {
        let t = text.filter { !$0.isWhitespace }.replacing(",", with: ".")
        guard t.contains(where: \.isNumber),
              let match = t.wholeMatch(of: /([0-9]{0,7})(?:\.([0-9]?))?/) else { return nil }
        tenths = (UInt64(match.1) ?? 0) * 10 + (UInt64(match.2 ?? "") ?? 0)
    }

    public static func < (lhs: SatPerVB, rhs: SatPerVB) -> Bool { lhs.tenths < rhs.tenths }
}
