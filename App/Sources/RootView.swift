import KingletKit
import SwiftUI

enum Route: Hashable {
    case server, importWallet, settings, display, advanced, help, walletInfo, transactions, coins
    /// One wallet from the list, by its id.
    case wallet(String)
    /// One coin, by "txid:vout".
    case coin(String)
    /// One transaction, by txid.
    case transaction(String)
}

/// Home: the list of wallets (db-33), with the total once there are two. The app starts
/// here then, and in the wallet when there is only one. Without a wallet, the two things
/// needed to get started, or the demo.
struct RootView: View {
    @Environment(ServerStore.self) private var store
    @Environment(WalletList.self) private var wallets
    /// The start screen's and the demo's.
    @Environment(WalletStore.self) private var noWallet
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingHelp = false
    @State private var organizing = false
    @State private var wasInBackground = false
    @State private var path: [Route] = []
    @State private var started = false

    /// The wallet in the path. Only one is ever open, so the screens inside it share its store.
    private var openID: String? {
        if case .wallet(let id)? = path.first { id } else { nil }
    }

    private var shown: WalletStore {
        openID.flatMap(wallets.store) ?? noWallet
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if !wallets.entries.isEmpty {
                    WalletsView { organizing = true }
                } else if noWallet.descriptors != nil {
                    WalletHomeView()
                } else {
                    StartView()
                }
            }
            // Not a large title item: on the iPhone (iOS 26.5) one collapsed the large titles
            // of the screens pushed from here, and of this screen on the way back.
            .safeAreaBar(edge: .top, spacing: 0) {
                HStack(spacing: 10) {
                    Text("Kinglet").font(.custom("Poppins-Black", size: 34, relativeTo: .largeTitle)).foregroundStyle(HeadingGradient.linear) // verbatim
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The mark alone in the corner, without the glass of a button: it does nothing.
                ToolbarItem(placement: .topBarLeading) {
                    Image("KingletMark").resizable().frame(width: 34, height: 34) // verbatim
                        .accessibilityHidden(true)
                }
                .sharedBackgroundVisibility(.hidden)
                // Once there is something to arrange, or a wallet to bring back.
                if wallets.entries.count >= 2 || wallets.entries.contains(where: \.hidden) {
                    ToolbarItem(placement: .topBarTrailing) {
                        OrganizeButton(allHidden: wallets.allHidden) { organizing = true }
                    }
                }
                // Settings always rightmost (db-d21). Help only on the start screen; with a
                // wallet it is in Settings.
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !wallets.entries.isEmpty {
                        NavigationLink(value: Route.importWallet) { Label("Import wallet", systemImage: "plus") }
                        SettingsLink()
                    } else if noWallet.descriptors != nil {
                        WalletInfoLink()
                        SettingsLink()
                    } else {
                        Button("Help", systemImage: "questionmark.circle") { showingHelp = true }
                    }
                }
            }
            .sheet(isPresented: $showingHelp) { HelpSheet() }
            .sheet(isPresented: $organizing) { OrganizeSheet() }
            .onAppear {
                guard !started else { return }
                started = true
                if let entry = wallets.opening { path = [.wallet(entry.id)] }
            }
            // An added wallet opens. A removed one takes its screens with it.
            .onChange(of: wallets.entries.map(\.id)) { old, new in
                if new.count > old.count, let id = new.last {
                    path = [.wallet(id)]
                } else if let id = openID, !new.contains(id) {
                    path = []
                }
            }
            // A left demo takes its screens with it.
            .onChange(of: noWallet.descriptors == nil) { _, gone in
                if gone && wallets.entries.isEmpty { path = [] }
            }
            .navigationDestination(for: Route.self) { route in
                Group {
                    switch route {
                    case .wallet(let id): WalletScreen(id: id)
                    case .server: ServerSettingsView()
                    case .importWallet: ImportWalletView()
                    case .settings: SettingsView()
                    case .display: DisplaySettingsView()
                    case .advanced: AdvancedSettingsView()
                    case .help: HelpView()
                    case .walletInfo: WalletInfoView()
                    case .transactions: TransactionsView()
                    case .coins: CoinsView()
                    case .coin(let outpoint): CoinView(outpoint: outpoint)
                    case .transaction(let txid): TransactionView(txid: txid)
                    }
                }
                // The start screen's own title is inline, and these would inherit that.
                .navigationBarTitleDisplayMode(.large)
            }
        }
        .environment(shown)
        .environment(\.openRoute) { path.append($0) }
        .environment(\.openWallet) { path = [.wallet($0)] }
        // Sync on launch, after an import and after the server changes. On the stack, not on
        // the list: the list's task waits while a wallet is pushed over it. A watch-only wallet
        // imported again with its origin keeps its id but starts from an empty database, so
        // whether each wallet can send is part of the key too.
        .task(id: SyncKey(wallets: wallets.entries.map(\.id),
                          canSend: wallets.entries.map { wallets.store($0.id)?.descriptors?.canSend == true },
                          demo: noWallet.isDemo, server: store.config?.url)) {
            await sync()
        }
        // Back from the background, not on launch (the task above covers that) and not when
        // only Control Center or a system alert passed over the app.
        .onChange(of: scenePhase) {
            switch scenePhase {
            case .background:
                wasInBackground = true
            case .active where wasInBackground:
                wasInBackground = false
                wallets.retryKeys()
                Task { await sync() }
            default:
                break
            }
        }
        .demoBanner()
    }

    private func sync() async {
        if wallets.entries.isEmpty {
            guard noWallet.descriptors != nil, let config = noWallet.server(store) else { return }
            await noWallet.sync(config)
        } else if let config = store.config {
            await wallets.syncAll(config)
        }
    }
}

