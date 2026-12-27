import KingletKit
import SwiftUI

/// Home once a wallet is imported: the balance, Receive and Send, and the way to the
/// transactions. Everything else lives behind Settings, so the default stays plain.
struct WalletHomeView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(ServerStore.self) private var server
    @Environment(WalletList.self) private var wallets
    @State private var receiving = false
    @State private var removingKeyless = false
    @State private var sending = false
    @State private var sendRefused = false
    @Environment(\.openRoute) private var openRoute
    @State private var watchOnlyRefused = false
    @State private var retrying = false
    @State private var retryProblem: BroadcastProblem?
    @State private var speedingUp: WaitingSend?
    @State private var notSpendableYet = false
    @AppStorage("showDetails") private var showDetails = false

    /// Cards for what waits for a block, between the balance and the buttons.
    private var hasWaitingCards: Bool { wallet.snapshot?.hasSendsWaiting ?? false }

    private var nothingToSpend: Bool {
        wallet.snapshot.map { $0.balance.spendable == 0 } ?? true
    }

    /// Only locked mining rewards, nothing waiting for a block.
    private var onlyLocked: Bool {
        wallet.snapshot.map { $0.balance.unconfirmed == 0 && $0.balance.lockedCoinbase > 0 } ?? false
    }

    /// Locked mining rewards besides XBT that waits for a block.
    private var lockedToo: Bool {
        wallet.snapshot.map { $0.balance.unconfirmed > 0 && $0.balance.lockedCoinbase > 0 } ?? false
    }

    /// Nothing at all, not even unconfirmed or locked: Send has no reason to answer a tap.
    private var nothingAtAll: Bool {
        wallet.snapshot.map { $0.balance.total == 0 } ?? true
    }

    /// One card for the sends made elsewhere of one kind. It opens the transaction, or the
    /// list when there are several.
    private func elsewhereCard(_ entries: [HistoryEntry], amount: UInt64, toSelf: Bool) -> some View {
        let route = entries.count == 1 ? Route.transaction(entries[0].txid) : Route.transactions
        return ZStack {
            NavigationLink(value: route) { EmptyView() }
                .opacity(0)
            WaitingSendRow(amount: amount, dropped: false, toSelf: toSelf).waitingCard()
        }
        // The link is invisible, so VoiceOver would not find it: the card itself is the
        // button there.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { openRoute(route) }
        .waitingCardRow()
    }

    var body: some View {
        List {
            Section {
                // Centred over Receive and Send, which are centred too.
                BalanceHeader()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                // What waits for a block, between the balance and the buttons where the eye is. Each card is drawn here, since a row between two clear ones gets no
                // rounded corners from the list. Kinglet's own sends open Speed up; a send
                // made elsewhere opens its transaction.
                ForEach(wallet.snapshot?.waiting ?? []) { send in
                    Button {
                        if wallet.descriptors?.canSend == false { watchOnlyRefused = true } else { speedingUp = send }
                    } label: { WaitingSendRow(send: send).waitingCard() }
                    .buttonStyle(.plain)
                    .waitingCardRow()
                }
                if let outgoing = wallet.snapshot?.outgoing, !outgoing.isEmpty {
                    elsewhereCard(outgoing, amount: outgoing.reduce(UInt64(0)) { $0 + UInt64(-$1.net) }, toSelf: false)
                }
                // Sent to itself with another app: the coins that come back are unconfirmed.
                if let moved = wallet.snapshot?.toSelfElsewhere, !moved.isEmpty {
                    elsewhereCard(moved, amount: moved.reduce(UInt64(0)) { $0 + $1.received }, toSelf: true)
                }
                HStack(spacing: 24) {
                    Button { receiving = true } label: {
                        Label("Receive", systemImage: "arrow.down")
                            .frame(minWidth: 112)
                    }
                    Button {
                        if wallet.descriptors?.canSend == false {
                            watchOnlyRefused = true
                        } else if wallet.server(server) == nil {
                            sendRefused = true
                        } else if nothingToSpend {
                            // The balance shows unconfirmed or locked XBT, which Kinglet does not spend.
                            notSpendableYet = true
                        } else {
                            sending = true
                        }
                    } label: {
                        Label("Send", systemImage: "arrow.up")
                            .frame(minWidth: 112)
                    }
                    .disabled(nothingAtAll)
                    // Grey only at a balance of 0 (21 Oct); black when there is XBT, even if
                    // none can be sent yet, since the tap then says why.
                    .foregroundStyle(nothingAtAll ? Color.secondaryText : Color.black)
                    .alert("Add a server to send", isPresented: $sendRefused) {
                        Button("OK", role: .cancel) {}
                    }
                    .alert(onlyLocked ? "Locked mining rewards" : "Not confirmed yet", isPresented: $notSpendableYet) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        // Locked rewards named here too when some XBT waits for a block as well:
                        // outside Advanced nothing else names them (decision 26 Dec).
                        Text(onlyLocked ? "You can send mining rewards once they are unlocked."
                             : lockedToo ? "You can send once your XBT is confirmed in a block. Locked mining rewards take longer."
                             : "You can send once your XBT is confirmed in a block.")
                    }
                    #if DEBUG
                    .onAppear {
                        if DebugScreen.current == .watchOnlySend { watchOnlyRefused = true }
                        if DebugScreen.current == .lockedOnlySend { notSpendableYet = true }
                    }
                    #endif
                    .alert("This wallet is watch-only", isPresented: $watchOnlyRefused) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text(watchOnlyMessage)
                    }
                }
                // A List shows a button's label as title only unless told otherwise.
                .labelStyle(.titleAndIcon)
                .primaryButton()
                .controlSize(.large)
                .fontWeight(.semibold)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.top, hasWaitingCards ? 24 : 0)
                .padding(.bottom, 36)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
            }
            if wallet.server(server) == nil {
                Section {
                    NavigationLink(value: Route.server) {
                        Label("No server. Add one to update the balance and to send.", systemImage: "externaldrive.connected.to.line.below")
                    }
                    .foregroundStyle(.warning)
                }
            } else if let problem = wallet.syncProblem {
                Section {
                    Label("\(problem.title). \(problem.advice)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.warning)
                }
            }
            if !wallet.pendingSends.isEmpty {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("A payment may have been sent")
                            Text("Check your connection and tap Send again. Sending again cannot pay twice.")
                                .font(.footnote)
                            if let retryProblem {
                                Text(retryProblem.message)
                                    .font(.footnote)
                            }
                        }
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .foregroundStyle(.warning)
                    .listRowSeparator(.hidden)
                    Button("Send again", systemImage: "arrow.clockwise") { Task { await retry() } }
                        .disabled(retrying || wallet.server(server) == nil)
                        .listRowSeparator(.hidden)
                }
            } else if let notice = wallet.settledNotice {
                Section {
                    HStack {
                        Label(notice == .sent ? "Your earlier payment was sent." : "Your earlier payment was not sent. You can send again.",
                              systemImage: notice == .sent ? "checkmark.circle" : "info.circle")
                        Spacer()
                        Button("OK") { wallet.settledNotice = nil }
                    }
                }
            }
            if let problem = wallet.openProblem {
                Section { Text(problem).foregroundStyle(.warning) }
            }
            if let keys = wallet.keysProblem {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(keys == .missing ? "This wallet's keys are not on this phone." : "This wallet's keys could not be read.")
                            if keys == .missing {
                                Text("Remove it and import it again.").font(.footnote)
                            }
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .foregroundStyle(.warning)
                    if keys == .unreadable {
                        Button("Try again", systemImage: "arrow.clockwise") { wallet.retryKeys() }
                            .listRowSeparator(.hidden)
                    }
                    if keys == .missing {
                        Button("Remove wallet", systemImage: "trash", role: .destructive) { removingKeyless = true }
                            .foregroundStyle(.destructive)
                            .confirmationDialog("Remove this wallet from Kinglet?", isPresented: $removingKeyless,
                                                titleVisibility: .visible) {
                                Button("Remove wallet", role: .destructive) {
                                    if let entry = wallets.entry(of: wallet) { wallets.remove(entry.id) }
                                }
                            } message: {
                                Text("Your XBT is not affected. You can import the wallet again.")
                            }
                    }
                }
            }
            Section {
                NavigationLink("Transactions", value: Route.transactions)
                if showDetails, wallet.snapshot != nil {
                    NavigationLink("Coins", value: Route.coins)
                }
            }
        }
        // On the list itself: higher up it reached every sheet presented from here (Receive,
        // Send, Speed up) and the Help sheet, and offered pull to refresh there too.
        .refreshable {
            wallet.retryKeys()
            if let config = wallet.server(server) { await wallet.refresh(config) }
        }
        .sheet(isPresented: $receiving) { ReceiveView() }
        // Like Send: one sheet, and a sync when it closes.
        .sheet(item: $speedingUp, onDismiss: { Task { await sync() } }) { send in
            NavigationStack {
                SpeedUpView(send: send) { speedingUp = nil }
            }
        }
        // Sending is one task in one sheet: form, review, the signer round trip, sent.
        // A send may have changed the balance, so the wallet syncs when it closes.
        .sheet(isPresented: $sending, onDismiss: { Task { await sync() } }) {
            NavigationStack {
                SendView { sending = false }
            }
        }
    }

    private func sync() async {
        guard let config = wallet.server(server) else { return }
        await wallet.sync(config)
    }

    private func retry() async {
        guard let config = wallet.server(server) else { return }
        retrying = true
        defer { retrying = false }
        do throws(BroadcastProblem) {
            try await wallet.retryPending(config)
            retryProblem = nil
        } catch {
            retryProblem = error
        }
    }
}

