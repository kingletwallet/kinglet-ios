import Foundation
import Observation

/// Where the wallet is kept on the device. The app's keeps the descriptors in the Keychain
/// and the database and pending sends in Application Support; tests keep them in memory.
@MainActor
public protocol WalletStorage {
    /// The descriptor text as the user imported it, nil when no wallet is imported. Throws
    /// when it may be there but cannot be read now.
    func loadDescriptors() throws -> String?
    /// Throws when the text was not stored.
    func saveDescriptors(_ text: String) throws
    /// Opens the wallet's database, or creates it.
    func openWallet(_ descriptors: WalletDescriptors) throws -> WalletSource
    /// Forgets the descriptors and deletes the database.
    func forgetWallet()
    func loadPendingSends() -> [PendingSend]
    /// An empty list removes what is stored.
    func savePendingSends(_ sends: [PendingSend])
    /// The user's notes on coins and transactions.
    func loadNotes() -> WalletNotes
    /// Empty removes what is stored.
    func saveNotes(_ notes: WalletNotes)
    /// The txids of the wallet's sends of everything (Send all), which a speed up must know.
    func loadSendsAll() -> Set<String>
    func saveSendsAll(_ txids: Set<String>)
    /// Deletes the wallet's database only, keeping its keys, notes and pending sends: the
    /// next sync fetches the history again.
    func forgetDatabase()
}

public extension WalletStorage {
    func loadSendsAll() -> Set<String> { [] }
    func saveSendsAll(_ txids: Set<String>) {}
    func forgetDatabase() {}
}

/// Why a wallet in the list has no descriptors to open, so it can say so rather than wait
/// for a sync that cannot come.
public enum KeysProblem: Equatable, Sendable {
    /// Not on this phone: a restored phone's Keychain, or an earlier build's name for them.
    case missing
    /// There may be keys, but they could not be read. The next launch may read them.
    case unreadable
}

/// The imported wallet and its last known state.
///
/// The descriptors are stored as the text the user imported and parsed again on every
/// launch, so a stored value passes the same checks as a pasted one.
@MainActor
@Observable
public final class WalletStore {
    public private(set) var descriptors: WalletDescriptors?
    public private(set) var snapshot: WalletSnapshot?
    public var syncing: Bool { running != nil }
    /// Pull to refresh draws the system's spinner, so the app hides its own while one waits.
    public var showsOwnSpinner: Bool { syncing && pullsWaiting == 0 }
    private var pullsWaiting = 0
    public private(set) var syncProblem: ConnectionProblem?
    /// When the last sync succeeded, in this run of the app: the lists say how fresh they are.
    public private(set) var syncedAt: Date?
    /// Addresses the running sync has asked the server about, so a long first sync shows
    /// that it is getting on. 0 until the first is asked, and when no sync runs.
    public private(set) var addressesChecked = 0
    public private(set) var openProblem: String?
    /// Set when this is a wallet in the list whose descriptors cannot be had.
    public internal(set) var keysProblem: KeysProblem?
    /// The built-in example wallet is shown. Never stored: it never coexists with a real one.
    public private(set) var isDemo = false
    /// Sends whose outcome is unknown (db-34), oldest first, kept until a sync settles them.
    /// Each was made to spend a coin that all earlier ones spend, so that coin is in all of
    /// them, and a new send that spends it too conflicts with every one: at most one can
    /// ever confirm, and the user can never pay twice.
    public private(set) var pendingSends: [PendingSend] = []
    /// Said once on the home screen after a sync settled pending sends.
    public var settledNotice: PendingSend.Settled?
    /// The user's notes on coins and transactions (db-18). A spent coin keeps its note: the
    /// coin comes back if its send never confirms. Forgotten with the wallet, so a new
    /// import starts without notes, like it starts without history (db-d14).
    public private(set) var notes = WalletNotes()
    private let storage: WalletStorage
    private var source: WalletSource?
    /// The wallet's sends of everything, kept here as well as on disk: a write that fails
    /// must not make a later Send all forget an earlier one.
    private var sendsAll: Set<String> = []
    /// Bumped whenever the wallet is replaced or removed, so a sync still running for the
    /// old wallet can neither write its result into the new one nor block the new one's sync.
    private var generation = 0
    /// The sync in flight and the server it asked. Another request for the same server waits
    /// for it instead of being dropped; one for a different server runs after it.
    private var running: (id: Int, server: ServerConfig, task: Task<Void, Never>)?
    private var nextRunID = 0

