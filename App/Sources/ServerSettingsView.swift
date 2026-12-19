import KingletKit
import SwiftUI
import UniformTypeIdentifiers

/// The saved server, or the steps to add one: address, connect, compare the fingerprint, save.
struct ServerSettingsView: View {
    @Environment(ServerStore.self) private var store
    @State private var changing = false

    var body: some View {
        Group {
            if let config = store.config {
                SavedServerView(config: config) { changing = true }
            } else {
                AddServerView(initialURL: "") {}
            }
        }
        .navigationTitle("Server")
        .gradientTitle()
        .navigationDestination(isPresented: $changing) {
            AddServerView(initialURL: store.config?.url ?? "") { changing = false }
                .navigationTitle("Change server")
                .gradientTitle()
        }
    }
}

// MARK: - Saved server

private struct SavedServerView: View {
    @Environment(ServerStore.self) private var store
    let config: ServerConfig
    let change: () -> Void
    @State private var checker: SavedServerCheck
    @State private var confirmingRemove = false
    @State private var confirmingTrust = false

    init(config: ServerConfig, change: @escaping () -> Void) {
        self.config = config
        self.change = change
        _checker = State(initialValue: SavedServerCheck(config: config, probe: .app))
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Address") {
                    // Long press copies, e.g. before Remove server and adding it again.
                    Text(config.url).textSelection(.enabled)
                }
                TrustRow(config: config)
            }

            Section("Status") {
                switch checker.status {
                case .checking:
                    HStack {
                        ProgressView()
                        Text("Checking…").foregroundStyle(.secondaryText)
                    }
                    .listRowSeparator(.hidden)
                case .connected(let report, let date):
                    ConnectedRow(tipHeight: report.tipHeight, serverVersion: report.serverVersion, date: date)
                        .listRowSeparator(.hidden)
                case .failed(let problem):
                    ProblemRow(problem: problem)
                        .listRowSeparator(.hidden)
                }
                Button("Check again", systemImage: "arrow.clockwise") { Task { await checker.check() } }
                    .disabled(checker.isChecking)
                    .listRowSeparator(.hidden)
            }

            if let now = checker.offeredTrust {
                Section {
                    LabeledContent("Saved") {
                        Text(config.trust.pinnedFingerprint?.short ?? "–").font(.caption.monospaced())
                    }
                    LabeledContent("Now") {
                        if case .fingerprint(let fingerprint) = now {
                            Text(fingerprint.short).font(.caption.monospaced())
                        } else {
                            Text("Public certificate")
                        }
                    }
                    Button("Trust the new certificate", systemImage: "checkmark.shield") { confirmingTrust = true }
                        // On the button, so the dialog's arrow points at it.
                        .confirmationDialog("Trust the new certificate?", isPresented: $confirmingTrust,
                                            titleVisibility: .visible) {
                            Button("Trust new certificate") { Task { await trustNewCertificate() } }
                        } message: {
                            Text("Only if you know your server changed, e.g. after reinstalling or restoring it. A false server cannot move your XBT, but it can show a wrong balance and see your addresses. Check every transaction on your signer before you sign it.")
                        }
                } header: {
                    Text("Certificate")
                } footer: {
                    Text("Compare \"Now\" with what your server shows (on StartOS, System › Root CA). On another network, the same address can lead to another machine.")
                }
            }

            Section {
                Button("Change server", systemImage: "square.and.pencil", action: change)
                Button("Remove server", systemImage: "trash", role: .destructive) { confirmingRemove = true }
                    .foregroundStyle(.destructive)
                    .confirmationDialog("Remove this server?", isPresented: $confirmingRemove, titleVisibility: .visible) {
                        Button("Remove server", role: .destructive) { store.config = nil }
                    } message: {
                        Text("The wallet stays. It cannot update until you add a server again.")
                    }
            }
        }
        .task(id: config) {
            // A trusted new certificate saves a new config, which is checked from scratch.
            if checker.config != config { checker = SavedServerCheck(config: config) }
            await checker.check()
        }
    }

    /// Pins what the server shows now, once it has passed the check with that pin.
    private func trustNewCertificate() async {
        if let replacement = await checker.trustOffered() {
            store.config = replacement
        }
    }
}

extension ServerProbe {
    /// The real server, except on a debug screen that shows a made-up one.
    static var app: ServerProbe {
        #if DEBUG
        if let probe = DebugScreen.current?.serverProbe { return probe }
        #endif
        return .live
    }
}

/// How the saved server is recognised, in one line.
private struct TrustRow: View {
    let config: ServerConfig