/// The balance, large: what can be spent, with any unconfirmed or locked amount named
/// under it. Shown only once the wallet has synced; before that 0 would be a false statement.
/// When a wallet was last updated: the time today, the day and time before that.
/// Why Send does nothing in a wallet imported without key origin.
let watchOnlyMessage: LocalizedStringResource = "Kinglet can't send from it because the import does not say which seed it comes from. To send, add the wallet again from your signer."

/// The key origin's fingerprint, or None for a watch-only wallet.
struct FingerprintRow: View {
    let fingerprint: String?

    var body: some View {
        LabeledContent("Fingerprint") {
            if let fingerprint { Text(fingerprint).monospaced() } else { Text("None") }
        }
    }
}

func updatedTime(_ date: Date) -> String {
    date.formatted(Calendar.current.isDateInToday(date) ? .dateTime.hour().minute() : .dateTime.day().month().hour().minute())
}

private struct BalanceHeader: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(ServerStore.self) private var server
    @AppStorage("showDetails") private var showDetails = false

    var body: some View {
        VStack(spacing: 6) {
            if let snapshot = wallet.snapshot, snapshot.syncedHeight != nil {
                // Everything, with payments from others that can still vanish named under it,
                // and locked mining rewards in Advanced (db-d47, 26 Dec). The wallet's own unconfirmed coins,
                // change from a send, get no line: the waiting send's card below says what
                // happened, and Send says why it waits (decision 26 Dec).
                let balance = snapshot.balance
                let incoming = snapshot.incomingUnconfirmed
                AmountText(sats: balance.total)
                    .font(.largeTitle.weight(.semibold))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                if incoming > 0 {
                    Text("\(XBT.format(incoming)) incoming, not confirmed")
                        .foregroundStyle(.secondaryText)
                }

                // Only in Advanced (decision 26 Dec): few wallets have them, and Send says why
                // they cannot be sent yet.
                if showDetails, balance.lockedCoinbase > 0 {
                    Text("\(XBT.format(balance.lockedCoinbase)) locked mining rewards")
                        .foregroundStyle(.secondaryText)
                }
                if wallet.syncProblem != nil {
                    Group {
                        if let updated = wallet.syncedAt {
                            Text("Not updated since \(updatedTime(updated))")
                        } else {
                            Text("Not updated")
                        }
                    }
                    .foregroundStyle(.warning)
                }
            } else {
                // Pull to refresh draws its own spinner, so this one only when none is drawn.
                if wallet.showsOwnSpinner {
                    ProgressView().controlSize(.large)
                }
                Text(wallet.syncing ? "Syncing" : wallet.server(server) == nil ? "Set your server to see the balance" : "Not synced yet")
                    .font(.title3)
                    .foregroundStyle(.secondaryText)
                if wallet.syncing, let checked = wallet.addressesCheckedText {
                    Text(checked)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(.top, 24)
        // With cards below, the gap to the buttons is under the cards.
        .padding(.bottom, wallet.snapshot?.hasSendsWaiting == true ? 28 : 56)
        .overlay(alignment: .topTrailing) {
            if wallet.showsOwnSpinner && wallet.snapshot?.syncedHeight != nil {
                ProgressView().controlSize(.small)
            }
        }
    }
}

/// The address to be paid to, with a modest QR code for another device to scan.
struct ReceiveView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss
    @State private var address: String?
    @State private var copied = false
    // Tapped in the demo, for the alert that says why nothing happens.
    @State private var demoCopyRefused = false
    @State private var demoShareRefused = false

    var body: some View {
        NavigationStack {
            // Scrolls, so the medium height shows the code and address and the sheet can grow.
            ScrollView {
            VStack(spacing: 20) {
                if wallet.isDemo {
                    // The demo key is BIP84's published test key: anyone can spend what is
                    // sent to its addresses, on XBT and on bitcoin alike.
                    Label("Demo address. Never send funds to it.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(.accentFill, in: .rect(cornerRadius: 12))
                }
                if let address {
                    // Above the code, apart from the buttons below it.
                    AddressText(address: address, alignment: .center)
                    if let image = QRImage.make(address.uppercased()) {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 160, height: 160)
                            .padding(10)
                            .background(.white, in: .rect(cornerRadius: 8))
                            .accessibilityLabel("QR code of the receive address")
                    }
                    HStack(spacing: 12) {
                        Button {
                            if wallet.isDemo { demoCopyRefused = true; return }
                            UIPasteboard.general.string = address
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .primaryButton()
                        .foregroundStyle(.black)
                        .sensoryFeedback(.success, trigger: copied) { _, new in new }
                        .alert("Copy is off in the demo", isPresented: $demoCopyRefused) {
                            Button("OK", role: .cancel) {}
                        } message: {
                            Text("Money sent to this address would not reach you.")
                        }
                        // In the demo the address must not leave the app without the warning, so
                        // both buttons only explain why they do nothing.
                        if wallet.isDemo {
                            Button { demoShareRefused = true } label: {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .secondaryButton()
                            .alert("Share is off in the demo", isPresented: $demoShareRefused) {
                                Button("OK", role: .cancel) {}
                            } message: {
                                Text("Money sent to this address would not reach you.")
                            }
                        } else {
                            ShareLink(item: address) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .secondaryButton()
                        }
                    }
                    Text("This address is shown until it receives XBT. Then a new one appears.")
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            }
            .navigationTitle("Receive")
            .gradientTitle()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            // The first address nobody has paid yet; a new one only after this one is used,
            // so no stretch of unused addresses can outrun a restore's gap limit.
            .task { address = wallet.nextReceiveAddress() }
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// The wallet's transactions; with Advanced also their txids and heights.
struct TransactionsView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(ServerStore.self) private var server
    @AppStorage("showDetails") private var showDetails = false

    var body: some View {
        List {
            if let snapshot = wallet.snapshot {
                Section {
                    if snapshot.history.isEmpty {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(snapshot.syncedHeight != nil ? "No transactions yet" : wallet.syncing ? "Syncing" : "Not synced yet")
                                if snapshot.syncedHeight == nil, wallet.syncing, let checked = wallet.addressesCheckedText {
                                    Text(checked).font(.footnote)
                                }
                            }
                            .foregroundStyle(.secondaryText)
                            if snapshot.syncedHeight == nil && wallet.showsOwnSpinner {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    ForEach(snapshot.history) { entry in
                        NavigationLink(value: Route.transaction(entry.txid)) {
                            TransactionRow(entry: entry, note: wallet.note(forTransaction: entry.txid))
                        }
                    }
                } footer: {
                    if let updated = wallet.syncedAt {
                        let time = updatedTime(updated)
                        if showDetails, let height = snapshot.syncedHeight {
                            Text("Updated \(time), block \(height.formatted())")
                        } else {
                            Text("Updated \(time)")
                        }
                    }
                }
            }
        }
        .navigationTitle("Transactions")
        .gradientTitle()
        .refreshable {
            if let config = wallet.server(server) { await wallet.refresh(config) }
        }
    }
}

/// Laid out like a coin's row: the date, then Unconfirmed if so, then the user's note.
private struct TransactionRow: View {
    let entry: HistoryEntry
    let note: String?
    /// It confirmed while the row was on screen: Confirmed shows for a moment.
    @State private var justConfirmed = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                if let time = entry.time {
                    RowDate(date: time)
                }
                // Sent or received shows in the sign and colour of the amount. A send to the
                // wallet itself costs only the fee, and says so, so it is not read as a loss.
                if entry.toSelf {
                    Text("To yourself")
                        .font(.caption)
                        .foregroundStyle(.secondaryText)
                }
                if entry.confirmationHeight == nil {
                    Text("Unconfirmed")
                        .font(.caption)
                        .foregroundStyle(.secondaryText)
                        .waitingPulse()
                } else if justConfirmed {
                    // Not a Label: in a List its icon gets a column of its own, far from the text.
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.positive)
                        Text("Confirmed")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondaryText)
                    .transition(.asymmetric(insertion: .scale(scale: 0.6, anchor: .leading).combined(with: .opacity),
                                            removal: .opacity))
                }
                if let note {
                    Text(note)
                        .font(.caption)
                }
            }
            Spacer()
            AmountText(sats: entry.net.magnitude, sign: entry.net >= 0 ? "+" : "−", color: entry.net >= 0 ? .positive : .primary,
                       showsUnit: false)
                .rowAmount()
        }
        .sensoryFeedback(.success, trigger: justConfirmed) { _, new in new }
        .onChange(of: entry.confirmationHeight == nil) { waited, waits in
            guard waited, !waits else { return }
            withAnimation(.spring(duration: 0.4, bounce: 0.4)) { justConfirmed = true }
        }
        .task(id: justConfirmed) {
            guard justConfirmed else { return }
            try? await Task.sleep(for: .seconds(4))
            withAnimation { justConfirmed = false }
        }
    }
}

/// One transaction: its note for everyone, and with Advanced what a block explorer needs.
struct TransactionView: View {
    @Environment(WalletStore.self) private var wallet
    @AppStorage("showDetails") private var showDetails = false
    let txid: String
    @State private var note = ""

    var body: some View {
        List {
            if let snapshot = wallet.snapshot, let entry = snapshot.history.first(where: { $0.txid == txid }) {
                Section {
                    if entry.toSelf {
                        LabeledContent {
                            AmountText(sats: entry.net.magnitude)
                        } label: {
                            Text("Fee")
                            Text("Sent to yourself")
                        }
                    } else {
                        LabeledContent {
                            AmountText(sats: entry.net.magnitude)
                        } label: {
                            Text(entry.net >= 0 ? "Received" : "Sent")
                        }
                    }
                    if entry.confirmationHeight == nil {
                        LabeledContent("Date") { Text("Unconfirmed").foregroundStyle(.secondaryText) }
                    } else if let time = entry.time {
                        LabeledContent("Date") { Text(time, format: .dateTime.day().month().year().hour().minute()) }
                    }
                }
                Section {
                    TextField("Note", text: $note)
                        .onChange(of: note) { _, new in wallet.setNote(new, forTransaction: txid) }
                } header: {
                    Text("Note")
                } footer: {
                    Text("Only you see it, in Kinglet on this phone.")
                }
                if showDetails {
                    BlockDetails(txid: txid, height: entry.confirmationHeight, tip: snapshot.syncedHeight)
                }
            } else {
                Text("This transaction is no longer in your wallet.")
            }
        }
        .navigationTitle("Transaction")
        .gradientTitle()
        .onAppear { note = wallet.note(forTransaction: txid) ?? "" }
    }
}

/// The transaction ID, block and confirmations, for a block explorer.
private struct BlockDetails: View {
    let txid: String
    let height: UInt32?
    let tip: UInt32?

    var body: some View {
        Section {
            TransactionIDCopy(txid: txid)
            if let height {
                LabeledContent("Block", value: height.formatted())
                if let tip, tip >= height {
                    LabeledContent("Confirmations", value: (tip - height + 1).formatted())
                }
            }
        }
    }
}

/// The wallet's coins, largest first, with their state. Reached from home with Advanced.
/// Select picks coins to send, to consolidate or to give one note (db-18).
struct CoinsView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(ServerStore.self) private var server
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var sending: CoinChoice?
    @State private var consolidating: CoinChoice?
    @State private var refusal: LocalizedStringResource?
    @State private var naming = false
    @State private var noteText = ""

    init() {}

    #if DEBUG
    /// For previews: already selecting, with these coins chosen.
    init(selected: Set<String>) {
        _selecting = State(initialValue: true)
        _selected = State(initialValue: selected)
    }
    #endif

    var body: some View {
        List {
            if let snapshot = wallet.snapshot {
                CoinsSection(coins: snapshot.coins, tipHeight: snapshot.syncedHeight,
                             selecting: selecting, selected: $selected)
                if snapshot.balance.lockedCoinbase > 0 {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Mining rewards from block \(Coin.rollingMaturityHeight.formatted()) and later are locked for \(Coin.rollingMaturity.formatted()) blocks, about 180 days. Earlier rewards are locked for \(Coin.maturityBeforeRolling.formatted()) blocks, about 45 days.")
                            if let tip = snapshot.syncedHeight {
                                Text("The chain is at block \(tip.formatted()).")
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                    }
                }
            }
        }
        .navigationTitle(selecting ? selectionTitle : "Coins")
        .gradientTitle()
        .navigationBarBackButtonHidden(selecting)
        .refreshable {
            if let config = wallet.server(server) { await wallet.refresh(config) }
        }
        .toolbar {
            if selecting {
                ToolbarItem(placement: .topBarLeading) {
                    Button(allChosen ? "Deselect All" : "Select All") {
                        selected = allChosen ? [] : Set(selectable.map(\.outpoint))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        selecting = false
                        selected = []
                    }
                }
                actions
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Select") { selecting = true }
                }
            }
        }
        // A coin may be spent while chosen, by this send or by a sync: what is gone is no
        // longer chosen. When all of it is gone the choice is done, as after a send.
        .onChange(of: wallet.snapshot?.coins) { _, coins in
            let before = selected
            selected.formIntersection((coins ?? []).map(\.outpoint))
            if !before.isEmpty, selected.isEmpty { selecting = false }
        }
        .alert(refusal ?? "", isPresented: present($refusal)) {}
        .alert("Note for \(selected.count) coins", isPresented: $naming) {
            TextField("Note", text: $noteText)
            Button("Cancel", role: .cancel) {}
            Button("Save") { wallet.setNote(noteText, for: chosen) }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Empty removes the note.")
        }
        .sheet(item: $sending, onDismiss: sync) { choice in
            NavigationStack {
                SendView(coins: choice.coins) { sending = nil }
            }
        }
        .sheet(item: $consolidating, onDismiss: sync) { choice in
            NavigationStack {
                ConsolidateView(coins: choice.coins) { consolidating = nil }
            }
        }
    }

    private var selectionTitle: LocalizedStringResource {
        selected.isEmpty ? "Select coins" : "\(selected.count) coins"
    }

    private var chosen: [Coin] {
        (wallet.snapshot?.coins ?? []).filter { selected.contains($0.outpoint) }.sorted { $0.value > $1.value }
    }

    /// What Select All picks: the coins that can be spent now, as those are what Send and
    /// Consolidate take. All coins when none can be, so the button still does something.
    private var selectable: [Coin] {
        let coins = wallet.snapshot?.coins ?? []
        let tip = wallet.snapshot?.syncedHeight
        let spendable = coins.filter { $0.state(tipHeight: tip) == .spendable }
        return spendable.isEmpty ? coins : spendable
    }

    private var allChosen: Bool {
        !selectable.isEmpty && selectable.allSatisfy { selected.contains($0.outpoint) }
    }

    /// Why the chosen coins cannot be spent now, if they cannot.
    private var unspendableReason: LocalizedStringResource? {
        let tip = wallet.snapshot?.syncedHeight
        let locked = chosen.filter { $0.state(tipHeight: tip) == .lockedCoinbase }
        let unconfirmed = chosen.contains { $0.state(tipHeight: tip) == .unconfirmed }
        if chosen.count == 1 {
            if unconfirmed { return "This coin is unconfirmed." }
            guard let coin = locked.first else { return nil }
            return coin.coinbaseSpendableFrom.map { "This mining reward is locked until block \($0.formatted())." }
                ?? "This mining reward is locked."
        }
        switch (!locked.isEmpty, unconfirmed) {
        case (true, true): return "Deselect the locked mining rewards and the unconfirmed coins."
        case (true, false): return "Deselect the locked mining rewards."
        case (false, true): return "Deselect the unconfirmed coins."
        case (false, false): return nil
        }
    }

    /// As in Mail: grey while too few coins are chosen, which is plain to see. Any other
    /// reason is not, so the button stays live and says why in an alert.
    @ToolbarContentBuilder private var actions: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            Button("Send") {
                if wallet.descriptors?.canSend == false {
                    refusal = watchOnlyMessage
                } else if let reason = unspendableReason {
                    refusal = reason
                } else if wallet.choiceMissesPendingSend(selected) {
                    refusal = "Choose the coin marked May be spent too. Then only one of the two can confirm."
                } else if wallet.server(server) == nil {
                    refusal = "Add a server first."
                } else {
                    sending = CoinChoice(coins: chosen)
                }
            }
            .disabled(selected.isEmpty)
            Spacer()
            Button("Consolidate") {
                if wallet.descriptors?.canSend == false {
                    refusal = watchOnlyMessage
                } else if let reason = unspendableReason {
                    refusal = reason
                } else if wallet.server(server) == nil {
                    refusal = "Add a server first."
                } else {
                    consolidating = CoinChoice(coins: chosen)
                }
            }
            .disabled(selected.count < 2)
            Spacer()
            Button("Note") {
                // The note they share, if they share one.
                let notes = Set(chosen.map { wallet.note(for: $0) ?? "" })
                noteText = notes.count == 1 ? notes.first ?? "" : ""
                naming = true
            }
            .disabled(selected.isEmpty)
        }
    }

    private func present(_ message: Binding<LocalizedStringResource?>) -> Binding<Bool> {
        Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })
    }

    /// After a send or consolidation sheet closes. A cancel keeps the choice, and a send
    /// drops its coins from it through the snapshot.
    private func sync() {
        Task {
            if let config = wallet.server(server) { await wallet.sync(config) }
        }
    }
}

