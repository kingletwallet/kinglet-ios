import Testing
@testable import KingletKit

/// Electrum reports fee rates in BTC per kB (blockchain.relayfee, blockchain.estimatefee).
struct FeeInfoTests {
    @Test(arguments: [
        (0.001, SatPerVB(100)),   // Knots minrelaytxfee 0.001 = 100 sat/vB
        (0.00001, 1),
        (0.000011, 1.1),
        (0.0000101, 1.1),         // rounded up: never below what the node relays
        (0.0000001, 0.1),
    ])
    func btcPerKilobyteRoundsUpToATenth(btcPerKb: Double, rate: SatPerVB) {
        #expect(FeeInfo.satPerVbyte(btcPerKb: btcPerKb) == rate)
    }

    /// An estimate is rounded to the nearest tenth: Knots said 1.007 sat/vB on 21 Oct, and
    /// rounding up offered a faster choice that was not one. In the flood of 1.00 sat/vB on
    /// 5 Nov it said 1.25 and 1.08, which must stay above the flood.
    @Test(arguments: [
        (0.00001007, SatPerVB(1)),
        (0.0000125, 1.3),
        (0.0000108, 1.1),
        (0.00001449, 1.4),
        (0.0000145, 1.5),
        (0.0000001, 0.1),         // never 0
    ])
    func estimatesRoundToTheNearestTenth(btcPerKb: Double, rate: SatPerVB) {
        #expect(FeeInfo.estimateSatPerVbyte(btcPerKb: btcPerKb) == rate)
    }

    @Test(arguments: [-1.0, 0, .nan, .infinity])
    func unknownEstimatesAreNil(btcPerKb: Double) {
        #expect(FeeInfo.satPerVbyte(btcPerKb: btcPerKb) == nil)
    }
}

/// The choices offered instead of a number field.
struct FeeChoiceTests {
    @Test func equalEstimatesAreOneChoiceUnderTheShortestTarget() {
        let info = FeeInfo(minimum: 1, suggested: 1, fast: 1, slow: 1)
        #expect(info.choices() == [FeeInfo.Choice(name: "Fast", rate: 1, blocks: 2)])
        #expect(info.preferred().rate == 1)
    }

    @Test func distinctEstimatesAreOfferedFastestFirst() {
        let info = FeeInfo(minimum: 1, suggested: 5, fast: 12, slow: 2)
        #expect(info.choices().map(\.rate) == [12, 5, 2])
        #expect(info.preferred().name == "Normal")
    }

    @Test func aFloorLiftsAndMergesChoices() {
        // A speed up that must pay at least 6: Normal and Slow both become 6, offered once.
        let info = FeeInfo(minimum: 1, suggested: 5, fast: 12, slow: 2)
        #expect(info.choices(atLeast: 6).map(\.rate) == [12, 6])
        #expect(info.preferred(atLeast: 6).rate == 6)
        #expect(info.choices(atLeast: 20).map(\.rate) == [20])
    }

    @Test func tenthsAreChoicesOfTheirOwn() {
        let info = FeeInfo(minimum: 1, suggested: 1.1, fast: 1.3, slow: 1)
        #expect(info.choices().map(\.rate) == [1.3, 1.1, 1])
        #expect(info.preferred().rate == 1.1)
    }

    @Test func withoutEstimatesOnlyTheMinimum() {
        let info = FeeInfo(minimum: 1, suggested: nil)
        #expect(info.choices() == [FeeInfo.Choice(name: "Minimum", rate: 1, blocks: nil)])
        #expect(info.choices(atLeast: 3).map(\.rate) == [3])
        #expect(info.preferred(atLeast: 3).rate == 3)
    }

    /// A server decides these numbers. A Double past UInt64 is a trap, not a rounding.
    @Test func anEstimateThatCannotBeRightIsNoEstimate() {
        for rate in [1e300, 184_467_440_737, 21_000_000.01, .infinity, .nan, -1, 0] {
            #expect(FeeInfo.satPerVbyte(btcPerKb: rate) == nil)
            #expect(FeeInfo.estimateSatPerVbyte(btcPerKb: rate) == nil)
        }
        #expect(FeeInfo.satPerVbyte(btcPerKb: 21_000_000) == 2_100_000_000_000)
    }
}

/// The rate as typed and shown.
struct SatPerVBTests {
    @Test(arguments: [
        ("1,3", SatPerVB?.some(1.3)), ("1.3", 1.3), (" 2 ", 2), ("0", 0), ("1.", 1), (",5", 0.5),
        ("12,0", 12), ("1,25", nil), ("1,2,3", nil), (",", nil), ("", nil), ("abc", nil), ("-1", nil),
        ("1e3", nil), ("12345678", nil),
    ])
    func parsesAtMostOneDecimal(text: String, rate: SatPerVB?) {
        #expect(SatPerVB(text) == rate)
    }

    @Test func wholeRatesHaveNoDecimal() {
        #expect(SatPerVB(1.3).formatted(decimalSeparator: ",") == "1,3")
        #expect(SatPerVB(2).formatted(decimalSeparator: ",") == "2")
        #expect(SatPerVB(0.5).description == "0.5")
        #expect(SatPerVB(SatPerVB(1.3).formatted(decimalSeparator: ",")) == SatPerVB(1.3))
    }

    @Test func aTenthIs25SatPer1000WeightUnits() throws {
        #expect(SatPerVB(1.3).satPerKwu == 325)
        #expect(try SatPerVB(1).bdk().toSatPerKwu() == 250)
    }

    /// The most a server's rate can be (21 000 000 BTC/kB) is past it too.
    @Test func aRateBDKCannotMultiplyIsRefused() {
        #expect(throws: SendProblem.self) { try SatPerVB(tenths: SatPerVB.mostForBDK.tenths + 1).bdk() }
        #expect(FeeInfo.satPerVbyte(btcPerKb: 21_000_000)! > SatPerVB.mostForBDK)
    }
}

extension SatPerVB {
    /// A tenth of a sat/vB less: the closest rate below this one.
    var tenthLess: SatPerVB { SatPerVB(tenths: tenths - 1) }
}