    public init(storage: WalletStorage) {
        self.storage = storage
        let text: String?
        do {
            text = try storage.loadDescriptors()
        } catch {
            keysProblem = .unreadable
            return
        }
        guard let text, let parsed = try? DescriptorImport.parse(text) else { return }
        open(parsed)
        pendingSends = storage.loadPendingSends()
        notes = storage.loadNotes()
    }

    public func note(for coin: Coin) -> String? { notes.coins[coin.outpoint] }

    public func note(forTransaction txid: String) -> String? { notes.transactions[txid] }

    /// The note of the send that `coin` is change from, shown as "Change from Rent". Read
    /// from the transaction each time, so the change follows when the note is edited.
    public func changeSource(of coin: Coin) -> String? {
        coin.isChange ? notes.transactions[coin.txid] : nil
    }

    /// Gives every coin in `coins` the same note; an empty text removes it.
    public func setNote(_ text: String, for coins: [Coin]) {
        var new = notes
        for coin in coins { new.coins[coin.outpoint] = UserNote.normalized(text) }
        setNotes(new)
    }

    /// An empty text removes it.
    public func setNote(_ text: String, forTransaction txid: String) {
        var new = notes
        new.transactions[txid] = UserNote.normalized(text)
        setNotes(new)
    }

    /// Adds the notes in a BIP-329 file for this wallet's transactions and their coins. A note
    /// already here stays: an old file can only fill gaps. A spent coin is no longer in the
    /// snapshot, so a coin counts by its transaction.
    public func importNotes(_ data: Data) -> NotesImport {
        guard let snapshot, snapshot.syncedHeight != nil else { return .notSynced }
        guard let file = NoteFile.notes(in: data) else { return .notANotesFile }
        let txids = Set(snapshot.history.map(\.txid))
        var new = notes
        for (txid, note) in file.transactions where txids.contains(txid) && new.transactions[txid] == nil {
            new.transactions[txid] = note
        }
        for (outpoint, note) in file.coins where new.coins[outpoint] == nil {
            if txids.contains(String(outpoint.prefix { $0 != ":" })) { new.coins[outpoint] = note }
        }
        let added = new.transactions.count + new.coins.count - notes.transactions.count - notes.coins.count
        if added > 0 { setNotes(new) }
        return .added(added)
    }

    /// The demo's notes last until the demo is left and are never stored.
    private func setNotes(_ new: WalletNotes) {
        notes = new
        if !isDemo { storage.saveNotes(new) }
    }

    /// The coins every pending payment spends; a new send spends one of them. Only payments
    /// count: a consolidation, speed up or cancel binds nothing. A payment that shares no
    /// coin with the first can only come from storage written before 0.1.11, where a
    /// consolidation or speed up was stored as a payment, so it does not narrow them: with
    /// it the shared coins would be none, and a new payment would no longer have to
    /// conflict with the one that may be out.
    public var pendingCoins: [String] {
        let payments = pendingSends.filter(\.binds)
        guard let first = payments.first else { return [] }
        let binding = payments.filter { !Set($0.inputs).isDisjoint(with: first.inputs) }
        return first.inputs.filter { coin in binding.allSatisfy { $0.inputs.contains(coin) } }
    }

    /// Whether a payment to someone may be out, not only a consolidation, speed up or cancel.
    public var waitsOnPayment: Bool { pendingSends.contains(where: \.binds) }

    /// Every coin a pending send spends, binding or not. Spending one of them again, even
    /// in a consolidation, means only one of the two transactions can confirm.
    public var pendingInputs: Set<String> { Set(pendingSends.flatMap(\.inputs)) }

    /// Whether Send from `coins` would be refused, said before the user fills in the send
    /// (db-18). Coins marks the pending coins. Consolidate is not asked: it pays no one.
    /// A successful sync settles every pending send, so its coins are still the wallet's.
    public func choiceMissesPendingSend(_ coins: Set<String>) -> Bool {
        let pending = pendingCoins
        return !pending.isEmpty && !pending.contains(where: coins.contains)
    }

    private func setPending(_ sends: [PendingSend]) {
        pendingSends = sends
        storage.savePendingSends(sends)
    }

    /// Reads keys that could not be read before, such as before the phone's first unlock.
    public func retryKeys() {
        guard keysProblem == .unreadable else { return }
        let text: String?
        do {
            text = try storage.loadDescriptors()
        } catch {
            return
        }
        guard let text, let parsed = try? DescriptorImport.parse(text) else {
            keysProblem = .missing
            return
        }
        keysProblem = nil
        open(parsed)
        pendingSends = storage.loadPendingSends()
        notes = storage.loadNotes()
    }

