import Foundation

/// A fee that Review warns about before the user signs. The limits are Electrum's
/// (fee_policy.py): more than 5% of the amount, or more than 600 sat/vB. Neither comes from
/// the server, so a server that suggests a fee far too high cannot move them. The warning
/// stops nothing (decision 27 Dec).
public enum HighFee: Equatable, Sendable {
    /// The fee is more than the amount.
    case moreThanAmount
    /// The fee is this many percent of the amount, rounded down.
    case share(percent: UInt64)
    /// The fee rate alone is high, for an amount the fee is small beside.
    case rate(SatPerVB)

    /// More than this share of the amount, in percent.
    public static let shareLimit: UInt64 = 5
    /// More than this rate.
    public static let rateLimit: SatPerVB = 600

    /// The warning for a fee beside an amount, or nil. The share comes first, as that is
    /// what the fee costs.
    public static func check(amount: UInt64, fee: UInt64, feeRate: SatPerVB?) -> HighFee? {
        if fee > amount { return .moreThanAmount }
        // fee <= amount from here. More than 5% is fee * 20 > amount; a product that
        // overflows belongs to a fee far beyond any real amount.
        let (twenty, overflow) = fee.multipliedReportingOverflow(by: 100 / shareLimit)
        if overflow || twenty > amount {
            let (hundred, big) = fee.multipliedReportingOverflow(by: 100)
            return .share(percent: big ? fee / (amount / 100) : hundred / amount)
        }
        if let feeRate, feeRate > rateLimit { return .rate(feeRate) }
        return nil
    }
}

extension PSBTDraft {
    /// Review's warning about the fee, or nil.
    public var highFee: HighFee? { HighFee.check(amount: amount, fee: fee, feeRate: feeRate) }
}
