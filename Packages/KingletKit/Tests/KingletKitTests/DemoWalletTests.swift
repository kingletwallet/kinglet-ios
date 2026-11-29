import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// The demo wallet: a believable wallet with no server, no network and no way to send.
struct DemoWalletTests {
    @Test func holdsConfirmedSpendableCoinsAtOnce() throws {
        let demo = try DemoWallet()
        let snapshot = demo.snapshot()
        #expect(snapshot.syncedHeight != nil)
        #expect(snapshot.balance == Balance(spendable: 80_000_000))
        #expect(snapshot.coins.count == 2)
        #expect(snapshot.history.count == 2)
        #expect(snapshot.history.allSatisfy { $0.confirmationHeight != nil && $0.time != nil })
    }

    /// No network: a server that does not exist is never asked.
    @Test func syncAndFeesNeedNoServer() async throws {
        let demo = try DemoWallet()
        let synced = try await demo.sync(DemoWallet.noServer) { _ in }
        #expect(synced == demo.snapshot())
        let fees = try await demo.feeInfo(DemoWallet.noServer)
        #expect(fees.minimum >= 1)
    }

    /// The test key is public, so no one's wallet.
    @Test func isTheBIP84TestWallet() throws {
        let demo = try DemoWallet()
        #expect(demo.descriptors.fingerprint == "73c5da0a")
        #expect(demo.nextReceiveAddress().hasPrefix("bc1q"))
    }

    @Test func buildsARealUnsignedPSBTWithUnifiedSighash() throws {
        let demo = try DemoWallet()
        let draft = try demo.draft(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000_000, feeRate: 2),
                                   minimumFeeRate: 1, spendingOneOf: [])
        #expect(draft.amount == 10_000_000)
        let inputs = try Psbt(psbtBase64: draft.base64).input()
        #expect(!inputs.isEmpty)
        #expect(inputs.allSatisfy { $0.sighashType == "SIGHASH_ALL|SIGHASH_UNIFIED" })
    }

    @Test func neverBroadcasts() async throws {
        let demo = try DemoWallet()
        let vector = try #require(SignedPSBTTests.cases.first { $0.expect == "ok" })
        let ready = try SignedPSBT.verify(signed: Data(base64Encoded: vector.signed)!,
                                          draft: Data(base64Encoded: vector.unsigned)!)
        await #expect(throws: BroadcastProblem.self) {
            try await demo.broadcast(ready, server: DemoWallet.noServer)
        }
    }
}