    var body: some View {
        switch config.trust {
        case .fingerprint(let fingerprint):
            LabeledContent("Locked to certificate") {
                Text(fingerprint.short).font(.caption.monospaced())
            }
        case .publicCertificate:
            LabeledContent("Certificate") { Text("Public, for \(host)") }
        case .caCertificate(let pem):
            LabeledContent("Locked to imported CA") {
                Text(CertificateFingerprint(pem: pem)?.short ?? "?").font(.caption.monospaced())
            }
        case .onion:
            LabeledContent("Locked to") { Text("Onion address") }
        }
    }

    private var host: String {
        String(config.url.replacing("ssl://", with: "").split(separator: ":").first ?? "")
    }
}

// MARK: - Adding a server

private struct AddServerView: View {
    @Environment(ServerStore.self) private var store
    let saved: () -> Void

    @State private var setup: ServerSetup
    @State private var importingPEM = false
    @State private var needsAddress = false
    @State private var showingMore = false
    @State private var comparing = false
    @State private var scanningServer = false

    init(initialURL: String, saved: @escaping () -> Void) {
        _setup = State(initialValue: ServerSetup(url: initialURL))
        self.saved = saved
    }

    var body: some View {
        @Bindable var setup = setup
        Form {
            Section {
                // Editing the address discards a server found at the old one.
                TextField("ssl://192.168.1.10:50002", text: $setup.url)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .clearButton($setup.url)
                // StartOS shows a QR code next to each interface address. The scan only
                // fills the field, so the address is on screen before anything connects.
                Button { scanningServer = true } label: {
                    Label("Scan", systemImage: "qrcode.viewfinder")
                }
                .secondaryButton()
            } header: {
                Text("Address")
            } footer: {
                Text("Your own Electrum server on the BLAKE2b chain, e.g. on StartOS or Umbrel. Type the address as your server shows it, with ssl://, or tcp:// for an .onion address without SSL.")
            }

            switch setup.phase {
            case .address, .connecting:
                moreOptions
            case .failed(let problem):
                Section { ProblemRow(problem: problem) }
                moreOptions
            case .found(let found):
                foundSections(found)
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .fileImporter(isPresented: $importingPEM, allowedContentTypes: [.x509Certificate, .data]) { picked in
            guard case .success(let fileURL) = picked else { return }
            let scoped = fileURL.startAccessingSecurityScopedResource()
            defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
            let pem = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
            Task { await setup.connect(pem: pem) }
        }
        .sheet(isPresented: $scanningServer) {
            SingleCodeScanView(title: "Scan server",
                               refusal: "Not a server address. Scan the code next to the Electrum address on your server.",
                               noCamera: "This device has no camera. Type the address instead.") { code in
                guard let url = ScannedServer.url(from: code) else { return false }
                setup.url = url
                return true
            }
        }
        .sheet(isPresented: $comparing) {
            if let fingerprint = setup.savable?.trust.pinnedFingerprint {
                CompareFingerprintView(url: setup.trimmedURL, fingerprint: fingerprint) { text in
                    let result = await setup.compare(pasted: text)
                    // A failed check of the matched certificate is shown on the screen below.
                    if result != .noMatch { comparing = false }
                    return result == .matches
                } sameByEye: {
                    setup.confirmByEye()
                    comparing = false
                }
            }
        }
    }

    // MARK: Sections

    @ViewBuilder private func foundSections(_ found: ServerSetup.Found) -> some View {
        Section {
            // Worded as the status row on the saved server: XBT, then the chain.
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bitcoin XBT · block \(found.report.tipHeight.formatted())")
                    Text("On the BLAKE2b chain")
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                }
            } icon: {
                Image(systemName: "checkmark.shield")
            }
            .foregroundStyle(.positive)
            LabeledContent("Server", value: found.report.serverVersion)
        }

        switch found.config.trust {
        case .publicCertificate:
            Section {
                Label("Public certificate for \(host)", systemImage: "checkmark.seal")
            } footer: {
                Text("Issued by a public authority such as Let's Encrypt, so there is nothing to compare.")
            }
        case .fingerprint(let fingerprint):
            fingerprintSection(found, fingerprint: fingerprint)
        case .caCertificate(let pem):
            Section {
                if let summary = found.chain?.anchor?.summary {
                    LabeledContent("Server", value: summary)
                }
                FingerprintView(fingerprint: CertificateFingerprint(pem: pem))
            } header: {
                Text("Imported CA certificate")
            } footer: {
                Text("The server's certificate is signed by the CA file you chose.")
            }
        case .onion:
            Section {
                Label("Onion address", systemImage: "checkmark.seal")
            } footer: {
                Text("Only the server that holds this address can answer, so there is no certificate to compare. Check the address against your server.")
            }
        }
    }