/// The wallets with their balances, under the user's categories, and the total once two are
/// shown. Hidden wallets are left out without a trace; they are found again in Organize.
private struct WalletsView: View {
    @Environment(WalletList.self) private var wallets
    @Environment(ServerStore.self) private var server
    let organize: () -> Void

    var body: some View {
        List {
            if server.config != nil, let stale = wallets.stale {
                Section {
                    // The reason is on the Server page; here only that the balances may be old.
                    NavigationLink(value: Route.server) {
                        Label {
                            if let since = stale.since {
                                Text("Server not connected. Last updated \(updatedTime(since)).")
                            } else {
                                Text("Server not connected.")
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                        .foregroundStyle(.warning)
                    }
                }
            }
            if wallets.allHidden {
                Section {
                    Text("All wallets are hidden. Show them in Organize.")
                    Button("Organize", systemImage: "slider.horizontal.3", action: organize)
                }
            }
            // No heading, and an outline instead of a filled card, so it never reads as a
            // category (db-d40). Only while something waits for a block.
            let waiting = wallets.onTheWay
            if !waiting.isEmpty {
                Section {
                    ForEach(waiting.indices, id: \.self) { index in
                        let item = waiting[index]
                        NavigationLink(value: Route.wallet(item.walletID)) {
                            OnTheWayRow(item: item)
                        }
                        .listRowBackground(OutlineSegment(first: index == 0, last: index == waiting.count - 1)
                            .stroke(Color(uiColor: .systemGray4), lineWidth: 1))
                    }
                }
            }
            ForEach(wallets.sections) { section in
                Section {
                    ForEach(section.entries) { entry in
                        if let store = wallets.store(entry.id) {
                            NavigationLink(value: Route.wallet(entry.id)) {
                                WalletRow(name: entry.name, store: store)
                            }
                        }
                    }
                } header: {
                    // Over the card, as on Organize, so a category never reads as a wallet.
                    if let category = section.category {
                        CategoryHeading(name: category.name)
                    }
                }
            }
            if server.config == nil {
                Section {
                    NavigationLink(value: Route.server) {
                        Label("No server. Add one to update the balances and to send.", systemImage: "externaldrive.connected.to.line.below")
                    }
                    .foregroundStyle(.warning)
                }
            }
        }
        // Room under the Kinglet title, which a category's heading otherwise sits close to.
        .contentMargins(.top, 16, for: .scrollContent)
        .refreshable {
            if let config = server.config { await wallets.refreshAll(config) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if wallets.sections.map(\.entries.count).reduce(0, +) >= 2 { TotalBar(total: wallets.total, incoming: wallets.onTheWay.incomingFromOthers) }
        }
    }
}

/// A category's name over its wallets, in the website's gradient and at the card's edge
/// (db-d40). No sum: the rows carry the numbers.
private struct CategoryHeading: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.title3.bold())
            .foregroundStyle(HeadingGradient.linear)
            .textCase(nil)
            .listRowInsets(.leading, 0)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct OnTheWayRow: View {
    let item: OnTheWayItem

    var body: some View {
        HStack(alignment: .center) {
            // Grey and breathing, as a waiting send on the wallet's page.
            Image(systemName: "hourglass")
                .foregroundStyle(.secondaryText)
                .symbolEffect(.breathe, isActive: !item.dropped)
            VStack(alignment: .leading, spacing: 2) {
                if case .moving(let to?) = item.kind {
                    Text(verbatim: "\(item.name) → \(to)")
                } else {
                    Text(verbatim: item.name)
                }
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
            }
            Spacer()
            switch item.kind {
            case .receiving:
                AmountText(sats: item.sats, sign: "+", color: .positive, showsUnit: false).rowAmount()
            case .sending:
                AmountText(sats: item.sats, sign: "−", showsUnit: false).rowAmount()
            case .moving, .toSelf:
                // Nothing comes in or goes out of Kinglet, so no sign.
                AmountText(sats: item.sats, showsUnit: false).rowAmount()
            }
        }
    }

    private var status: LocalizedStringKey {
        switch item.kind {
        case .receiving: "Receiving"
        case .sending: "Sending"
        case .moving: "Moving"
        case .toSelf: "Sending to yourself"
        }
    }
}

/// One row's share of a rounded outline: the top corners on the first row, the bottom ones
/// on the last, the sides on all.
private struct OutlineSegment: Shape {
    let first: Bool
    let last: Bool
    var radius: CGFloat = 26

    func path(in rect: CGRect) -> Path {
        // Half the line inside the row, so neighbouring rows' sides meet without a seam.
        let r = rect.insetBy(dx: 0.5, dy: 0.5)
        if first && last { return Path(roundedRect: r, cornerRadius: radius, style: .continuous) }
        let top = first ? r.minY : rect.minY
        let bottom = last ? r.maxY : rect.maxY
        var path = Path()
        // Down the left side, then across the bottom if this is the last row.
        path.move(to: CGPoint(x: r.minX, y: first ? top + radius : top))
        path.addLine(to: CGPoint(x: r.minX, y: last ? bottom - radius : bottom))
        if last {
            path.addArc(tangent1End: CGPoint(x: r.minX, y: bottom), tangent2End: CGPoint(x: r.minX + radius, y: bottom), radius: radius)
            path.addLine(to: CGPoint(x: r.maxX - radius, y: bottom))
            path.addArc(tangent1End: CGPoint(x: r.maxX, y: bottom), tangent2End: CGPoint(x: r.maxX, y: bottom - radius), radius: radius)
        } else {
            path.move(to: CGPoint(x: r.maxX, y: bottom))
        }
        // Up the right side, then across the top if this is the first row.
        path.addLine(to: CGPoint(x: r.maxX, y: first ? top + radius : top))
        if first {
            path.addArc(tangent1End: CGPoint(x: r.maxX, y: top), tangent2End: CGPoint(x: r.maxX - radius, y: top), radius: radius)
            path.addLine(to: CGPoint(x: r.minX + radius, y: top))
            path.addArc(tangent1End: CGPoint(x: r.minX, y: top), tangent2End: CGPoint(x: r.minX, y: top + radius), radius: radius)
        }
        return path
    }
}

/// Opens Organize. With every wallet hidden the list is empty, so the button stands out and
/// bounces once to show the way back. No haptic: nothing the user did called for one.
private struct OrganizeButton: View {
    let allHidden: Bool
    let action: () -> Void
    @State private var bounce = false

    var body: some View {
        if allHidden {
            Button("Organize", systemImage: "slider.horizontal.3", action: action)
                .primaryButton()
                .symbolEffect(.bounce, value: bounce)
                // After the screen is in place, or the bounce is lost in its transition.
                .task {
                    try? await Task.sleep(for: .milliseconds(400))
                    bounce.toggle()
                }
        } else {
            Button("Organize", systemImage: "slider.horizontal.3", action: action)
        }
    }
}

private struct WalletRow: View {
    let name: String
    let store: WalletStore

    var body: some View {
        // The amount keeps its place beside the name; the lines under it wrap instead.
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                if let snapshot = store.snapshot, snapshot.syncedHeight != nil {
                    if snapshot.balance.unconfirmed > 0 {
                        Text("Unconfirmed")
                            .font(.subheadline)
                            .foregroundStyle(.secondaryText)
                    }
                    if snapshot.balance.lockedCoinbase > 0 {
                        Text("Locked mining rewards")
                            .font(.subheadline)
                            .foregroundStyle(.secondaryText)
                    }
                }
                if !store.pendingSends.isEmpty {
                    Text("A payment may have been sent")
                        .font(.subheadline)
                        .foregroundStyle(.warning)
                }
            }
            Spacer()
            // The number on the wallet's own page: everything, what cannot be spent yet marked
            // under the name (db-d47).
            if let snapshot = store.snapshot, snapshot.syncedHeight != nil {
                AmountText(sats: snapshot.balance.total, showsUnit: false)
                    .rowAmount()
            } else if store.syncing {
                ProgressView()
            } else {
                Text("Not synced")
                    .foregroundStyle(.secondaryText)
            }
        }
    }
}

