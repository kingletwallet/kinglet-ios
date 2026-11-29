import Foundation
import Testing
@testable import KingletKit

struct CorpusSelfCheckTests {
    private func corpus(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    @Test(arguments: [QRTransport.fragmentSizes.low, QRTransport.fragmentSizes.medium, QRTransport.fragmentSizes.high])
    func realCorpusIsAllRight(fragmentLen: Int) throws {
        let report = CorpusSelfCheck.run(corpusJSON: try corpus("psbt-korpus"), maxFragmentLen: fragmentLen)
        #expect(report.total == 32)
        #expect(report.right == 32, "\(report.lines.filter { $0.hasPrefix("FAIL") })")
    }

    @Test func redCorpusFlagsExactlyTheTwoAlteredCases() throws {
        let report = CorpusSelfCheck.run(corpusJSON: try corpus("psbt-korpus-red"))
        let failing = report.lines.filter { $0.hasPrefix("FAIL") }.map { $0.split(separator: " ")[1] }
        #expect(report.right == 30)
        #expect(failing == ["wpkh-2", "tr-1"])
    }
}