/// Coins chosen for one send or consolidation.
private struct CoinChoice: Identifiable {
    let id = UUID()
    let coins: [Coin]
}

private struct CoinsSection: View {
    @Environment(WalletStore.self) private var wallet
    let coins: [Coin]
    let tipHeight: UInt32?
    let selecting: Bool
    @Binding var selected: Set<String>

    var body: some View {
        Section {
            ForEach(coins.sorted { $0.value > $1.value }, id: \.self) { coin in
                if selecting {
                    Button {
                        if selected.contains(coin.outpoint) {
                            selected.remove(coin.outpoint)
                        } else {
                            selected.insert(coin.outpoint)
                        }
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: selected.contains(coin.outpoint) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(Color.accentColor)
                            row(coin)
                        }
                        .contentShape(.rect)
                    }
                    .foregroundStyle(Color.primary)
                } else {
                    NavigationLink(value: Route.coin(coin.outpoint)) { row(coin) }
                }
            }
        }
    }

    private func row(_ coin: Coin) -> some View {
        HStack(alignment: .firstTextBaseline) {
            // The date, then what the chain says, then the user's own note.
            VStack(alignment: .leading, spacing: 4) {
                if let time = coin.time {
                    RowDate(date: time)
                }
                Text(wallet.stateLabel(of: coin, tipHeight: tipHeight))
                    .font(.caption)
                    .foregroundStyle(.secondaryText)
                if wallet.pendingCoins.contains(coin.outpoint) {
                    // Tight, so it stays on one line next to the amount.
                    HStack(spacing: 4) {
                        Image(systemName: "clock.arrow.circlepath")
                            .imageScale(.small)
                        Text("May be spent")
                    }
                    .font(.caption)
                    .foregroundStyle(.warning)
                }
                if let note = wallet.note(for: coin) {
                    Text(note)
                        .font(.caption)
                }
            }
            Spacer()
            AmountText(sats: coin.value, showsUnit: false)
                .rowAmount()
        }
    }
}