    @ViewBuilder private func fingerprintSection(_ found: ServerSetup.Found, fingerprint: CertificateFingerprint) -> some View {
        Section {
            if let summary = found.pinned?.summary {
                LabeledContent("Certificate", value: summary)
            }
            FingerprintView(fingerprint: fingerprint)
            switch found.comparison {
            case .matches:
                Label("Matches the fingerprint you copied", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.positive)
            case .comparedByEye:
                Label("You compared the fingerprint", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.positive)
            case .noMatch:
                Label("The copied text holds no fingerprint of this server. Copy it again from your server, and check that you are on the right network.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.warning)
            case .notYet, .chosenBefore:
                EmptyView()
            }
            // A row, not a framed button: the comparison is optional and must not look like a step.
            if found.comparison == .notYet || found.comparison == .noMatch {
                Button("Compare with your server") { comparing = true }
            }
        } header: {
            Text("Server fingerprint")
        } footer: {
            Text("Kinglet remembers this certificate and stops if the server ever shows another one.")
        }
    }

    private var moreOptions: some View {
        Section {
            DisclosureGroup("More options", isExpanded: $showingMore) {
                // Live without an address too: the alert says what is missing.
                Button("Import CA certificate file", systemImage: "doc.badge.plus") {
                    if setup.trimmedURL.isEmpty { needsAddress = true } else { importingPEM = true }
                }
                .alert("Enter the server's address first.", isPresented: $needsAddress) {}
                Text("Lock to your server's root CA file (.pem or .crt) instead, e.g. when the server does not send its root certificate. The server's own certificate does not work here. For a self-signed server, tap Connect.")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .listRowSeparator(.hidden)
            }
        }
    }

    @ViewBuilder private var bottomBar: some View {
        switch setup.phase {
        case .address, .failed:
            FlowButtonBar(title: "Connect", systemImage: "network") {
                Task { await setup.connect() }
            }
            .disabled(setup.url.isEmpty)
        case .connecting:
            FlowButtonBar(title: "Connecting…", hint: isOnion ? "Over Tor this can take a minute." : nil) {}
                .disabled(true)
        case .found(let found) where found.comparison == .noMatch:
            FlowButtonBar(title: "Save anyway", problem: "Not the fingerprint you copied") { save() }
        case .found:
            FlowButtonBar(title: "Save", systemImage: "checkmark") { save() }
        }
    }

    // MARK: Actions

    private var host: String { String(setup.trimmedURL.replacing("ssl://", with: "").split(separator: ":").first ?? "") }
    private var isOnion: Bool { ServerConfig(url: setup.trimmedURL, trust: .publicCertificate).isOnion }

    private func save() {
        guard let config = setup.savable else { return }
        store.config = config  // only a server that passed every check with this trust is kept
        saved()
    }
}

/// A fingerprint's start and end, large, for comparing by eye. A paste compares all of it.
private struct FingerprintView: View {
    let fingerprint: CertificateFingerprint?

    var body: some View {
        if let fingerprint {
            Text(fingerprint.short)
                .font(.title3.monospaced().weight(.semibold))
                .padding(.vertical, 4)
        } else {
            Text("Not a certificate").foregroundStyle(.warning)
        }
    }
}

private extension View {
    /// An x at the end of a text field that empties it.
    func clearButton(_ text: Binding<String>) -> some View {
        HStack {
            self
            if !text.wrappedValue.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text.wrappedValue = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondaryText)
                    .buttonStyle(.borderless)
            }
        }
    }
}

// MARK: - Comparing

/// The optional check, kept out of the way: Kinglet's fingerprint beside the one on the
/// server's own screen. Getting the text onto this device is the fallback, since many have
/// no shared clipboard.
private struct CompareFingerprintView: View {
    @Environment(\.dismiss) private var dismiss
    let url: String
    let fingerprint: CertificateFingerprint
    /// Compares the pasted text; true when it matched, which also closes the sheet.
    let pasted: (String) async -> Bool
    let sameByEye: () -> Void
    @State private var text = ""
    @State private var misses = 0
    @State private var copied = false
    @State private var nothingToPaste = false

