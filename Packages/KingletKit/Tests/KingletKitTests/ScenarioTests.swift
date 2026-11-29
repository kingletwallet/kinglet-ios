import BitcoinDevKit
import Foundation
import Testing
@testable import KingletKit

/// Random use of the wallet against a real node: payments in, sends, chosen coins,
/// consolidation, speed up, cancel and reorgs, with Knots asked after every step. The app's
/// coins must be the node's, to the sat. Needs blake-bdk/scenario/regtest-electrum.py, e.g.
/// `TEST_RUNNER_KINGLET_SCENARIO_SERVER=127.0.0.1:50321 xcodebuild test …`.
/// `KINGLET_SCENARIO_SEEDS` is a first and last seed, as in "1-20".
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KINGLET_SCENARIO_SERVER"] != nil), .serialized)
struct ScenarioTests {
    static let steps = 40

    static var seeds: [UInt64] {
        let parts = (ProcessInfo.processInfo.environment["KINGLET_SCENARIO_SEEDS"] ?? "1-3").split(separator: "-")
        return Array(UInt64(parts[0])!...UInt64(parts[1])!)
    }

    @Test(arguments: Self.seeds)
    func theWalletAgreesWithTheNodeAfterEveryStep(_ seed: UInt64) async throws {
        let run = try await Run(seed: seed)
        try await run.start()
        for step in 1...Self.steps {
            let action = try await run.step()
            let differences = try await run.compare()
            for difference in differences {
                Issue.record("seed \(seed) step \(step) after \(action): \(difference)")
            }
            guard differences.isEmpty else {
                let again = try await run.post("/truth")
                print("scenario truth \(String(decoding: again, as: UTF8.self))")
                print("scenario history \(run.engine.snapshot().history.map { "\($0.txid.prefix(8))@\($0.confirmationHeight ?? 0)" })")
                break
            }
        }
        print("scenario seed \(seed): \(run.log.joined(separator: " "))")
    }
}

/// A random number generator that repeats for a seed (SplitMix64), so a failure can be run again.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}

private final class Run {
    struct Truth: Decodable {
        struct Coin: Decodable {
            let txid: String, vout: UInt32, value: UInt64, height: UInt32
        }
        let tip: UInt32, mempool: [String], coins: [Coin]
    }

    let engine: WalletEngine
    let server: ServerConfig
    let control: String
    var random: Seeded
    var log: [String] = []

    init(seed: UInt64) async throws {
        random = Seeded(state: seed)
        let address = ProcessInfo.processInfo.environment["KINGLET_SCENARIO_SERVER"] ?? ""
        let parts = address.split(separator: ":")
        control = "http://\(parts[0]):\(Int(parts[1])! + 1)"
        engine = try WalletEngine.inMemory(try DescriptorImport.parse(
            "wpkh([73c5da0a/84h/0h/0h]\(DescriptorImportTests.xpub)/<0;1>/*)"))
        let chain = try await ConnectionCheck.fetchChain(url: "ssl://\(address)")
        let leaf = try #require(chain.certificates.first)
        server = ServerConfig(url: "ssl://\(address)", trust: .fingerprint(leaf.fingerprint))
    }