/// One coin: its note, and what a block explorer needs to find it.
struct CoinView: View {
    @Environment(WalletStore.self) private var wallet
    let outpoint: String
    @State private var note = ""

    var body: some View {
        List {
            if let snapshot = wallet.snapshot, let coin = snapshot.coins.first(where: { $0.outpoint == outpoint }) {
                Section {
                    LabeledContent { AmountText(sats: coin.value) } label: { Text("Amount") }
                    if let time = coin.time {
                        LabeledContent("Date") { Text(time, format: .dateTime.day().month().year().hour().minute()) }
                    }
                    LabeledContent("Kind") { Text(wallet.stateLabel(of: coin, tipHeight: snapshot.syncedHeight)) }
                }
                Section {
                    TextField("Note", text: $note)
                        .onChange(of: note) { _, new in wallet.setNote(new, for: [coin]) }
                } header: {
                    Text("Note")
                } footer: {
                    Text("Only you see it, in Kinglet on this phone.")
                }
                BlockDetails(txid: coin.txid, height: coin.confirmationHeight, tip: snapshot.syncedHeight)
            } else {
                Text("This coin has been spent.")
            }
        }
        .navigationTitle("Coin")
        .gradientTitle()
        .onAppear { note = wallet.notes.coins[outpoint] ?? "" }
    }
}

