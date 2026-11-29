import Foundation
import Testing
@testable import KingletKit

/// Why the server's node refused a transaction, read from its reject reason, so the app can
/// say it in the user's words instead of showing the server's JSON (9 Nov).
struct BroadcastRefusalTests {
    /// What the phone showed on 9 Nov, as electrum-client prints the server's answer.
    static let dust = #"Protocol(errorMessage: "{"code":1,"message":"the transaction was rejected by network rules.\n\ndust-nonanchor\n"}")"#

    @Test(arguments: [
        (dust, BroadcastProblem.Refusal.dust),
        ("the transaction was rejected by network rules.\n\ndust\n", .dust),
        ("the transaction was rejected by network rules.\n\nmin relay fee not met, 100 < 141\n", .feeTooLow),
        ("the transaction was rejected by network rules.\n\nmempool min fee not met, 100 < 300\n", .feeTooLow),
        ("the transaction was rejected by network rules.\n\ninsufficient fee, rejecting replacement abc\n", .replacementFeeTooLow),
        ("the transaction was rejected by network rules.\n\nbad-txns-inputs-missingorspent\n", .alreadySpent),
        ("the transaction was rejected by network rules.\n\ntxn-mempool-conflict\n", .alreadySpent),
    ])
    func knownReasonsAreRecognised(detail: String, refusal: BroadcastProblem.Refusal) {
        #expect(BroadcastProblem.refused(detail).refusal == refusal)
    }

    /// Anything else keeps the node's own reason, without the wrapping around it.
    @Test func anUnknownReasonIsTheNodesOwnLine() {
        let detail = #"Protocol(errorMessage: "{"code":1,"message":"the transaction was rejected by network rules.\n\nscriptpubkey\n"}")"#
        #expect(BroadcastProblem.refused(detail).refusal == .other("scriptpubkey"))
        #expect(BroadcastProblem.refused("something else").refusal == .other("something else"))
    }

    @Test func onlyARefusalHasOne() {
        #expect(BroadcastProblem.txidMismatch("x").refusal == nil)
        #expect(BroadcastProblem.outcomeUnknown("x").refusal == nil)
    }
}
