import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

struct CoinTests {
    private func coin(_ value: UInt64, coinbase: Bool = false, height: UInt32? = nil, vout: UInt32 = 0) -> Coin {
        Coin(txid: String(repeating: "ab", count: 32), vout: vout, value: value, isCoinbase: coinbase,
             confirmationHeight: height, isChange: false, time: nil)
    }

    /// Knots v29.4.2 relays a coinbase spend once tip + 1 - height >= L, for every coinbase
    /// output (validation.cpp, long_maturity_start_height = 0). Observed on regtest with
    /// L = 450 (blake-bdk/maturity/maturity-run.log): A mined at 105, B at 150.
    @Test(arguments: [
        (UInt32(105), UInt32(553), Coin.State.lockedCoinbase),  // depth 449: premature-spend
        (105, 554, .spendable),                                 // depth 450: allowed
        (150, 598, .lockedCoinbase),
        (150, 599, .spendable),
    ])
    func coinbaseFollowsKnotsRelayRule(height: UInt32, tip: UInt32, expected: Coin.State) {
        #expect(coin(50, coinbase: true, height: height).state(tipHeight: tip, coinbaseMaturity: 450) == expected)
    }

    /// Mainnet: 979920 - 973440 = 6480 before the rolling rule (chainparams.cpp). The user's
    /// earliest coinbase.
    @Test func mainnetMaturityBeforeTheRollingRuleIs6480() {
        #expect(Coin.coinbaseMaturity(height: 979_918) == 6480)
        #expect(Coin.coinbaseMaturity(height: 979_919) == 25_920)
        #expect(coin(50, coinbase: true, height: 975_484).state(tipHeight: 981_962) == .lockedCoinbase)
        #expect(coin(50, coinbase: true, height: 975_484).state(tipHeight: 981_963) == .spendable)
        #expect(coin(50, coinbase: true, height: 975_484).coinbaseSpendableFrom == 981_963)
    }

    /// Knots v29.4.3 CoinbaseMaturityPolicy: a reward's requirement follows its own height.
    /// Below CoinbaseMaturityLongStartHeight 979919 it is 6480, also for rewards from before
    /// the 973440 window, from there on 180 * 144 = 25920. The relay rule, not consensus.
    @Test(arguments: [
        (UInt32(970_000), UInt32(976_478), Coin.State.lockedCoinbase),
        (970_000, 976_479, .spendable),
        (979_918, 986_396, .lockedCoinbase),
        (979_918, 986_397, .spendable),
        (979_919, 986_398, .lockedCoinbase),  // would be depth 6480 under the old rule
        (979_919, 1_005_837, .lockedCoinbase),
        (979_919, 1_005_838, .spendable),
        (985_000, 1_010_918, .lockedCoinbase),
        (985_000, 1_010_919, .spendable),
    ])
    func coinbaseMaturityFollowsTheRewardsHeight(height: UInt32, tip: UInt32, expected: Coin.State) {
        #expect(coin(50, coinbase: true, height: height).state(tipHeight: tip) == expected)
    }

    @Test(arguments: [
        (UInt32(979_918), UInt32(986_397)),
        (979_919, 1_005_838),
    ])
    func spendableFromFollowsTheRewardsHeight(height: UInt32, from: UInt32) {
        #expect(coin(50, coinbase: true, height: height).coinbaseSpendableFrom == from)
    }

    /// The balance counts the same rule as the coin list.
    @Test func balanceLocksNewRewardsUntilTheirOwnDepth() {
        let reward = coin(7, coinbase: true, height: 979_919)
        #expect(Balance(coins: [reward], tipHeight: 1_005_837) == Balance(lockedCoinbase: 7))
        #expect(Balance(coins: [reward], tipHeight: 1_005_838) == Balance(spendable: 7))
    }

    /// Unconfirmed, unsynced or a tip behind the coin: locked, never spendable by mistake.
    @Test func coinbaseWithoutAKnownDepthStaysLocked() {
        #expect(coin(50, coinbase: true).state(tipHeight: 2_000_000) == .lockedCoinbase)
        #expect(coin(50, coinbase: true, height: 961_640).state(tipHeight: nil) == .lockedCoinbase)
        #expect(coin(50, coinbase: true, height: 975_000).state(tipHeight: 974_000) == .lockedCoinbase)
    }

    @Test func confirmedIsSpendableAndMempoolIsPending() {
        #expect(coin(1, height: 961_641).state(tipHeight: 961_641) == .spendable)
        #expect(coin(1).state(tipHeight: 961_641) == .unconfirmed)
    }

    @Test func balanceSplitsByState() {
        let b = Balance(coins: [coin(100, height: 5), coin(20), coin(7, coinbase: true, height: 999_000, vout: 1),
                                coin(3, coinbase: true, height: 1, vout: 2)],
                        tipHeight: 1_000_000)
        #expect(b == Balance(spendable: 103, unconfirmed: 20, lockedCoinbase: 7))
        #expect(b.total == 130)
    }

    /// The same summary as blake-bdk/sync-bdk and node-scan.sh: sha256 over the sorted
    /// "txid:vout sats\n" lines. Expected value from Python's hashlib:
    /// hashlib.sha256(b"aa..aa:0 5\nbb..bb:1 7\n").hexdigest()
    @Test func digestMatchesTheNodeScanFormat() {
        let a = Coin(txid: String(repeating: "a", count: 64), vout: 0, value: 5, isCoinbase: false,
                     confirmationHeight: 1, isChange: false, time: nil)
        let b = Coin(txid: String(repeating: "b", count: 64), vout: 1, value: 7, isCoinbase: true,
                     confirmationHeight: 1, isChange: true, time: nil)
        #expect(Coin.digest([b, a]) == "93bcd4eaaf05fa79fa57497320571581c97c0231b2cfca126bb9e09396b83465")
    }
}

/// Through BDK: descriptors wired into a wallet, and the coinbase flag read from the wallet.
struct WalletEngineTests {
    private static let descriptor =
        "wpkh([73c5da0a/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)"

    /// First receive address of "abandon ... about" at m/84'/0'/0'/0/0, from BIP84.
    @Test func firstReceiveAddressMatchesBIP84() throws {
        let engine = try WalletEngine.inMemory(try DescriptorImport.parse(Self.descriptor))
        #expect(engine.receiveAddress(index: 0) == "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu")
    }

    @Test func coinbaseOutputIsFlagged() throws {
        let engine = try WalletEngine.inMemory(try DescriptorImport.parse(Self.descriptor))
        let spk = engine.receiveScript(index: 0)
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [
            UnconfirmedTx(tx: try Transaction(transactionBytes: Self.coinbaseTx(paying: 5_000, to: spk)), lastSeen: 1)
        ])
        let coins = engine.coins()
        #expect(coins.count == 1)
        #expect(coins.first?.isCoinbase == true)
        #expect(coins.first?.value == 5_000)
    }

    /// A minimal legacy-serialized coinbase transaction with one output.
    static func coinbaseTx(paying sats: UInt64, to script: Data) -> Data {
        var tx = Data([1, 0, 0, 0, 1])                       // version 1, one input
        tx += Data(repeating: 0, count: 32) + Data([0xff, 0xff, 0xff, 0xff])  // null prevout
        tx += Data([4, 3, 0x68, 0xac, 0x0e])                 // scriptSig: push height 961640
        tx += Data([0xff, 0xff, 0xff, 0xff, 1])              // sequence, one output
        tx += withUnsafeBytes(of: sats.littleEndian) { Data($0) }
        tx += Data([UInt8(script.count)]) + script
        tx += Data([0, 0, 0, 0])                             // locktime
        return tx
    }
}