    /// The same wallet, now with its key origin: a watch-only import becomes one that can
    /// send. Its notes stay. The database is made again for the new descriptors, so the next
    /// sync fetches its history.
    func addOrigin(_ parsed: WalletDescriptors) throws(AddWalletProblem) {
        guard let current = descriptors, !current.canSend, parsed.canSend else {
            throw .couldNotOpen("not a watch-only wallet")
        }
        do {
            try storage.saveDescriptors("\(parsed.external)\n\(parsed.internal)")
        } catch {
            throw .couldNotOpen("Its keys could not be saved on this phone.")
        }
        generation += 1
        running = nil
        source = nil
        snapshot = nil
        syncedAt = nil
        storage.forgetDatabase()
        open(parsed)
        if descriptors == parsed { return }
        // It did not open: back to the watch-only wallet, in the Keychain too, rather than a
        // wallet with nothing to show that opens as the new one at the next launch. Its
        // database is gone, so the next sync fetches its history again. Should the Keychain
        // refuse the old keys now, the next launch opens the wallet with its origin, the one
        // the user added; and should the old one not open either, the wallet shows why.
        let problem = openProblem ?? "the wallet did not open"
        try? storage.saveDescriptors("\(current.external)\n\(current.internal)")
        storage.forgetDatabase()
        open(current)
        throw .couldNotOpen(problem)
    }

    /// Replaces any existing wallet with the parsed descriptors.
    public func adopt(_ parsed: WalletDescriptors) {
        remove()
        do {
            try storage.saveDescriptors("\(parsed.external)\n\(parsed.internal)")
        } catch {
            openProblem = "Its keys could not be saved on this phone."
            return
        }
        open(parsed)
    }

    /// Only when no wallet is imported, so the demo can never be mistaken for, or replace,
    /// a real wallet.
    public func startDemo() {
        guard descriptors == nil, let demo = try? DemoWallet() else { return }
        generation += 1
        running = nil
        source = demo
        descriptors = demo.descriptors
        snapshot = demo.snapshot()
        isDemo = true
    }

    public func leaveDemo() {
        guard isDemo else { return }
        generation += 1
        running = nil
        isDemo = false
        source = nil
        descriptors = nil
        snapshot = nil
        syncProblem = nil
        syncedAt = nil
        notes = WalletNotes()
    }

    public func remove() {
        if isDemo { return leaveDemo() }
        generation += 1
        running = nil
        source = nil
        descriptors = nil
        keysProblem = nil
        snapshot = nil
        syncProblem = nil
        syncedAt = nil
        settledNotice = nil
        setPending([])
        notes = WalletNotes()
        sendsAll = []
        storage.saveNotes(WalletNotes())
        storage.forgetWallet()
    }

    /// Returns when the wallet has synced with `server`, so pull to refresh keeps its spinner
    /// until then even when it joins a sync that was already running.
    public func sync(_ server: ServerConfig) async {
        while let current = running {
            if current.server == server {
                DebugLog.log("sync: joins the one already running")
                return await current.task.value
            }
            DebugLog.log("sync: waits for the one to the previous server")
            await current.task.value
        }
        guard let source else { return }
        nextRunID += 1
        let id = nextRunID
        let task = Task { await perform(server, source: source, id: id) }
        running = (id, server, task)
        await task.value
    }

    /// Pull to refresh: a sync whose progress the system's spinner shows.
    public func refresh(_ server: ServerConfig) async {
        pullsWaiting += 1
        defer { pullsWaiting -= 1 }
        await sync(server)
    }

