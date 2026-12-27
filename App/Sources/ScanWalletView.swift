import KingletKit
import SwiftUI

/// Scans a wallet export: SeedSigner, Shrike, Coldcard or any descriptor. The format is read
/// from the code itself; a code that cannot be used says why and scanning goes on. The last
/// step shows what was found (first address, balance on the user's server) and imports it.
struct ScanWalletView: View {
    let onImported: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(ServerStore.self) private var server
    @State private var scanner = WalletQRScanner()
    @State private var progress: Double?
    @State private var problem: WalletQRScanner.Problem?
    @State private var camera: CameraAccess.Status?
    @State private var phase = Phase.scanning
    @State private var checking = AddressCount()

    enum Phase: Equatable {
        case scanning
        /// Several accounts scanned: finding the one in use on the user's server.
        case finding
        case pick([AccountChooser.Candidate])
        /// A wallet was read; the user sees what was found before going back.
        case found(WalletDescriptors, AccountChooser.Candidate?)
        case failed(String)
    }

    /// The found wallet's state on the user's server.
    enum ServerCheck: Equatable {
        case checking
        case checked(AccountChooser.Candidate)
        case noServer
        case failed(String)
    }

    /// A form brings its own margins.
    private var isFound: Bool {
        if case .found = phase { true } else { false }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .scanning: scanningView
                case .finding:
                    ProgressView {
                        // Stacked, or the label lays the two out side by side.
                        VStack(spacing: 4) {
                            Text("Finding your wallet")
                            if checking.count > 0 {
                                Text("\(checking.count.formatted()) addresses checked")
                                    .font(.footnote)
                                    .foregroundStyle(.secondaryText)
                            }
                        }
                    }
                    .controlSize(.large)
                case .pick(let candidates): pickView(candidates)
                case .found(let d, let checked):
                    FoundWalletView(descriptors: d, checked: checked) { onImported() }
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Could not check the wallet", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Scan again") { restart() }
                    }
                }
            }
            .padding(isFound ? 0 : 16)
            .navigationTitle("Scan wallet")
            .gradientTitle()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { camera = await CameraAccess.request() }
        }
    }

    private var scanningView: some View {
        VStack(spacing: 16) {
            switch camera {
            case .allowed?:
                QRCameraView { receive($0) }
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 12))
                    .accessibilityLabel("Camera viewfinder")
            case .denied?:
                Label("Kinglet may not use the camera. Allow it in Settings → Privacy & Security → Camera.",
                      systemImage: "camera.badge.ellipsis")
            case .unavailable?:
                Label("This device has no camera. Paste the descriptor instead.", systemImage: "camera")
            case nil:
                ProgressView()
            }
            // Hidden while a code is coming in: left up, the last code's problem read as one
            // with the code being scanned. It shows again if that code fails too.
            if let problem, progress == nil {
                Label(problem.message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.warning)
            }
            if let progress {
                ProgressView(value: progress)
                Text("Keep the camera on the animated code.")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Show your wallet's QR code.")
                    Text("On **Coldcard**, Export Wallet → Sparrow → Enter → QR")
                    Text("On **SeedSigner**, Seeds → your seed → Export Xpub")
                    Text("On **Shrike or Sparrow**, Settings → Show Output Descriptor")
                }
                .font(.footnote)
                .foregroundStyle(.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer()
        }
    }

    private func pickView(_ candidates: [AccountChooser.Candidate]) -> some View {
        List {
            Section {
                ForEach(candidates, id: \.descriptors.external) { c in
                    Button {
                        phase = .found(c.descriptors, c)
                    } label: {
                        LabeledContent {
                            AmountText(sats: c.balance.total)
                        } label: {
                            Text(c.descriptors.scriptType.addressHint)
                        }
                    }
                }
            } header: {
                Text("This signer has more than one wallet with funds")
            } footer: {
                Text("Choose the one you want to use. You can add another later with +.")
            }
        }
    }

    private func receive(_ frame: String) {
        guard phase == .scanning else { return }
        let state = scanner.receive(frame)
        problem = scanner.problem
        switch state {
        case .scanning(let p):
            progress = p
        case .found(let d):
            phase = .found(d, nil)
        case .foundAccounts(let accounts):
            if accounts.count == 1 {
                phase = .found(accounts[0], nil)
            } else {
                Task { await choose(accounts) }
            }
        }
    }

    private func choose(_ accounts: [WalletDescriptors]) async {
        guard let config = server.config else {
            phase = .failed(String(localized: "This export holds several wallets. Set your server first, so Kinglet can see which one you use."))
            return
        }
        phase = .finding
        do throws(ConnectionProblem) {
            switch try await AccountChooser.choose(accounts, sync: AccountChooser.liveSync(config, progress: checking.progress)) {
            case .chosen(let c):
                phase = .found(c.descriptors, c)
            case .several(let candidates):
                phase = .pick(candidates)
            }
        } catch {
            phase = .failed(String(localized: "\(error.title). \(error.advice)"))
        }
    }

    private func restart() {
        scanner = WalletQRScanner()
        problem = nil
        progress = nil
        phase = .scanning
    }
}

/// The last step of a scan: the first address and the balance on the user's server, to compare
/// with the signer before importing. The fingerprint alone is not enough: it is the same for
/// every account on a seed and only 32 bits.
struct FoundWalletView: View {
    let descriptors: WalletDescriptors
    /// Already synced while choosing among several accounts; otherwise checked here.
    let checked: AccountChooser.Candidate?
    /// After the wallet is added.
    let onImported: () -> Void
    @Environment(ServerStore.self) private var server
    @Environment(WalletList.self) private var wallets
    @Environment(\.openWallet) private var openWallet
    @State private var name = ""
    /// The watch-only wallet in the list that this import gives its key origin.
    @State private var upgrading: WalletEntry?
    @State private var refusal: LocalizedStringResource?
    @State private var check = ScanWalletView.ServerCheck.checking
    @State private var checking = AddressCount()

