import BitcoinDevKit
import Foundation

/// A transaction in the wallet's history, from the wallet's point of view.
public struct HistoryEntry: Equatable, Hashable, Sendable, Identifiable {
    public let txid: String
    public let received: UInt64
    public let sent: UInt64
    /// nil while in the mempool.
    public let confirmationHeight: UInt32?
    /// Block time when confirmed, otherwise when last seen in the mempool.
    public let time: Date?
    /// A send whose every output is the wallet's own, such as a consolidation: it costs
    /// only the fee, and is no loss.
    public let toSelf: Bool
    /// What a send paid in fees, nil for what the wallet only received.
    public let fee: UInt64?
    /// How many coins the transaction spent, the wallet's or not.
    public let inputCount: Int
    public var id: String { txid }
    /// A send to the wallet itself that joins two or more coins. One coin moved to the wallet
    /// is not a consolidation.
    public var consolidates: Bool { toSelf && inputCount >= 2 }
    /// Signed change of the wallet's balance, in sats.
    public var net: Int64 { Int64(received) - Int64(sent) }

    public init(txid: String, received: UInt64, sent: UInt64, confirmationHeight: UInt32?, time: Date?,
                toSelf: Bool = false, fee: UInt64? = nil, inputCount: Int = 1) {
        self.txid = txid
        self.received = received
        self.sent = sent
        self.confirmationHeight = confirmationHeight
        self.time = time
        self.toSelf = toSelf
        self.fee = fee
        self.inputCount = inputCount
    }
}

/// What the wallet screens show. The same shape comes from BDK or, in demo mode, from
/// built-in data, so the screens never talk to BDK directly.
public struct WalletSnapshot: Equatable, Sendable {
    public let coins: [Coin]
    public let history: [HistoryEntry]
    /// Height of the last synced block, nil before the first sync.
    public let syncedHeight: UInt32?
    /// The wallet's own sends still in the mempool, newest first.
    public let waiting: [WaitingSend]
    public var balance: Balance { Balance(coins: coins, tipHeight: syncedHeight) }

    /// Payments to the wallet still in the mempool, in the history's order. A transaction that
    /// spent any of the wallet's coins is its own send, with its change, and is in `waiting`.
    public var incoming: [HistoryEntry] {
        history.filter { $0.confirmationHeight == nil && $0.sent == 0 && $0.received > 0 }
    }

    /// The unconfirmed coins of `incoming` payments, which their sender can still replace.
    /// The rest of `balance.unconfirmed` is the wallet's own: change, or a send to itself,
    /// which comes back as the coins it spent if it never confirms (db-d47).
    public var incomingUnconfirmed: UInt64 {
        let payments = Set(incoming.map(\.txid))
        return coins.filter { $0.confirmationHeight == nil && payments.contains($0.txid) }.reduce(0) { $0 + $1.value }
    }

    /// Transactions in the mempool that spend the wallet's coins but are not in `waiting`,
    /// such as a channel opened by a Lightning node with the same keys. Kinglet cannot speed
    /// them up, but the balance has already dropped, so the wallet must say why.
    public var outgoing: [HistoryEntry] {
        history.filter { entry in
            entry.confirmationHeight == nil && entry.net < 0 && !entry.toSelf
                && !waiting.contains { $0.txid == entry.txid }
        }
    }

    /// Sends to the wallet itself in the mempool that are not in `waiting`, made with another
    /// app such as a consolidation in Sparrow. Their coins come back unconfirmed, so the
    /// wallet must say why, as for `outgoing` (decision 26 Dec).
    public var toSelfElsewhere: [HistoryEntry] {
        history.filter { entry in
            entry.confirmationHeight == nil && entry.toSelf && !waiting.contains { $0.txid == entry.txid }
        }
    }