/// The build this is, as testflight.sh stamped it into Info.plist: the version, the build
/// number (175 plus the commits up to the tag) and the commit, so a report points at exact code.
enum BuildInfo {
    static var version: String { value("CFBundleShortVersionString") }
    static var build: String { value("CFBundleVersion") }
    /// The full hash. Shown as its first seven characters, as git and GitHub show it.
    static var commit: String { value("KingletCommit") }

    private static func value(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "unknown"
    }
}

/// What applies to the whole app, every wallet alike (db-43). Each row opens its own page,
/// so this one stays short.
struct SettingsView: View {
    @Environment(WalletStore.self) private var wallet
    @AppStorage("showDetails") private var showDetails = false

    var body: some View {
        List {
            Section {
                NavigationLink("Display", value: Route.display)
                NavigationLink("Advanced", value: Route.advanced)
            }
            // The demo uses no server.
            if !wallet.isDemo {
                Section {
                    NavigationLink("Server", value: Route.server)
                }
            }
            Section {
                NavigationLink("Help", value: Route.help)
            } footer: {
                // In Advanced mode the commit follows on the same line.
                HStack(spacing: 8) {
                    Text(verbatim: "v\(BuildInfo.version) (\(BuildInfo.build))") // verbatim
                    if showDetails {
                        Text(verbatim: String(BuildInfo.commit.prefix(7))).monospaced()
                    }
                }
                .textSelection(.enabled)
            }
        }
        .navigationTitle("Settings")
        .gradientTitle()
    }
}