    @discardableResult
    func post(_ path: String, _ body: [String: Any] = [:]) async throws -> Data {
        var request = URLRequest(url: try #require(URL(string: control + path)))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 120
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status != 200 { Issue.record("\(path): \(String(decoding: data, as: UTF8.self))") }
        return data
    }

    func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    func script(_ address: String) throws -> String {
        hex(try Address(address: address, network: .bitcoin).scriptPubkey().toBytes())
    }

    func start() async throws {
        var scripts: [String] = []
        for index in UInt32(0)..<80 {
            scripts.append(hex(engine.receiveScript(index: index)))
            scripts.append(try script(engine.changeAddress(index: index)))
        }
        try await post("/reset", ["scripts": scripts])
        for _ in 0..<4 { try await fund() }
        try await post("/mine", ["n": 1])
        _ = try await engine.sync(server) { _ in }
    }

    func fund() async throws {
        let sats = UInt64.random(in: 2_000...5_000_000, using: &random)
        // Now and then to an address used before, as people do.
        let reused = Bool.random(using: &random) && engine.snapshot().coins.isEmpty == false
        let target = reused ? engine.receiveAddress(index: 0) : engine.nextReceiveAddress()
        try await post("/fund", ["script": try script(target), "sats": sats])
    }

    /// One random action; returns its name.
    func step() async throws -> String {
        let name: String
        switch Int.random(in: 0..<100, using: &random) {
        case 0..<15:
            try await fund()
            name = "fund"
        case 15..<35:
            let blocks = Int.random(in: 1...3, using: &random)
            try await post("/mine", ["n": blocks])
            name = "mine\(blocks)"
        case 35..<60:
            name = try await send()
        case 60..<70:
            name = try await consolidate()
        case 70..<82:
            name = try await speedUp()
        case 82..<92:
            name = try await cancel()
        default:
            let depth = Int.random(in: 1...3, using: &random), keep = Bool.random(using: &random)
            try await post("/reorg", ["depth": depth, "keep": keep])
            name = "reorg\(depth)\(keep ? "k" : "d")"
            _ = try await engine.sync(server) { _ in }
            try await sendDroppedAgain()
        }
        log.append(name)
        _ = try await engine.sync(server) { _ in }
        return name
    }

    /// A reorg can make the node drop the wallet's own unconfirmed transactions. The wallet
    /// keeps them for now (db-40): anyone who has one can broadcast it again, so here that is
    /// done. If the node refuses, it cannot happen any more, and the comparison shows it.
    func sendDroppedAgain() async throws {
        // Oldest first, and as many rounds as sends: a child is refused until its parent is back.
        let own = engine.snapshot().history.filter { $0.confirmationHeight == nil && $0.sent > 0 }
        for _ in own {
            let truth = try JSONDecoder().decode(Truth.self, from: try await post("/truth"))
            let missing = own.filter { !truth.mempool.contains($0.txid) }
            guard !missing.isEmpty else { return }
            for entry in missing {
                let tx = try #require(try engine.wallet.getTx(txid: Txid.fromString(hex: entry.txid)))
                try await post("/send", ["hex": hex(try tx.transaction.serialize())])
            }
        }
    }

    var spendable: [Coin] {
        let snapshot = engine.snapshot()
        return snapshot.coins.filter { $0.state(tipHeight: snapshot.syncedHeight) == .spendable }
    }

    func subset(atLeast minimum: Int) -> [Coin]? {
        let coins = spendable.shuffled(using: &random)
        guard coins.count >= minimum else { return nil }
        return Array(coins.prefix(Int.random(in: minimum...coins.count, using: &random)))
    }

    func send() async throws -> String {
        let total = spendable.reduce(0) { $0 + $1.value }
        guard total > 2_000 else { return "send-nothing" }
        var request = SendRequest(address: PSBTDraftTests.recipient, amount: nil,
                                  feeRate: SatPerVB(tenths: UInt64.random(in: 10...300, using: &random)))
        if Bool.random(using: &random) { request.amount = UInt64.random(in: 1_000...total, using: &random) }
        if Bool.random(using: &random), let chosen = subset(atLeast: 1) {
            request.coins = chosen.map(\.outpoint)
        }
        return try await attempt("send") { () throws(SendProblem) -> PSBTDraft in
            try self.engine.draft(request, minimumFeeRate: 1, spendingOneOf: [])
        }
    }

    func consolidate() async throws -> String {
        guard let chosen = subset(atLeast: 2) else { return "consolidate-nothing" }
        let request = SendRequest(address: engine.consolidationAddress(), amount: nil,
                                  feeRate: SatPerVB(tenths: UInt64.random(in: 10...100, using: &random)), coins: chosen.map(\.outpoint))
        return try await attempt("consolidate") { () throws(SendProblem) -> PSBTDraft in
            try self.engine.draft(request, minimumFeeRate: 1, spendingOneOf: [])
        }
    }

    func speedUp() async throws -> String {
        guard let waiting = engine.snapshot().waiting.randomElement(using: &random) else { return "speedup-nothing" }
        try await signerTakesTime()
        let rate = SatPerVB(tenths: waiting.minimumFeeRate.tenths + UInt64.random(in: 0...200, using: &random))
        return try await attempt("speedup") { () throws(SendProblem) -> PSBTDraft in
            try self.engine.draftSpeedUp(waiting.txid, feeRate: rate, minimumFeeRate: 1, adding: nil)
        }
    }

    func cancel() async throws -> String {
        guard let waiting = engine.snapshot().waiting.randomElement(using: &random) else { return "cancel-nothing" }
        try await signerTakesTime()
        let extra = UInt64.random(in: 0...50, using: &random)
        return try await attempt("cancel") { () throws(SendProblem) -> PSBTDraft in
            let lowest = try self.engine.cancelMinimumFeeRate(waiting.txid, minimumFeeRate: 1)
            return try self.engine.draftCancel(waiting.txid, feeRate: SatPerVB(tenths: lowest.tenths + extra), minimumFeeRate: 1)
        }
    }

    /// BDK tells two conflicting transactions apart by when they were last seen, in whole
    /// seconds. No replacement goes through a signer's QR codes within the second of the original.
    func signerTakesTime() async throws {
        try await Task.sleep(for: .seconds(1.1))
    }

    /// A refusal the wallet can explain is a normal outcome. A failed self check, or a library's
    /// error, means the app built something it should not have, and fails the run.
    func attempt(_ name: String, _ draft: () throws(SendProblem) -> PSBTDraft) async throws -> String {
        let built: PSBTDraft
        do throws(SendProblem) {
            built = try draft()
        } catch {
            switch error {
            case .failedSelfCheck, .other:
                Issue.record("\(name): \(error)")
            default:
                break
            }
            return "\(name)-refused"
        }
        let answer = try await post("/sign", ["psbt": built.base64])
        let signed = try JSONDecoder().decode([String: String].self, from: answer)["psbt"] ?? ""
        let ready = try SignedPSBT.verify(signed: try #require(Data(base64Encoded: signed)), draft: built.psbt)
        let txid: String
        do throws(BroadcastProblem) {
            txid = try await engine.broadcast(ready, server: server)
        } catch {
            Issue.record("\(name): the node refused it: \(error)")
            return "\(name)-failed"
        }
        log.append("\(name)=\(txid.prefix(8))")
        let reply = try await post("/fee", ["txid": txid])
        let fee = try JSONDecoder().decode([String: UInt64].self, from: reply)["sats"]
        #expect(fee == built.fee, "\(name): the node says fee \(fee ?? 0), the review showed \(built.fee)")
        return name
    }

    /// What differs between the wallet and the node. Empty is agreement.
    func compare() async throws -> [String] {
        let truth = try JSONDecoder().decode(Truth.self, from: try await post("/truth"))
        let snapshot = engine.snapshot()
        var differences: [String] = []
        func key(_ txid: String, _ vout: UInt32, _ value: UInt64, _ height: UInt32) -> String {
            "\(txid.prefix(8)):\(vout) \(value) at \(height)"
        }
        let node = Set(truth.coins.map { key($0.txid, $0.vout, $0.value, $0.height) })
        let wallet = Set(snapshot.coins.map { key($0.txid, $0.vout, $0.value, $0.confirmationHeight ?? 0) })
        differences += node.subtracting(wallet).sorted().map { "the node has \($0), the wallet does not" }
        differences += wallet.subtracting(node).sorted().map { "the wallet has \($0), the node does not" }
        if snapshot.syncedHeight != truth.tip {
            differences.append("tip \(snapshot.syncedHeight ?? 0), the node is at \(truth.tip)")
        }
        let confirmed = truth.coins.filter { $0.height > 0 }.reduce(0) { $0 + $1.value }
        if snapshot.balance.spendable != confirmed {
            differences.append("spendable \(snapshot.balance.spendable), the node has \(confirmed) confirmed")
        }
        for waiting in snapshot.waiting where !truth.mempool.contains(waiting.txid) {
            differences.append("waiting \(waiting.txid.prefix(8)) is not in the node's mempool")
        }
        return differences
    }
}