    var body: some View {
        NavigationStack {
            List {
                Section("Fingerprint Kinglet sees") {
                    // Not selectable: pasting this very text below would prove nothing, and
                    // still show as a match.
                    Text(rows)
                        .font(.body.monospaced())
                }
                Section("Find the fingerprint on your server") {
                    Text("On StartOS, System › Root CA.")
                    DisclosureGroup("If your server shows no fingerprint") {
                        Text("Run this command on your server to print the fingerprint.")
                        Text(command)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .listRowSeparator(.hidden)
                        // Share too: not everyone can paste on the computer what was copied here.
                        HStack(spacing: 12) {
                            Button {
                                UIPasteboard.general.string = command
                                copied = true
                            } label: {
                                Label(copied ? "Copied" : "Copy command", systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                            .secondaryButton()
                            .sensoryFeedback(.success, trigger: copied) { _, new in new }
                            ShareLink(item: command) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .secondaryButton()
                        }
                        .listRowSeparator(.hidden)
                    }
                }
                Section("Have the fingerprint on this device?") {
                    TextField("Fingerprint", text: $text, axis: .vertical)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !text.isEmpty && CertificateFingerprint.all(in: text).isEmpty {
                        Text("\(text.filter(\.isHexDigit).count) of 64 characters")
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.warning)
                    }
                    Button("Paste", systemImage: "doc.on.clipboard") {
                        let clipboard = UIPasteboard.general.string ?? ""
                        if CertificateFingerprint.all(in: clipboard).isEmpty {
                            nothingToPaste = true
                        } else {
                            text = clipboard
                        }
                    }
                    .secondaryButton()
                    .listRowSeparator(.hidden)
                    .alert("There is no fingerprint to paste.", isPresented: $nothingToPaste) {}
                }
                Section("Same fingerprint on both screens?") {
                    // Outside any cell: the sheet's one action, not a row among the others.
                    VStack(alignment: .leading, spacing: 32) {
                        Text("If the fingerprints differ, check that you are on the right network. Do not save this server until the fingerprints match.")
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                        Button(action: sameByEye) {
                            Text("I confirm").padding(.horizontal, 32)
                        }
                        .primaryButton()
                        .controlSize(.large)
                        .fontWeight(.semibold)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                    }
                    .listRowInsets(.top, 0)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            // Compares as soon as the field holds a whole fingerprint, typed or pasted.
            .onChange(of: text) {
                guard !CertificateFingerprint.all(in: text).isEmpty else { return }
                let compared = text
                Task { @MainActor in
                    if await !pasted(compared) { misses += 1 }
                }
            }
            .navigationTitle("Compare fingerprint")
            .gradientTitle()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } }
            }
        }
    }

    /// All 32 pairs in four rows of eight.
    private var rows: String {
        let pairs = fingerprint.description.split(separator: ":")
        return stride(from: 0, to: pairs.count, by: 8)
            .map { pairs[$0..<min($0 + 8, pairs.count)].joined(separator: ":") }
            .joined(separator: "\n")
    }

    private var problem: LocalizedStringResource? {
        switch misses {
        case 0: return nil
        case 1: return "That is not this server's fingerprint."
        default: return "Still not this server's fingerprint (\(misses) tries). Check that you copied it from the server at \(url), on the right network."
        }
    }

    private var hostPort: String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines).replacing("ssl://", with: "")
        return trimmed.isEmpty ? "HOST:PORT" : trimmed
    }

    private var command: String {
        "openssl s_client -connect \(hostPort) -showcerts </dev/null 2>/dev/null | awk '/BEGIN CERT/{c=\"\"} {c=c $0 \"\\n\"} /END CERT/{last=c} END{printf \"%s\", last}' | openssl x509 -noout -fingerprint -sha256"
    }
}

/// A passed check: the chain and height, and which server said so and when.
private struct ConnectedRow: View {
    let tipHeight: UInt32
    let serverVersion: String
    let date: Date

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                // The coin's name as marketed, then the chain the check is about.
                Text("Bitcoin XBT · block \(tipHeight.formatted())")
                    .foregroundStyle(.positive)
                Group {
                    Text("On the BLAKE2b chain")
                    Text(verbatim: serverVersion)
                    Text("Checked \(date.formatted(date: .omitted, time: .shortened))")
                }
                .font(.footnote)
                .foregroundStyle(.secondaryText)
            }
        } icon: {
            // Shown, as on the found screen: a hidden icon read as a missing one.
            Image(systemName: "checkmark.shield")
                .foregroundStyle(.positive)
        }
    }
}

/// A failed check: what is wrong and what to do about it, as one block.
private struct ProblemRow: View {
    let problem: ConnectionProblem

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(problem.title)
                Text(problem.advice).font(.footnote)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .foregroundStyle(.warning)
    }
}

#if DEBUG
// Only the steps to add one: a saved server is checked over the network as soon as it shows.
#Preview("Add server") { NavigationStack { ServerSettingsView() }.previewing(.noWallet, server: nil) }
#endif
