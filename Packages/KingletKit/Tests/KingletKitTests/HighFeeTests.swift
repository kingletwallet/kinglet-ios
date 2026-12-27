import Testing
@testable import KingletKit

/// Review's fee warning: Electrum's limits, 5% of the amount and 600 sat/vB (27 Dec).
struct HighFeeTests {
    @Test func anOrdinaryFeeSaysNothing() {
        #expect(HighFee.check(amount: 10_000_000, fee: 282, feeRate: 2) == nil)
    }

    @Test func fivePercentIsTheLimit() {
        #expect(HighFee.check(amount: 20_000, fee: 1_000, feeRate: 7) == nil)
        #expect(HighFee.check(amount: 20_000, fee: 1_001, feeRate: 7) == .share(percent: 5))
        #expect(HighFee.check(amount: 20_000, fee: 1_410, feeRate: 10) == .share(percent: 7))
        #expect(HighFee.check(amount: 20_000, fee: 20_000, feeRate: 10) == .share(percent: 100))
    }

    /// What a server that suggests 100 000 sat/vB leads to.
    @Test func aFeeAboveTheAmountSaysSo() {
        #expect(HighFee.check(amount: 10_000_000, fee: 14_100_000, feeRate: 100_000) == .moreThanAmount)
        #expect(HighFee.check(amount: 0, fee: 1, feeRate: nil) == .moreThanAmount)
    }

    @Test func aHighRateBesideALargeAmount() {
        #expect(HighFee.check(amount: 50_000_000, fee: 600 * 141, feeRate: 600) == nil)
        #expect(HighFee.check(amount: 50_000_000, fee: 98_700, feeRate: 700) == .rate(700))
        #expect(HighFee.check(amount: 50_000_000, fee: 98_700, feeRate: nil) == nil)
    }

    /// The share comes first when both are over.
    @Test func theShareBeforeTheRate() {
        #expect(HighFee.check(amount: 20_000, fee: 2_000, feeRate: 700) == .share(percent: 10))
    }

    @Test func hugeNumbersDoNotOverflow() {
        #expect(HighFee.check(amount: .max, fee: .max / 10, feeRate: nil) == .share(percent: 10))
        #expect(HighFee.check(amount: .max, fee: 1, feeRate: nil) == nil)
    }
}