    var body: some View {
        Form {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.positive)
                        .accessibilityHidden(true)
                    Text(descriptors.canSend ? "Wallet found" : "Watch-only wallet found").font(.title2.bold())
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                LabeledContent("Type") { Text(descriptors.scriptType.label) }
                FingerprintRow(fingerprint: descriptors.fingerprint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("First address")
                    if let firstAddress {
                        SelectableAddressText(address: firstAddress, color: UIColor(.secondaryText))
                    } else {
                        Text("Could not be derived")
                            .font(.callout)
                            .foregroundStyle(.warning)
                    }
                }
                balanceRow
            } footer: {
                if descriptors.canSend {
                    Text("Compare the fingerprint and first address with what your signer shows for this wallet before you import it.")
                } else {
                    Text("Kinglet can't send from this wallet because the import does not say which seed it comes from. Compare the first address with what your signer shows for this wallet before you import it.")
                }
            }
            Section {
                // The watch-only copy this becomes keeps its name unless the user types another.
                TextField(upgrading?.name ?? wallets.nextName, text: $name)
                    .submitLabel(.done)
            } header: {
                Text("Name your wallet")
            }
        }
        .safeAreaInset(edge: .bottom) {
            FlowButtonBar(title: "Import wallet", systemImage: "square.and.arrow.down", action: add)
        }
        .alert("Not imported", isPresented: .init(get: { refusal != nil }, set: { if !$0 { refusal = nil } })) {
            Button("OK") {}
        } message: {
            Text(refusal ?? "")
        }
        .onAppear {
            upgrading = wallets.watchOnlyCopy(of: descriptors)
            if name.isEmpty, let upgrading { name = upgrading.name }
        }
        .task { await runCheck() }
    }

    private func add() {
        guard firstAddress != nil else {
            refusal = "The first address could not be derived."
            return
        }
        do throws(AddWalletProblem) {
            let entry = try wallets.add(descriptors, name: name)
            onImported()
            openWallet(entry.id)
        } catch {
            switch error {
            case .alreadyAdded(let other):
                refusal = "This wallet is in Kinglet already, as \(other)."
            case .keysUnreadable(let other):
                refusal = "Kinglet can't read the keys of \(other) right now. Unlock your iPhone and try again."
            case .couldNotOpen(let problem):
                refusal = "The wallet could not be opened. \(problem)"
            }
        }
    }

    private var firstAddress: String? {
        try? WalletEngine.inMemory(descriptors).receiveAddress(index: 0)
    }

    @ViewBuilder private var balanceRow: some View {
        switch check {
        case .checking:
            LabeledContent {
                ProgressView()
            } label: {
                // Stacked: outside a list the label lays the two out side by side.
                VStack(alignment: .leading, spacing: 2) {
                    Text("Balance")
                    if checking.count > 0 {
                        Text("\(checking.count.formatted()) addresses checked")
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                    }
                }
            }
        case .checked(let c) where c.hasHistory:
            LabeledContent { AmountText(sats: c.balance.total) } label: { Text("Balance") }
        case .checked:
            // Only an export with several accounts leaves the address type to Kinglet.
            Text(checked == nil
                 ? "No transactions on your server yet, so this is a new wallet."
                 : "No transactions on your server yet, so this is a new wallet. Kinglet chose addresses starting with bc1q, the usual kind.")
                .font(.footnote)
                .foregroundStyle(.secondaryText)
        case .noServer:
            Text("Set your server to see this wallet's balance before importing.")
                .font(.footnote)
                .foregroundStyle(.secondaryText)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.warning)
        }
    }

    private func runCheck() async {
        if let checked {
            check = .checked(checked)
            return
        }
        guard let config = server.config else {
            check = .noServer
            return
        }
        do throws(ConnectionProblem) {
            check = .checked(try await AccountChooser.check(descriptors, sync: AccountChooser.liveSync(config, progress: checking.progress)))
        } catch {
            check = .failed(String(localized: "Balance unknown. \(error.title)."))
        }
    }
}

/// The addresses an import's check has asked the server about, only ever upwards: the
/// counts come from the scan's thread and may reach the main actor out of order.
@MainActor
@Observable
final class AddressCount {
    private(set) var count = 0

    nonisolated var progress: SyncProgress {
        { [weak self] n in Task { @MainActor in if let self, n > self.count { self.count = n } } }
    }
}

extension DescriptorImport.ScriptType {
    /// How the user recognises the wallet: by what its addresses start with.
    var addressHint: LocalizedStringResource {
        switch self {
        case .wpkh: "Addresses starting with bc1q"
        case .tr: "Addresses starting with bc1p"
        case .shWpkh: "Addresses starting with 3"
        case .pkh: "Addresses starting with 1"
        }
    }
}

extension WalletQRScanner.Problem {
    var message: LocalizedStringResource {
        switch self {
        case .descriptor(let p): p.message
        case .notAWallet: "That QR code is not a wallet export. It may be a transaction or an address. Show the wallet's export instead."
        case .severalWallets: "That export holds more than one wallet in a form Kinglet cannot tell apart. On Coldcard use Export Wallet → Sparrow."
        case .corruptQR: "That QR code could not be read. Keep scanning. If it keeps failing, use a lower density on the other device."
        }
    }
}

#if DEBUG
// Without a server, so the balance check never connects.
#Preview("Wallet found") {
    if let demo = try? DemoWallet() {
        NavigationStack {
            FoundWalletView(descriptors: demo.descriptors, checked: nil) {}
        }
        .previewing(.noWallet, server: nil)
    }
}
#endif