/// How amounts are shown.
struct DisplaySettingsView: View {
    @AppStorage("unit") private var unit = "xbt"

    /// One amount in both units, so the choice shows what it changes.
    private static let example: UInt64 = 1_234_567

    var body: some View {
        List {
            Section {
                Picker("Unit", selection: $unit) {
                    Text("XBT").tag("xbt")
                    Text("sats").tag("sats")
                }
                .pickerStyle(.segmented)
                // The number bright, the words around it faint: the number's form is the point.
                LabeledContent {
                    AmountText(sats: Self.example)
                } label: {
                    Text("Example").foregroundStyle(.secondaryText)
                }
            } header: {
                Text("Unit")
            } footer: {
                Text("Choose the unit your signer shows.")
            }
        }
        .navigationTitle("Display")
        .gradientTitle()
    }
}

/// More detail for those who want it, and what that detail is.
struct AdvancedSettingsView: View {
    @AppStorage("showDetails") private var showDetails = false

    var body: some View {
        List {
            Section {
                Toggle("Advanced mode", isOn: $showDetails)
            }
            Section("Shows") {
                example("Fee rate as a number", "Type any rate, such as 1.5 sat/vB, instead of choosing one of three.")
                example("Coins", "A Coins row on the home screen, to see and choose the coins in your wallet.")
                example("Transaction IDs and block heights", "Under each transaction, and the block the wallet is updated to.")
                example("Coins in Review", "2 coins spent and Change under the amounts.")
                example("Technical error text", "The error behind a connection problem, such as Connection refused.")
                example("Commit", "Beside the version in Settings, the code this build was made from.")
            }
        }
        .navigationTitle("Advanced")
        .gradientTitle()
    }