    private func perform(_ server: ServerConfig, source: WalletSource, id: Int) async {
        let started = generation
        // "Not sent" only for the sends known as this sync begins: one whose outcome turns
        // unknown while it runs may reach the server after the sync has read the history,
        // which then says nothing about it. A send the history has went out, whenever it came.
        let known = Set(pendingSends.map(\.txid))
        // The old error would otherwise stay up while the new attempt runs, and read as its result.
        syncProblem = nil
        addressesChecked = 0
        let progress: SyncProgress = { [weak self] count in
            Task { @MainActor in self?.progressed(count, run: id) }
        }
        let result: Result<WalletSnapshot, ConnectionProblem>
        do {
            result = .success(try await source.sync(server, progress: progress))
        } catch {
            result = .failure(error)
        }
        if running?.id == id {
            running = nil
            addressesChecked = 0
        }
        guard started == generation else { return }
        switch result {
        case .success(let s):
            snapshot = s
            syncProblem = nil
            syncedAt = .now
            let settling = pendingSends.filter { known.contains($0.txid) || $0.settle(after: s) == .sent }
            if !settling.isEmpty {
                // Said only of payments: a speed up or cancel that did not go out leaves the
                // payment it replaces, which may well be out.
                let settled = settling.filter(\.binds).map { $0.settle(after: s) }
                if !settled.isEmpty { settledNotice = settled.contains(.sent) ? .sent : .notSent }
                let done = Set(settling.map(\.txid))
                setPending(pendingSends.filter { !done.contains($0.txid) })
            }
        case .failure(let e):
            syncProblem = e
        }
    }

    /// Only the running sync's count, and only upwards: the hops to the main actor may come
    /// in another order than the counts, and late ones after the sync ended.
    private func progressed(_ count: Int, run id: Int) {
        guard running?.id == id, count > addressesChecked else { return }
        addressesChecked = count
    }

    /// The wallet's whole balance once `draft` is sent: all it holds now, unconfirmed and
    /// locked included, less what the draft pays. Nil when that cannot be told: before the
    /// first sync, while a send of unknown outcome may still go out, and for a speed up,
    /// whose first version is already counted.
    public func balance(after draft: PSBTDraft) -> UInt64? {
        guard pendingSends.isEmpty, draft.replacing == nil,
              let snapshot, snapshot.syncedHeight != nil else { return nil }
        let total = snapshot.balance.total
        return total >= draft.paid ? total - draft.paid : nil
    }

    public func nextReceiveAddress() -> String? {
        source?.nextReceiveAddress()
    }

    public func owns(address: String) -> Bool {
        source?.owns(address: address) ?? false
    }

    public func consolidationAddress() -> String? {
        source?.consolidationAddress()
    }

    public func feeInfo(_ server: ServerConfig) async throws(ConnectionProblem) -> FeeInfo {
        guard let source else { throw .other("no wallet") }
        return try await source.feeInfo(server)
    }

    public func draft(_ request: SendRequest, minimumFeeRate: SatPerVB) throws(SendProblem) -> PSBTDraft {
        guard let source else { throw .other("no wallet") }
        return try source.draft(request, minimumFeeRate: minimumFeeRate, spendingOneOf: pendingCoins)
    }

    /// The chosen coins to the wallet itself. It pays no one, so it cannot pay twice, and an
    /// earlier send that may be on its way does not bind it (user's decision 25 Oct, db-18).
    /// Spending one of that send's coins still settles it on broadcast, as any send does.
    public func draftConsolidation(_ request: SendRequest, minimumFeeRate: SatPerVB) throws(SendProblem) -> PSBTDraft {
        guard let source else { throw .other("no wallet") }
        guard request.coins != nil, request.amount == nil else { throw .failedSelfCheck("not a consolidation") }
        let draft = try source.draft(request, minimumFeeRate: minimumFeeRate, spendingOneOf: [])
        guard draft.recipientIsOwn, draft.change == 0 else { throw .failedSelfCheck("pays someone else") }
        return draft
    }

    /// A replacement of a waiting send that pays `feeRate`. Not tied to pending sends: it pays
    /// no one new, it only replaces a payment already made.
    public func draftSpeedUp(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB,
                             adding: String? = nil) throws(SendProblem) -> PSBTDraft {
        guard let source else { throw .other("no wallet") }
        return try source.draftSpeedUp(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate, adding: adding)
    }