private struct TotalBar: View {
    let total: WalletList.Total
    /// Payments from outside Kinglet still waiting, the part of the total that can vanish.
    /// Change and moves between the wallets are left out (decision 26 Dec).
    let incoming: UInt64

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Total balance")
                if incoming > 0 {
                    Text("\(XBT.format(incoming)) incoming, not confirmed")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                }
                if total.balance.lockedCoinbase > 0 {
                    Text("\(XBT.format(total.balance.lockedCoinbase)) locked mining rewards")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                }
                if total.unknown > 0 {
                    Text("\(total.unknown) wallets not synced")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                }
            }
            Spacer()
            AmountText(sats: total.balance.total)
                .rowAmount()
        }
        .font(.headline)
        .padding()
        .background(.bar)
    }
}

/// One wallet from the list, under its name.
private struct WalletScreen: View {
    @Environment(WalletList.self) private var wallets
    let id: String

    var body: some View {
        WalletHomeView()
            .navigationTitle(wallets.entries.first { $0.id == id }?.name ?? "")
            .gradientTitle()
            // With one wallet the list is never seen, so Settings is here too (db-d21).
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    WalletInfoLink()
                    if wallets.entries.count == 1 { SettingsLink() }
                }
            }
    }
}

/// Without a wallet: import one and set the server. The demo is behind "?".
private struct StartView: View {
    @Environment(ServerStore.self) private var store