    private func example(_ title: LocalizedStringResource, _ detail: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.footnote).foregroundStyle(.secondaryText)
        }
    }
}

/// The open wallet's own details and the way to remove it. In the demo only the way out.
struct WalletInfoView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(WalletList.self) private var wallets
    @State private var confirmingRemove = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var firstAddress: String?

    var body: some View {
        List {
            if wallet.isDemo {
                Section {
                    Button("Leave demo", systemImage: "xmark.circle") { wallet.leaveDemo() }
                }
            } else {
                if let descriptors = wallet.descriptors {
                    // As on import: the fingerprint is the same for every account on a seed,
                    // so the first address goes with it.
                    Section {
                        if let entry = wallets.entry(of: wallet) {
                            Button {
                                newName = entry.name
                                renaming = true
                            } label: {
                                LabeledContent("Name", value: entry.name)
                            }
                            .tint(.primary)
                            .alert("Name", isPresented: $renaming) {
                                TextField(entry.name, text: $newName)
                                Button("Cancel", role: .cancel) {}
                                Button("Save") { wallets.rename(entry.id, to: newName) }
                            }
                        }
                        LabeledContent("Type") { Text(descriptors.scriptType.label) }
                        FingerprintRow(fingerprint: descriptors.fingerprint)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("First address")
                            SelectableAddressText(address: firstAddress ?? "", color: UIColor(.secondaryText))
                        }
                    }
                    .task(id: descriptors.external) {
                        firstAddress = try? WalletEngine.inMemory(descriptors).receiveAddress(index: 0)
                    }
                }
                WalletFilesSection()
                Section {
                    Button("Remove wallet", systemImage: "trash", role: .destructive) { confirmingRemove = true }
                        .foregroundStyle(.destructive)
                        // On the button, so the dialog's arrow points at it.
                        .confirmationDialog("Remove this wallet from Kinglet?", isPresented: $confirmingRemove,
                                            titleVisibility: .visible) {
                            Button("Remove wallet", role: .destructive) {
                                if let entry = wallets.entry(of: wallet) { wallets.remove(entry.id) }
                            }
                        } message: {
                            Text(wallet.pendingSends.isEmpty
                                 ? "Your XBT is not affected. You can import the wallet again."
                                 : "A payment may have been sent. Kinglet forgets it. After you import again, the first update shows whether it was sent.")
                        }
                }
            }
        }
        .navigationTitle("Wallet")
        .gradientTitle()
    }
}