    public func speedUpCoins(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> [SpeedUpCoin] {
        guard let source else { throw .other("no wallet") }
        return try source.speedUpCoins(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate)
    }

    public func cancelMinimumFeeRate(_ txid: String, minimumFeeRate: SatPerVB) throws(SendProblem) -> SatPerVB {
        guard let source else { throw .other("no wallet") }
        return try source.cancelMinimumFeeRate(txid, minimumFeeRate: minimumFeeRate)
    }

    /// The cancel of a waiting send. Like Speed up, not tied to pending sends: it pays no one.
    /// It carries a note saying what it cancelled, which the user can change.
    public func draftCancel(_ txid: String, feeRate: SatPerVB, minimumFeeRate: SatPerVB) throws(SendProblem) -> PSBTDraft {
        guard let source else { throw .other("no wallet") }
        let draft = try source.draftCancel(txid, feeRate: feeRate, minimumFeeRate: minimumFeeRate)
        return draft.noting(Self.cancelNote(was: notes.transactions[txid], amount: draft.replacing?.previousAmount ?? 0))
    }

    /// In Transactions a cancel is otherwise only "Sent to yourself" (your decision 27 Oct,
    /// db-40): the cancelled payment's own note, or its amount.
    static func cancelNote(was note: String?, amount: UInt64) -> String {
        note.map { String(localized: "Cancelled: \($0)", bundle: .module, comment: "Note on a cancel. The cancelled payment's own note follows.") }
            ?? String(localized: "Cancelled payment of \(XBTAmount.string(amount))", bundle: .module,
                      comment: "Note on a cancel of a payment without a note. An amount in XBT follows.")
    }

    /// `binds` says whether the send pays someone, so that it binds later payments while
    /// its outcome is unknown.
    public func broadcast(_ ready: SignedPSBT.Ready, server: ServerConfig,
                          binds: Bool = true) async throws(BroadcastProblem) -> String {
        guard let source else { throw .refused("no wallet") }
        let started = generation
        do {
            let txid = try await source.broadcast(ready, server: server)
            // Removed or replaced while sending (Try again on the home screen): the result
            // belongs to the old wallet, and the new one learns of it from its own sync.
            guard started == generation else { return txid }
            snapshot = source.snapshot()
            // A pending send that shares a coin with the new one can never confirm now. The
            // rest still can, and stay: a consolidation of other coins, or all of them after
            // a speed up that does not spend the coin a payment is bound to.
            let spent = Set(ready.transaction.input().map { "\($0.previousOutput.txid):\($0.previousOutput.vout)" })
            let left = pendingSends.filter { Set($0.inputs).isDisjoint(with: spent) }
            if left.count < pendingSends.count { setPending(left) }
            return txid
        } catch {
            // A txid mismatch is kept too: the server took the transaction and may have it.
            if started == generation, error.mayHaveGoneOut,
               !pendingSends.contains(where: { $0.txid == ready.txid }) {
                setPending(pendingSends + [PendingSend(ready, binds: binds)])
            }
            throw error
        }
    }

    /// Sends `ready`, signed from `draft`, and puts the draft's note on it. A speed up without
    /// a note of its own keeps the replaced send's, since it is the same payment. Kept also
    /// when the outcome is unknown, so the note is there if it went out.
    public func broadcast(_ ready: SignedPSBT.Ready, for draft: PSBTDraft,
                          server: ServerConfig) async throws(BroadcastProblem) -> String {
        let started = generation
        let note = draft.note ?? draft.replacing.flatMap { notes.transactions[$0.txid] }
        // Only a new payment to someone binds: not a send to the wallet itself, a speed up
        // or a cancel.
        let binds = !draft.recipientIsOwn && draft.replacing == nil
        do {
            let txid = try await broadcast(ready, server: server, binds: binds)
            if started == generation {
                if let note { setNote(note, forTransaction: ready.txid) }
                if draft.sendsAll { rememberSendAll(ready.txid) }
            }
            return txid
        } catch {
            if started == generation, error.mayHaveGoneOut {
                if let note { setNote(note, forTransaction: ready.txid) }
                if draft.sendsAll { rememberSendAll(ready.txid) }
            }
            throw error
        }
    }

    private func rememberSendAll(_ txid: String) {
        sendsAll.insert(txid)
        storage.saveSendsAll(sendsAll)
        source?.knowSendsAll(sendsAll)
    }

    /// Sends the newest pending payment again, or without one the newest pending send: the
    /// same transaction, so it cannot pay twice. The card says a payment may have been sent,
    /// so that is the one Send again is about.
    public func retryPending(_ server: ServerConfig) async throws(BroadcastProblem) {
        guard let last = pendingSends.last(where: \.binds) ?? pendingSends.last else { return }
        let ready: SignedPSBT.Ready
        do {
            ready = try last.ready()
        } catch {
            throw .refused("\(error)")
        }
        _ = try await broadcast(ready, server: server, binds: last.binds)
    }

    private func open(_ parsed: WalletDescriptors) {
        do {
            let opened = try storage.openWallet(parsed)
            sendsAll.formUnion(storage.loadSendsAll())
            opened.knowSendsAll(sendsAll)
            source = opened
            descriptors = parsed
            snapshot = opened.snapshot()
            openProblem = nil
        } catch {
            openProblem = "\(error)"
        }
    }
}
