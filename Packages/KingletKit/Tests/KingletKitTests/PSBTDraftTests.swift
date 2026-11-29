import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// Building the unsigned PSBT for SeedSigner. The wallet is the BIP84 test key
/// ("abandon ... about"), funded on Knots regtest (blake-fas03) with two outputs:
/// regtest-funding-1.hex and -2.hex (0.3 and 0.5, both to this key).
///
/// The tests print each PSBT as "PSBT-ORACLE <name> <base64>" so that
/// blake-bdk/psbt-out/oracle.py can hand it to SeedSigner's own code and Knots.
struct PSBTDraftTests {
    /// BIP86 test vector: first taproot receive address of "abandon ... about". Not this wallet.
    static let recipient = "bc1p5cyxnuxmeuwuvkwfem96lqzszd02n6xdcjrs20cac6yqjjwudpxqkedrcr"

    /// The regtest funding is unconfirmed as far as BDK knows (no Electrum here), so these
    /// tests let unconfirmed, non-coinbase coins be spent. The app's own rule is stricter.
    static let testPolicy: @Sendable (Coin) -> Bool = { !$0.isCoinbase }

    static func fundedEngine() throws -> WalletEngine {
        let engine = try WalletEngine.inMemory(try DescriptorImport.parse(
            "wpkh([73c5da0a/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)"))
        var txs: [UnconfirmedTx] = []
        for name in ["regtest-funding-1", "regtest-funding-2"] {
            let url = try #require(Bundle.module.url(forResource: name, withExtension: "hex"))
            let hex = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            txs.append(UnconfirmedTx(tx: try Transaction(transactionBytes: Data(hex: hex)), lastSeen: 1))
        }
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: txs)
        return engine
    }

    @Test func everyInputAsksForUnifiedSighash() throws {
        let engine = try Self.fundedEngine()
        let draft = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 60_000_000, feeRate: 2),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        let inputs = try Psbt(psbtBase64: draft.base64).input()
        #expect(inputs.count == 2)  // 0.6 needs both funding outputs
        for input in inputs {
            #expect(input.sighashType == "SIGHASH_ALL|SIGHASH_UNIFIED")
            #expect(input.witnessUtxo != nil)
            #expect(input.bip32Derivation.values.allSatisfy { $0.fingerprint == "73c5da0a" })
            #expect(!input.bip32Derivation.isEmpty)
        }
        #expect(draft.amount == 60_000_000)
        #expect(draft.fee > 0)
        print("PSBT-ORACLE wpkh-two-inputs \(draft.base64)")
    }

    @Test func sendAllSpendsEverythingSpendableToOneOutput() throws {
        let engine = try Self.fundedEngine()
        let draft = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: nil, feeRate: 3),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        let psbt = try Psbt(psbtBase64: draft.base64)
        #expect(psbt.input().count == 2)
        #expect(psbt.output().count == 1)
        #expect(draft.amount + draft.fee == 80_000_000)
        print("PSBT-ORACLE wpkh-send-all \(draft.base64)")
    }

    /// A coinbase output is never an input, even when everything is sent.
    @Test func coinbaseIsNeverSpent() throws {
        let engine = try Self.fundedEngine()
        let coinbase = WalletEngineTests.coinbaseTx(paying: 10_000_000, to: engine.receiveScript(index: 3))
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [
            UnconfirmedTx(tx: try Transaction(transactionBytes: coinbase), lastSeen: 2),
        ])
        #expect(engine.coins().contains { $0.isCoinbase })
        let draft = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: nil, feeRate: 3),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        let coinbaseTxid = try Transaction(transactionBytes: coinbase).computeTxid().description
        let spent = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate().input().map { "\($0.previousOutput.txid)" }
        #expect(!spent.contains(coinbaseTxid))
        #expect(draft.amount + draft.fee == 80_000_000)
    }

    /// The app's own rule: only confirmed, non-coinbase coins. Here everything is unconfirmed.
    @Test func defaultPolicySpendsNothingUnconfirmed() throws {
        let engine = try Self.fundedEngine()
        #expect(throws: SendProblem.insufficientFunds) {
            try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 1_000, feeRate: 2), minimumFeeRate: 1)
        }
    }

    @Test func feeRateBelowTheServersMinimumIsRefused() throws {
        let engine = try Self.fundedEngine()
        #expect(throws: SendProblem.feeRateBelowMinimum(100)) {
            try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 1_000_000, feeRate: 99),
                                 minimumFeeRate: 100, canSpend: Self.testPolicy)
        }
    }

    @Test(arguments: ["", "not an address", "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx",
                      "bcrt1qcr8te4kr609gcawutmrza0j4xv80jy8zeqchgx"])
    func nonMainnetOrBadAddressIsRefused(address: String) throws {
        let engine = try Self.fundedEngine()
        #expect(throws: SendProblem.invalidAddress) {
            try engine.draftPSBT(SendRequest(address: address, amount: 1_000_000, feeRate: 2),
                                 minimumFeeRate: 1, canSpend: Self.testPolicy)
        }
    }

    @Test func moreThanSpendableIsRefused() throws {
        let engine = try Self.fundedEngine()
        #expect(throws: SendProblem.insufficientFunds) {
            try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 80_000_000, feeRate: 2),
                                 minimumFeeRate: 1, canSpend: Self.testPolicy)
        }
    }

    /// The other three single-key types, one regtest UTXO of 0.2 each (regtest-funding-<type>.hex).
    /// Account xpubs of the BIP84 test mnemonic at 44h, 49h and 86h (BIP44, BIP49, BIP86).
    @Test(arguments: [
        ("pkh", "pkh([73c5da0a/44h/0h/0h]xpub6BosfCnifzxcFwrSzQiqu2DBVTshkCXacvNsWGYJVVhhawA7d4R5WSWGFNbi8Aw6ZRc1brxMyWMzG3DSSSSoekkudhUd9yLb6qx39T9nMdj/<0;1>/*)"),
        ("shwpkh", "sh(wpkh([73c5da0a/49h/0h/0h]xpub6C6nQwHaWbSrzs5tZ1q7m5R9cPK9eYpNMFesiXsYrgc1P8bvLLAet9JfHjYXKjToD8cBRswJXXbbFpXgwsswVPAZzKMa1jUp2kVkGVUaJa7/<0;1>/*))"),
        ("tr", "tr([73c5da0a/86h/0h/0h]xpub6BgBgsespWvERF3LHQu6CnqdvfEvtMcQjYrcRzx53QJjSxarj2afYWcLteoGVky7D3UKDP9QyrLprQ3VCECoY49yfdDEHGCtMMj92pReUsQ/<0;1>/*)"),
    ])
    func otherScriptTypesAskForUnifiedSighash(type: String, descriptor: String) throws {
        let engine = try WalletEngine.inMemory(try DescriptorImport.parse(descriptor))
        let url = try #require(Bundle.module.url(forResource: "regtest-funding-\(type)", withExtension: "hex"))
        let hex = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [
            UnconfirmedTx(tx: try Transaction(transactionBytes: Data(hex: hex)), lastSeen: 1),
        ])
        // BIP84's first address; for the taproot wallet the BIP86 one would be its own.
        let to = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"
        let draft = try engine.draftPSBT(SendRequest(address: to, amount: 10_000_000, feeRate: 2),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        let inputs = try Psbt(psbtBase64: draft.base64).input()
        #expect(inputs.count == 1)
        #expect(inputs.allSatisfy { $0.sighashType == "SIGHASH_ALL|SIGHASH_UNIFIED" })
        print("PSBT-ORACLE \(type) \(draft.base64)")
    }

    /// SeedSigner counts every output to its own seed as change; Kinglet must say when the
    /// recipient is the wallet itself, or the two screens seem to disagree.
    @Test func ownRecipientIsMarked() throws {
        let engine = try Self.fundedEngine()
        let own = engine.receiveAddress(index: 7)
        let toSelf = try engine.draftPSBT(SendRequest(address: own, amount: 1_000_000, feeRate: 2),
                                          minimumFeeRate: 1, canSpend: Self.testPolicy)
        let toOther = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 1_000_000, feeRate: 2),
                                           minimumFeeRate: 1, canSpend: Self.testPolicy)
        #expect(toSelf.recipientIsOwn)
        #expect(!toOther.recipientIsOwn)
    }

    /// Below the dust threshold the output is refused; the message names the threshold.
    @Test func dustAmountNamesTheMinimum() throws {
        let engine = try Self.fundedEngine()
        #expect(throws: SendProblem.amountTooSmall(minimum: 550)) {  // P2TR
            try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 100, feeRate: 2),
                                 minimumFeeRate: 1, canSpend: Self.testPolicy)
        }
    }

    /// 300 sats to P2WPKH: BDK, at Core's 3 sat/vB, lets it through, a node at 4.964 refused
    /// it (9 Nov). Refused at our limit, and taken at it.
    @Test func anAmountBDKAllowsButANodeRefusesIsTooSmall() throws {
        let engine = try Self.fundedEngine()
        let p2wpkh = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"
        for amount: UInt64 in [300, 489] {
            #expect(throws: SendProblem.amountTooSmall(minimum: 490)) {
                try engine.draftPSBT(SendRequest(address: p2wpkh, amount: amount, feeRate: 2),
                                     minimumFeeRate: 1, canSpend: Self.testPolicy)
            }
        }
        let draft = try engine.draftPSBT(SendRequest(address: p2wpkh, amount: 490, feeRate: 2),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        #expect(draft.amount == 490)
    }

    /// Change BDK would keep, at Core's dust limit, but ours refuses goes to the fee: the
    /// same coin, one output, everything not paid is fee.
    @Test(arguments: [UInt64(295), 400, 489])
    func changeBelowOurDustLimitGoesToTheFee(change: UInt64) throws {
        let engine = try Self.fundedEngine()
        let coin = try #require(engine.wallet.listUnspent().first { $0.txout.value.toSat() == 30_000_000 })
        let id = WalletEngine.id(coin.outpoint)
        // The fee BDK takes for one coin and two outputs at 2 sat/vB.
        let probe = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 1_000_000, feeRate: 2, coins: [id]),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        let amount = 30_000_000 - probe.fee - change
        let draft = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: amount, feeRate: 2, coins: [id]),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        let outputs = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate().output()
        #expect(outputs.count == 1)
        #expect(draft.amount == amount)
        #expect(draft.fee == 30_000_000 - amount)
        for input in try Psbt(psbtBase64: draft.base64).input() {
            #expect(input.sighashType == "SIGHASH_ALL|SIGHASH_UNIFIED")
        }
        print("PSBT-ORACLE wpkh-change-\(change)-to-fee \(draft.base64)")
    }

    /// The mainnet send of 11 Nov: one P2WPKH coin to the wallet's own P2WPKH address at
    /// 1 sat/vB, 450 sats of change to the fee. 591 sats on 110 vB, and Review said 1 sat/vB.
    @Test func changeToTheFeeRaisesTheRate() throws {
        let engine = try Self.fundedEngine()
        let coin = try #require(engine.wallet.listUnspent().first { $0.txout.value.toSat() == 30_000_000 })
        let id = WalletEngine.id(coin.outpoint)
        let own = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"
        let probe = try engine.draftPSBT(SendRequest(address: own, amount: 1_000_000, feeRate: 1, coins: [id]),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        #expect(probe.fee == 141)
        #expect(probe.feeRate == 1)
        let draft = try engine.draftPSBT(SendRequest(address: own, amount: 30_000_000 - 141 - 450, feeRate: 1, coins: [id]),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        #expect(draft.fee == 591)
        #expect(draft.weight == 438)
        #expect(draft.feeRate == 5.3)
    }

    /// Review's two amounts for small change, typed in Send with the last draft's coins, give
    /// exactly the transaction it promised: all to the recipient with no change, or change at
    /// the limit with the fee of the first draft.
    @Test func theSmallChangeChoicesComeOutAsPromised() throws {
        let engine = try Self.fundedEngine()
        let coin = try #require(engine.wallet.listUnspent().first { $0.txout.value.toSat() == 30_000_000 })
        let own = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"
        let draft = try engine.draftPSBT(SendRequest(address: own, amount: 30_000_000 - 141 - 450, feeRate: 1,
                                                     preferredCoins: [WalletEngine.id(coin.outpoint)]),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        let small = try #require(draft.smallChange)
        #expect(small.sats == 450)
        #expect(small.sendAll == SmallChange.Choice(amount: 29_999_890, fee: 110, change: 0))
        #expect(small.keepChange == SmallChange.Choice(amount: 29_999_369, fee: 141, change: 490))
        for choice in [small.sendAll, try #require(small.keepChange)] {
            let again = try engine.draftPSBT(SendRequest(address: own, amount: choice.amount, feeRate: 1,
                                                         preferredCoins: draft.spentCoins),
                                             minimumFeeRate: 1, canSpend: Self.testPolicy)
            #expect(again.spentCoins == draft.spentCoins)
            #expect(again.amount == choice.amount)
            #expect(again.fee == choice.fee)
            #expect(again.change == choice.change)
            #expect(again.smallChange == nil)
        }
    }

    /// The last draft's coins are kept only while the amount needs all of them, and never
    /// past the policy.
    @Test func lastCoinsAreKeptOnlyWhileAllAreNeeded() throws {
        let engine = try Self.fundedEngine()
        let both = engine.wallet.listUnspent().map { WalletEngine.id($0.outpoint) }
        #expect(both.count == 2)
        let small = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 1_000_000, feeRate: 1,
                                                     preferredCoins: both),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        #expect(small.inputCount == 1)
        // The coins are 0.3 and 0.5: only an amount above the larger one needs both.
        let large = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 60_000_000, feeRate: 1,
                                                     preferredCoins: both),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        #expect(Set(large.spentCoins) == Set(both))
        // Unspendable under the app's own rule (unconfirmed): BDK's choice, which refuses.
        #expect(throws: SendProblem.insufficientFunds) {
            try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 40_000_000, feeRate: 1,
                                             preferredCoins: both),
                                 minimumFeeRate: 1)
        }
    }

    /// The weight is BDK's own: at 100 sat/vB (25 sat per weight unit) its fee is exactly 25
    /// times the weight it counted, for all four types. A weight off by one unit would show.
    @Test(arguments: [
        ("wpkh", ""),  // fundedEngine()
        ("pkh", "pkh([73c5da0a/44h/0h/0h]xpub6BosfCnifzxcFwrSzQiqu2DBVTshkCXacvNsWGYJVVhhawA7d4R5WSWGFNbi8Aw6ZRc1brxMyWMzG3DSSSSoekkudhUd9yLb6qx39T9nMdj/<0;1>/*)"),
        ("shwpkh", "sh(wpkh([73c5da0a/49h/0h/0h]xpub6C6nQwHaWbSrzs5tZ1q7m5R9cPK9eYpNMFesiXsYrgc1P8bvLLAet9JfHjYXKjToD8cBRswJXXbbFpXgwsswVPAZzKMa1jUp2kVkGVUaJa7/<0;1>/*))"),
        ("tr", "tr([73c5da0a/86h/0h/0h]xpub6BgBgsespWvERF3LHQu6CnqdvfEvtMcQjYrcRzx53QJjSxarj2afYWcLteoGVky7D3UKDP9QyrLprQ3VCECoY49yfdDEHGCtMMj92pReUsQ/<0;1>/*)"),
    ])
    func weightIsTheOneBDKPaysFor(type: String, descriptor: String) throws {
        let engine: WalletEngine
        if type == "wpkh" {
            engine = try Self.fundedEngine()
        } else {
            engine = try WalletEngine.inMemory(try DescriptorImport.parse(descriptor))
            let url = try #require(Bundle.module.url(forResource: "regtest-funding-\(type)", withExtension: "hex"))
            let hex = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            engine.wallet.applyUnconfirmedTxs(unconfirmedTxs: [
                UnconfirmedTx(tx: try Transaction(transactionBytes: Data(hex: hex)), lastSeen: 1),
            ])
        }
        // Two inputs for wpkh (0.6 needs both funding coins), so what is counted per input shows.
        let amount: UInt64 = type == "wpkh" ? 60_000_000 : 10_000_000
        let draft = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: amount, feeRate: 100),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        #expect(draft.inputCount == (type == "wpkh" ? 2 : 1))
        #expect(draft.fee == draft.weight * 25)
        #expect(draft.feeRate == 100)
    }

    /// At our limit the change stays.
    @Test func changeAtOurDustLimitStays() throws {
        let engine = try Self.fundedEngine()
        let coin = try #require(engine.wallet.listUnspent().first { $0.txout.value.toSat() == 30_000_000 })
        let id = WalletEngine.id(coin.outpoint)
        let probe = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 1_000_000, feeRate: 2, coins: [id]),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        let amount = 30_000_000 - probe.fee - 490
        let draft = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: amount, feeRate: 2, coins: [id]),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        let outputs = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate().output()
        #expect(outputs.count == 2)
        #expect(draft.fee == probe.fee)
    }

    /// Bitcoin Core's GetDustThreshold: at Kinglet's 5 sat/vB, at Core's default 3 and at the
    /// 4.964 of the node that refused 300 sats (rounded up, as CFeeRate::GetFee does).
    @Test(arguments: [
        ("bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu", UInt64(490), UInt64(294), UInt64(487)),          // P2WPKH
        ("bc1p5cyxnuxmeuwuvkwfem96lqzszd02n6xdcjrs20cac6yqjjwudpxqkedrcr", 550, 330, 547), // P2TR
        ("1LqBGSKuX5yYUonjxT5qGfpUsXKYYWeabA", 910, 546, 904),                          // P2PKH (BIP44 test vector)
        ("37VucYSaXLCAsxYyAPfbSi9eh4iEcbShgf", 900, 540, 894),                          // P2SH (BIP49 test vector)
    ])
    func dustThresholds(address: String, kinglet: UInt64, core: UInt64, node: UInt64) throws {
        let script = try Address(address: address, network: .bitcoin).scriptPubkey()
        #expect(DustLimit.minimum(for: script) == kinglet)
        #expect(DustLimit.minimum(for: script, relayFee: 3_000) == core)
        #expect(DustLimit.minimum(for: script, relayFee: 4_964) == node)
    }

    @Test func draftEncodesAsSeedSignerQR() throws {
        let engine = try Self.fundedEngine()
        let draft = try engine.draftPSBT(SendRequest(address: Self.recipient, amount: 1_000_000, feeRate: 2),
                                         minimumFeeRate: 1, canSpend: Self.testPolicy)
        let encoder = try QRTransport.encoder(for: draft.psbt, maxFragmentLen: QRTransport.fragmentSizes.medium)
        let parts = (0..<(encoder.seqLen * 3)).map { _ in encoder.nextPart() }
        #expect(parts.allSatisfy { $0.hasPrefix("ur:crypto-psbt/") || $0.hasPrefix("UR:CRYPTO-PSBT/") })
        #expect(try QRTransport.decodePSBT(parts: parts) == draft.psbt)
    }
}