extension WalletStore {
    /// How far the running sync has come, under "Syncing", so a long first sync shows it is
    /// getting on. Nil until the first address is asked about.
    var addressesCheckedText: LocalizedStringResource? {
        addressesChecked > 0 ? "\(addressesChecked.formatted()) addresses checked" : nil
    }
}

extension WalletStore {
    /// The coin's kind and state, with the note of the send it is change from.
    func stateLabel(of coin: Coin, tipHeight: UInt32?) -> LocalizedStringResource {
        let consolidated = coin.isChange && snapshot?.history.first { $0.txid == coin.txid }?.consolidates == true
        return coin.stateLabel(tipHeight: tipHeight, changeFrom: changeSource(of: coin), consolidated: consolidated)
    }
}

extension Coin {
    /// `changeFrom` is the note of the send this coin is change from; `consolidated` says
    /// that send joined two or more coins into the wallet itself.
    func stateLabel(tipHeight: UInt32?, changeFrom: String?, consolidated: Bool = false) -> LocalizedStringResource {
        switch state(tipHeight: tipHeight) {
        case .spendable:
            isCoinbase ? "Mining reward"
                : consolidated ? changeFrom.map { "Consolidated, \($0)" } ?? "Consolidated"
                : isChange ? changeFrom.map { "Change from \($0)" } ?? "Change" : "Received"
        case .unconfirmed: "Unconfirmed"
        case .lockedCoinbase:
            coinbaseSpendableFrom.map { "Mining reward, locked until block \($0.formatted())" } ?? "Mining reward, locked"
        }
    }
}

enum XBT {
    /// In sentences: the unit the user chose, as plain text. On its own an amount is an
    /// AmountText.
    static func format(_ sats: UInt64) -> String { XBTAmount.string(sats) }
}

#if DEBUG
#Preview("Transactions") { NavigationStack { TransactionsView() }.previewing(.funded) }
#Preview("No transactions") { NavigationStack { TransactionsView() }.previewing(.empty) }
#Preview("Coins") { NavigationStack { CoinsView() }.previewing(.funded) }
#Preview("Coins, selecting") {
    NavigationStack { CoinsView(selected: [(try? DemoWallet().snapshot().coins.first?.outpoint) ?? ""]) }.previewing(.funded)
}
#Preview("Coins, earlier send pending") { NavigationStack { CoinsView() }.previewing(.pendingSend) }
#Preview("Consolidate") {
    NavigationStack { ConsolidateView(coins: (try? DemoWallet().snapshot().coins) ?? []) {} }.previewing(.funded)
}
#Preview("Transaction") { NavigationStack { TransactionView(txid: (try? DemoWallet().snapshot().history.first?.txid) ?? "") }.previewing(.funded) }
#Preview("Coin") { NavigationStack { CoinView(outpoint: (try? DemoWallet().snapshot().coins.first?.outpoint) ?? "") }.previewing(.funded) }
#Preview("Receive") { ReceiveView().previewing(.funded) }
#Preview("Receive, demo") { ReceiveView().previewing(.demo) }
#Preview("Settings") { NavigationStack { SettingsView() }.previewing(.funded) }
#Preview("Settings, demo") { NavigationStack { SettingsView() }.previewing(.demo) }
#Preview("Display") { NavigationStack { DisplaySettingsView() } }
#Preview("Advanced") { NavigationStack { AdvancedSettingsView() } }
#Preview("Wallet info") { NavigationStack { WalletInfoView() }.previewing(.funded) }
#Preview("Wallet info, demo") { NavigationStack { WalletInfoView() }.previewing(.demo) }
#Preview("Unconfirmed, then confirmed") { ConfirmingPreview() }

/// One row that waits for a block and then gets one, over and over, as if a sync found it:
/// both animations without a real send.
private struct ConfirmingPreview: View {
    @State private var confirmed = false

    var body: some View {
        List {
            TransactionRow(entry: HistoryEntry(txid: "preview", received: 0, sent: 25_000, confirmationHeight: confirmed ? 980_000 : nil,
                                               time: .now, fee: 300),
                           note: "Coffee")
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(confirmed ? 6 : 4))
                confirmed.toggle()
            }
        }
    }
}
#endif

/// A waiting send as a card of its own, between the balance and the buttons.
extension View {
    func waitingCard() -> some View {
        padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 26, style: .continuous))
    }

    func waitingCardRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))
    }
}