    /// Something that spends the wallet's coins waits for a block: a send of its own, one
    /// made elsewhere, or one to itself made elsewhere. The wallet shows a card for each kind.
    /// Asked by every drawing of the wallet, so one pass that stops at the first: what
    /// `outgoing` and `toSelfElsewhere` hold together, unless `waiting` already answers.
    public var hasSendsWaiting: Bool {
        !waiting.isEmpty || history.contains { $0.confirmationHeight == nil && ($0.toSelf || $0.net < 0) }
    }

    public init(coins: [Coin], history: [HistoryEntry], syncedHeight: UInt32?, waiting: [WaitingSend] = []) {
        self.coins = coins
        self.history = history
        self.syncedHeight = syncedHeight
        self.waiting = waiting
    }
}

/// Told the number of addresses a sync has asked the server about so far, from any thread.
public typealias SyncProgress = @Sendable (Int) -> Void

/// Where the wallet's data comes from: a synced BDK wallet, or the demo wallet.
public protocol WalletSource: AnyObject, Sendable {
    /// The last known state, from local storage only.
    func snapshot() -> WalletSnapshot
    /// Fetches the wallet's history from the server and stores it.
    func sync(_ server: ServerConfig, progress: @escaping SyncProgress) async throws(ConnectionProblem) -> WalletSnapshot
    /// The next receive address nobody has been given yet.
    func nextReceiveAddress() -> String
    /// Where a consolidation goes: the next unused change address, so it takes no receive
    /// address someone may be given.
    func consolidationAddress() -> String
    /// The server's relay minimum and fee estimate.
    func feeInfo(_ server: ServerConfig) async throws(ConnectionProblem) -> FeeInfo
    /// An unsigned PSBT for the signer, spending only spendable coins. With `spendingOneOf`
    /// (a pending send's coins, "txid:vout") it spends at least one of them that is still unspent.
    func draft(_ request: SendRequest, minimumFeeRate: SatPerVB, spendingOneOf: [String]) throws(SendProblem) -> PSBTDraft
    /// The lowest rate that cancelling a waiting send may pay, `minimumFeeRate` being
    /// the server's relay minimum.
    func cancelMinimumFeeRate(_ txid: String, minimumFeeRate: SatPerVB) throws(SendProblem) -> SatPerVB
    /// An unsigned replacement of a waiting send that spends the same coins to the wallet's
    /// next change address: the payment cannot confirm once a block has it.
    func draftCancel(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> PSBTDraft
    /// An unsigned replacement of a waiting send that pays `feeRate`; with `adding`, that
    /// coin may be spent too if the change is not enough.
    func draftSpeedUp(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB, adding: String?) throws(SendProblem) -> PSBTDraft
    /// The coins a speed up at `feeRate` could add, and which of them are enough.
    func speedUpCoins(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> [SpeedUpCoin]
    /// Whether `address` is one of the wallet's own, receive or change.
    func owns(address: String) -> Bool
    /// Sends a verified, replay protected transaction to the server; returns its txid.
    func broadcast(_ ready: SignedPSBT.Ready, server: ServerConfig) async throws(BroadcastProblem) -> String
    /// The sends of everything among the wallet's transactions, kept by the store.
    func knowSendsAll(_ txids: Set<String>)
}

public extension WalletSource {
    /// Sources that never send (the demo) need not know.
    func knowSendsAll(_ txids: Set<String>) {}

    /// The demo and previews own no real address.
    func owns(address: String) -> Bool { false }
}

public enum BroadcastProblem: Error, Equatable, Sendable {
    case connection(ConnectionProblem)
    /// The server's node refused the transaction; its own words.
    case refused(String)
    /// The server reported another txid than the transaction's own.
    case txidMismatch(String)
    /// The connection broke while sending and the server could not be asked afterwards:
    /// it may or may not have the transaction.
    case outcomeUnknown(String)

    /// The transaction may be on the network, so the send is kept until a sync tells.
    public var mayHaveGoneOut: Bool {
        switch self {
        case .outcomeUnknown, .txidMismatch: true
        case .connection, .refused: false
        }
    }

    /// Why the node refused, from Bitcoin Core's reject reasons, so the app can say it in
    /// the user's words. None of them goes away by sending the same transaction again.
    public enum Refusal: Equatable, Sendable {
        /// An output below the node's dust limit ("dust", Knots: "dust-nonanchor").
        case dust
        /// Below the node's relay or mempool minimum.
        case feeTooLow
        /// Not enough more than the transaction it replaces (BIP125).
        case replacementFeeTooLow
        /// A coin it spends is already spent, or by another transaction in the mempool.
        case alreadySpent
        /// The node's own reason, without the server's wrapping.
        case other(String)
    }

    public var refusal: Refusal? {
        guard case .refused(let detail) = self else { return nil }
        let reason = Self.reason(detail)
        if reason.hasPrefix("dust") { return .dust }
        if reason.hasPrefix("min relay fee not met") || reason.hasPrefix("mempool min fee not met") { return .feeTooLow }
        if reason.hasPrefix("insufficient fee") { return .replacementFeeTooLow }
        if reason.hasPrefix("bad-txns-inputs-missingorspent") || reason.hasPrefix("txn-mempool-conflict") {
            return .alreadySpent
        }
        return .other(reason)
    }

    /// Electrum servers wrap the node's reason: "the transaction was rejected by network
    /// rules.\n\n<reason>\n", in JSON, which electrum-client prints with its newlines escaped.
    static func reason(_ detail: String) -> String {
        let marker = "rejected by network rules."
        guard let range = detail.range(of: marker) else {
            return detail.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let rest = detail[range.upperBound...].replacingOccurrences(of: "\\n", with: "\n")
        let line = rest.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return line ?? detail.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The BDK wallet, from public descriptors only. bdk-ffi objects lock internally, so this class can be shared
/// across tasks.
public final class WalletEngine: WalletSource, @unchecked Sendable {
    let wallet: Wallet
    private let persister: Persister
    private let droppedLock = NSLock()
    private var droppedTxids: Set<String> = []
    /// The wallet's own sends the server did not have at the last sync (db-40). Kept in
    /// memory only: the sync when the wallet opens finds them again.
    var droppedSends: Set<String> {
        get { droppedLock.withLock { droppedTxids } }
        set { droppedLock.withLock { droppedTxids = newValue } }
    }

    private let sendsAllLock = NSLock()
    private var sendsAllSet: Set<String> = []
    /// The wallet's sends of everything (Send all), from the store: a transaction with one
    /// output cannot tell a send of everything from a set amount without change.
    var sendsAllTxids: Set<String> { sendsAllLock.withLock { sendsAllSet } }

    public func knowSendsAll(_ txids: Set<String>) { sendsAllLock.withLock { sendsAllSet = txids } }

    /// Electrum full scan parameters. The stop gap is BDK's default, the same as the sync check
    /// of 7 Oct. Each batch is a round trip, about 0.3 s over Tor, and with BDK's 10 a keychain
    /// took three; with 30 one, unless more than ten of its addresses are used.
    static let stopGap: UInt64 = 20
    static let batchSize: UInt64 = 30
    /// How long an unconfirmed transaction is kept without the server's word for it (db-40).
    /// One just broadcast may not be in the server's index at once, and a dropped one has
    /// been gone for days, so an hour costs nothing.
    static let droppedAfter: TimeInterval = 3600

    /// False for a wallet without key origin (watch-only): no signer knows its keys, so
    /// Kinglet never drafts a send for it and none of its sends is Kinglet's own.
    let canSend: Bool

    init(wallet: Wallet, persister: Persister, canSend: Bool = true) {
        self.wallet = wallet
        self.persister = persister
        self.canSend = canSend
    }

    /// Opens the wallet stored at `path`, or creates it there. Refuses a store that belongs
    /// to other descriptors.
    public static func open(_ descriptors: WalletDescriptors, at path: URL) throws -> WalletEngine {
        let persister = try Persister.newSqlite(path: path.path(percentEncoded: false))
        let (external, internalDesc) = try bdkDescriptors(descriptors)
        let wallet: Wallet
        do {
            wallet = try Wallet.load(descriptor: external, changeDescriptor: internalDesc, persister: persister)
        } catch LoadWithPersistError.CouldNotLoad {
            wallet = try Wallet(descriptor: external, changeDescriptor: internalDesc, network: .bitcoin,
                                persister: persister)
            _ = try wallet.persist(persister: persister)
        }
        return WalletEngine(wallet: wallet, persister: persister, canSend: descriptors.canSend)
    }

    /// A wallet that lives only in memory: for previewing an import and for headless checks.
    public static func inMemory(_ descriptors: WalletDescriptors) throws -> WalletEngine {
        let persister = try Persister.newInMemory()
        let (external, internalDesc) = try bdkDescriptors(descriptors)
        let wallet = try Wallet(descriptor: external, changeDescriptor: internalDesc, network: .bitcoin,
                                persister: persister)
        return WalletEngine(wallet: wallet, persister: persister, canSend: descriptors.canSend)
    }

    private static func bdkDescriptors(_ d: WalletDescriptors) throws -> (Descriptor, Descriptor) {
        (try Descriptor(descriptor: d.external, networkKind: .main),
         try Descriptor(descriptor: d.internal, networkKind: .main))
    }

    // MARK: WalletSource

    public func snapshot() -> WalletSnapshot {
        let synced = wallet.latestCheckpoint().height
        return WalletSnapshot(coins: coins(), history: history(), syncedHeight: synced == 0 ? nil : synced,
                              waiting: waitingSends())
    }

    public func sync(_ server: ServerConfig, progress: @escaping SyncProgress) async throws(ConnectionProblem) -> WalletSnapshot {
        try ConnectionCheck.validate(server)
        // One count for both attempts, so the number shown never goes back.
        let counter = AddressCounter(progress)
        var result = await syncOnce(server, counter: counter)
        if case .failure(let first) = result.outcome,
           first.worthRetrying(onion: server.isOnion, after: result.elapsed) {
            DebugLog.log("sync: failed fast over Tor, retrying once")
            result = await syncOnce(server, counter: counter)
        }
        if case .failure(let problem) = result.outcome { throw await ConnectionCheck.diagnose(problem, url: server.url) }
        return snapshot()
    }

    private func syncOnce(_ server: ServerConfig, counter: AddressCounter) async -> (outcome: Result<Void, ConnectionProblem>, elapsed: TimeInterval) {
        let started = Date()
        let outcome = await Task.detached { () -> Result<Void, ConnectionProblem> in
            DebugLog.log("sync: start \(DebugLog.host(server.url))")
            do {
                let client = try ConnectionCheck.connect(server)
                // Chain and protocol on this very connection, before any wallet data is asked for.
                _ = try ConnectionCheck.verify(client)
                DebugLog.log("sync: verified after \(DebugLog.since(started)), full scan")
                // A new client has empty caches; without this the scan fetches every known
                // transaction again, one request each.
                client.populateCacheFromWallet(wallet: self.wallet)
                let request = try self.wallet.startFullScan().inspectSpksForAllKeychains(inspector: counter).build()
                let update = try client.fullScan(request: request,
                                                 stopGap: Self.stopGap, batchSize: Self.batchSize,
                                                 fetchPrevTxouts: true)
                DebugLog.log("sync: scanned after \(DebugLog.since(started))")
                try self.wallet.applyUpdate(update: update)
                try self.forgetDropped(client)
                _ = try self.wallet.persist(persister: self.persister)
                DebugLog.log("sync: done after \(DebugLog.since(started))")
                return .success(())
            } catch let problem as ConnectionProblem {
                return .failure(problem)
            } catch {
                return .failure(.classify(error))
            }
        }.value
        return (outcome, Date().timeIntervalSince(started))
    }

    public func feeInfo(_ server: ServerConfig) async throws(ConnectionProblem) -> FeeInfo {
        try ConnectionCheck.validate(server)
        let result = await Task.detached { () -> Result<FeeInfo, ConnectionProblem> in
            do {
                let client = try ConnectionCheck.connect(server)
                _ = try ConnectionCheck.verify(client)
                guard let minimum = FeeInfo.satPerVbyte(btcPerKb: try client.relayFee()) else {
                    return .failure(.other("the server reported no relay fee"))
                }
                let estimate = { (blocks: UInt64) in (try? client.estimateFee(number: blocks)).flatMap(FeeInfo.estimateSatPerVbyte(btcPerKb:)) }
                return .success(FeeInfo(minimum: minimum, suggested: estimate(6), fast: estimate(2), slow: estimate(24)))
            } catch let problem as ConnectionProblem {
                return .failure(problem)
            } catch {
                return .failure(.classify(error))
            }
        }.value
        switch result {
        case .success(let info): return info
        case .failure(let problem): throw await ConnectionCheck.diagnose(problem, url: server.url)
        }
    }

    public func draft(_ request: SendRequest, minimumFeeRate: SatPerVB, spendingOneOf: [String]) throws(SendProblem) -> PSBTDraft {
        try draftPSBT(request, minimumFeeRate: minimumFeeRate, spendingOneOf: spendingOneOf)
    }

    public func draftSpeedUp(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB, adding: String?) throws(SendProblem) -> PSBTDraft {
        try draftSpeedUpPSBT(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate, adding: adding)
    }

    public func speedUpCoins(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> [SpeedUpCoin] {
        try speedUpCoins(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate, canSpend: nil)
    }

    public func cancelMinimumFeeRate(_ txid: String, minimumFeeRate: SatPerVB) throws(SendProblem) -> SatPerVB {
        try cancelSetup(txid).minimum(minimumFeeRate)
    }

    public func draftCancel(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> PSBTDraft {
        try draftCancelPSBT(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate)
    }

    public func broadcast(_ ready: SignedPSBT.Ready, server: ServerConfig) async throws(BroadcastProblem) -> String {
        do {
            try ConnectionCheck.validate(server)
        } catch {
            throw .connection(error)
        }
        let result = await Task.detached { () -> Result<String, BroadcastProblem> in
            let client: ElectrumClient
            do {
                client = try ConnectionCheck.connect(server)
                // Never hand a transaction to a server that is not on the BLAKE2b chain.
                _ = try ConnectionCheck.verify(client)
            } catch let problem as ConnectionProblem {
                return .failure(.connection(problem))
            } catch {
                return .failure(.connection(.classify(error)))
            }
            return self.broadcast(ready,
                                  send: { try client.transactionBroadcast(tx: ready.transaction).description },
                                  lookup: { Self.lookup(ready.txid, server) })
        }.value
        switch result {
        case .success(let txid): return txid
        case .failure(.connection(let problem)): throw .connection(await ConnectionCheck.diagnose(problem, url: server.url))
        case .failure(let problem): throw problem
        }
    }

    /// The broadcast on an open connection, apart from connecting, so tests can stand in for
    /// the server.
    func broadcast(_ ready: SignedPSBT.Ready, send: () throws -> String,
                   lookup: () -> BroadcastLookup) -> Result<String, BroadcastProblem> {
        do {
            let txid = try send()
            guard txid == ready.txid else { return .failure(.txidMismatch(txid)) }
        } catch {
            // A failed call does not mean nothing was sent: the connection can break after
            // the server got the transaction, and electrum-client's own retry of a sent
            // transaction is refused as already known. So the server is asked first.
            switch lookup() {
            case .found:
                break
            case .notFound:
                if let electrum = error as? ElectrumError, electrum.isServerAnswer {
                    return .failure(.refused("\(error)"))
                }
                // Not there yet does not mean never: the transaction may still be on its way
                // in on the broken connection. The next sync tells, as for an unknown outcome.
                return .failure(.outcomeUnknown("\(error); the server does not have it yet"))
            case .unreachable(let detail):
                return .failure(.outcomeUnknown("\(error); asking again: \(detail)"))
            }
        }
        // Shown at once as unconfirmed; the next sync confirms it.
        wallet.applyUnconfirmedTxs(unconfirmedTxs: [
            UnconfirmedTx(tx: ready.transaction, lastSeen: UInt64(Date.now.timeIntervalSince1970)),
        ])
        _ = try? wallet.persist(persister: persister)
        return .success(ready.txid)
    }

    /// Takes out the unconfirmed payments to the wallet that the server no longer has, as
    /// when every node dropped one from its mempool (db-40). A full scan never does: it does
    /// not tell BDK which transactions it expects, so it cannot say one is missing.
    private func forgetDropped(_ client: ElectrumClient) throws {
        try forgetDropped { txid in
            do {
                _ = try client.transactionGetRaw(txid: txid)
                return true
            } catch let error as ElectrumError where error.isServerAnswer {
                return false
            }
        }
    }

    /// The wallet's own sends stay, dropped or not (your decision 26 Oct, db-40). A dropped
    /// send is not cancelled: anyone who has it can broadcast it again. Kept, its coins stay
    /// spent, so a new payment cannot use other coins and pay a second time. Speed up and
    /// Cancel payment still replace it; until then it is marked as dropped. A transaction that
    /// pays only the wallet goes like a payment to it: there is no one to pay twice, and without
    /// a recipient it has no buttons, so its coins would stay unconfirmed for good. A cancel
    /// that goes brings back the payment it replaced, which can then confirm again.
    func forgetDropped(now: Date = .now, serverHas: (Txid) throws -> Bool) throws {
        var gone: [EvictedTx] = []
        var ownDropped: Set<String> = []
        for canonical in wallet.transactions() {
            guard case .unconfirmed(let seen) = canonical.chainPosition, let seen,
                  now.timeIntervalSince1970 - TimeInterval(seen) > Self.droppedAfter else { continue }
            let txid = canonical.transaction.computeTxid()
            guard try !serverHas(txid) else { continue }
            let tx = canonical.transaction
            let paysSomeoneElse = wallet.sentAndReceived(tx: tx).sent.toSat() > 0
                && !tx.output().allSatisfy { wallet.isMine(script: $0.scriptPubkey) }
            if !paysSomeoneElse {
                DebugLog.log("sync: the server no longer has a transaction, dropped")
                gone.append(EvictedTx(txid: txid, evictedAt: UInt64(now.timeIntervalSince1970)))
            } else {
                DebugLog.log("sync: the server no longer has an own send, kept as dropped")
                ownDropped.insert("\(txid)")
            }
        }
        if !gone.isEmpty { wallet.applyEvictedTxs(evictedTxs: gone) }
        droppedSends = ownDropped
    }

    /// Asks the server, on a new connection, whether it has the transaction.
    static func lookup(_ txid: String, _ server: ServerConfig) -> BroadcastLookup {
        do {
            let client = try ConnectionCheck.connect(server)
            _ = try ConnectionCheck.verify(client)
            do {
                _ = try client.transactionGetRaw(txid: try Txid.fromString(hex: txid))
                return .found
            } catch let error as ElectrumError where error.isServerAnswer {
                // The server's own answer: it has no such transaction.
                return .notFound
            }
        } catch {
            return .unreachable("\(error)")
        }
    }

    public func nextReceiveAddress() -> String {
        let info = wallet.nextUnusedAddress(keychain: .external)
        _ = try? wallet.persist(persister: persister)
        return "\(info.address)"
    }

    /// BDK marks the change address of every draft it builds as used, in memory only, so a
    /// draft that is never sent pushes the next draft's change one address further on, and
    /// enough of them in one run put change beyond a restore's gap limit (db-62). One draft
    /// is open at a time, and a sent one is in the wallet's transactions, where a mark cannot
    /// be undone, so every draft starts by releasing the marks: change goes to the first
    /// change address no transaction has used.
    func releaseDraftChange() {
        guard let last = wallet.derivationIndex(keychain: .internal) else { return }
        for index in 0...last {
            _ = wallet.unmarkUsed(keychain: .internal, index: index)
        }
    }

    public func owns(address: String) -> Bool {
        guard let script = try? Address(address: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                        network: .bitcoin).scriptPubkey() else { return false }
        return wallet.isMine(script: script)
    }

    public func consolidationAddress() -> String {
        let info = wallet.nextUnusedAddress(keychain: .internal)
        _ = try? wallet.persist(persister: persister)
        return "\(info.address)"
    }

    // MARK: Reading the wallet

    public func receiveAddress(index: UInt32) -> String {
        "\(wallet.peekAddress(keychain: .external, index: index).address)"
    }

    public func changeAddress(index: UInt32) -> String {
        "\(wallet.peekAddress(keychain: .internal, index: index).address)"
    }

    func receiveScript(index: UInt32) -> Data {
        wallet.peekAddress(keychain: .external, index: index).address.scriptPubkey().toBytes()
    }

    func coins() -> [Coin] {
        wallet.listUnspent().map(coin(from:))
    }

    func coin(from output: LocalOutput) -> Coin {
        let parent = try? wallet.getTx(txid: output.outpoint.txid)
        // An output whose transaction is missing counts as coinbase, so it stays locked.
        let isCoinbase = parent?.transaction.isCoinbase() ?? true
        return Coin(txid: "\(output.outpoint.txid)", vout: output.outpoint.vout, value: output.txout.value.toSat(),
                    isCoinbase: isCoinbase, confirmationHeight: Self.height(output.chainPosition),
                    isChange: output.keychain == .internal, time: Self.time(output.chainPosition))
    }

    func history() -> [HistoryEntry] {
        wallet.transactions().map { canonical in
            let amounts = wallet.sentAndReceived(tx: canonical.transaction)
            let toSelf = amounts.sent.toSat() > 0
                && canonical.transaction.output().allSatisfy { wallet.isMine(script: $0.scriptPubkey) }
            return HistoryEntry(txid: "\(canonical.transaction.computeTxid())", received: amounts.received.toSat(),
                                sent: amounts.sent.toSat(), confirmationHeight: Self.height(canonical.chainPosition),
                                time: Self.time(canonical.chainPosition), toSelf: toSelf,
                                fee: amounts.sent.toSat() > 0 ? try? wallet.calculateFee(tx: canonical.transaction).toSat() : nil,
                                inputCount: canonical.transaction.input().count)
        }
        .sorted { ($0.confirmationHeight ?? .max) > ($1.confirmationHeight ?? .max) }
    }

    private static func height(_ position: ChainPosition) -> UInt32? {
        if case .confirmed(let block, _) = position { return block.blockId.height }
        return nil
    }

    private static func time(_ position: ChainPosition) -> Date? {
        switch position {
        case .confirmed(let block, _): Date(timeIntervalSince1970: TimeInterval(block.confirmationTime))
        case .unconfirmed(let seen): seen.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        }
    }
}

/// Counts the addresses a full scan takes up. BDK calls it as the scan asks the server about
/// each one, in batches of `batchSize`, from the scan's thread.
final class AddressCounter: FullScanScriptInspector, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let progress: SyncProgress

    init(_ progress: @escaping SyncProgress) { self.progress = progress }

    func inspect(keychain: KeychainKind, index: UInt32, script: Script) {
        let now = lock.withLock {
            count += 1
            return count
        }
        progress(now)
    }
}

extension ElectrumError {
    /// An error the server sent back, as opposed to one on the way there (connection,
    /// timeout, TLS). electrum-client does not retry these.
    var isServerAnswer: Bool {
        if case .Protocol = self { return true }
        return false
    }
}