extension Data {
    init(hex: String) {
        self.init(stride(from: 0, to: hex.count, by: 2).map {
            let i = hex.index(hex.startIndex, offsetBy: $0)
            return UInt8(hex[i..<hex.index(i, offsetBy: 2)], radix: 16)!
        })
    }
}

/// What SeedSigner shows as input: every coin spent, so Kinglet can show the same number.
struct PSBTDraftSpentTests {
    @Test func spentIsTheCoinsInput() throws {
        let engine = try PSBTDraftTests.fundedEngine()
        let draft = try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 20_000_000, feeRate: 2),
                                         minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        let inputs = try Psbt(psbtBase64: draft.base64).input().compactMap { $0.witnessUtxo?.value.toSat() }
        #expect(draft.spent == inputs.reduce(0, +))
        #expect(draft.change > 0)
    }

    /// The fee rate field takes any digits, and a rate can come from a server. Past
    /// `mostForBDK`, BDK itself built a transaction with no fee.
    @Test(arguments: [UInt64(1) << 40, SatPerVB.mostForBDK.tenths, SatPerVB.mostForBDK.tenths + 1,
                      UInt64(1) << 62, UInt64.max / 25, UInt64.max])
    func aHugeFeeRateIsARefusalNotACrash(_ rate: UInt64) throws {
        let engine = try PSBTDraftTests.fundedEngine()
        #expect(throws: SendProblem.self) {
            try engine.draftPSBT(SendRequest(address: PSBTDraftTests.recipient, amount: 10_000, feeRate: SatPerVB(tenths: rate)),
                                 minimumFeeRate: 1, canSpend: PSBTDraftTests.testPolicy)
        }
    }
}