    var body: some View {
        List {
            Section {
                NavigationLink(value: Route.importWallet) {
                    Label("Import wallet", systemImage: "plus")
                }
                NavigationLink(value: Route.server) {
                    LabeledContent {
                        if let url = store.config?.url { Text(url) } else { Text("Not set") }
                    } label: {
                        Label("Server", systemImage: "externaldrive.connected.to.line.below")
                    }
                }
            } footer: {
                Text("New to Kinglet? Tap ? to see what you need, or to try the demo wallet.")
            }
        }
    }
}

private struct SettingsLink: View {
    var body: some View {
        NavigationLink(value: Route.settings) { Label("Settings", systemImage: "gearshape") }
    }
}

private struct WalletInfoLink: View {
    var body: some View {
        NavigationLink(value: Route.walletInfo) { Label("Wallet", systemImage: "info.circle") }
    }
}

private struct SyncKey: Equatable {
    let wallets: [String]
    let canSend: [Bool]
    let demo: Bool
    let server: String?
}

#if DEBUG
#Preview("No wallet") { RootView().previewing(.noWallet, server: nil) }
#Preview("No server") { RootView().previewing(.funded, server: nil) }
#Preview("Not synced") { RootView().previewing(.notSynced) }
#Preview("Syncing") { RootView().previewing(.syncing) }
#Preview("Empty") { RootView().previewing(.empty) }
#Preview("Balance") { RootView().previewing(.funded) }
#Preview("Server error") { RootView().previewing(.syncFailed(.unreachable("Connection refused"))) }
#Preview("Send pending") { RootView().previewing(.pendingSend) }
#Preview("Demo") { RootView().previewing(.demo, server: nil) }
#Preview("Wallets") {
    RootView().previewing([("Savings", .funded), ("Mining", .syncing), ("Spending", .pendingSend)])
}
#Preview("On the way") {
    RootView().previewing([("Savings", .sendingToReceiving), ("Inheritance", .funded), ("Daily", .receiving)],
                          categories: [("Cold storage", 0), ("Spending", 2)])
}
#endif
