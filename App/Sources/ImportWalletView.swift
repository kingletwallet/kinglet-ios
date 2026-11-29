import KingletKit
import SwiftUI

/// Scan or paste the wallet's public descriptor. Both end on the same screen, which shows the
/// first address and balance and imports.
struct ImportWalletView: View {
    @State private var text = ""
    @State private var parsed: Result<WalletDescriptors, DescriptorImport.Problem>?
    @State private var scanning = false
    /// Bumped on each paste that brought text, for the same haptic as Copy.
    @State private var pastes = 0
    @State private var confirming = false

    var body: some View {
        Form {
            Section {
                Button("Scan QR code", systemImage: "qrcode.viewfinder") { scanning = true }
            } footer: {
                Text("On SeedSigner, Export Xpub. On Coldcard, Advanced/Tools → Export Wallet → Generic JSON, then the QR key. On Shrike, Settings → Show Output Descriptor, UR or BBQr.")
            }
            Section {
                TextEditor(text: $text)
                    .font(.caption.monospaced())
                    .frame(minHeight: 120)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Paste", systemImage: "doc.on.clipboard") {
                    text = UIPasteboard.general.string ?? ""
                    if !text.isEmpty { pastes += 1 }
                    // A paste is complete at once; typed text waits for Continue.
                    evaluate()
                    if case .success = parsed { confirming = true }
                }
            } header: {
                Text("Public descriptor")
            } footer: {
                Text("The whole descriptor from Shrike, including the #checksum, or SeedSigner's [fingerprint/84h/0h/0h]zpub… Two lines for receive (/0/*) and change (/1/*) work too. Never paste a private key.")
            }

            switch parsed {
            case .success:
                Section {
                    Button("Continue", systemImage: "arrow.right") { confirming = true }
                } footer: {
                    Text("Next you compare the first address with your signer, then import.")
                }
            case .failure(let problem):
                Section {
                    Label(problem.message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.warning)
                }
            case nil:
                EmptyView()
            }
        }
        .sensoryFeedback(.success, trigger: pastes)
        .navigationTitle("Add wallet")
        .gradientTitle()
        .onChange(of: text) {
            evaluate()
        }
        .sheet(isPresented: $confirming) {
            if case .success(let d) = parsed {
                NavigationStack {
                    // The list opens the added wallet in place of this screen.
                    FoundWalletView(descriptors: d, checked: nil) { confirming = false }
                    .navigationTitle("Check wallet")
                    .gradientTitle()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Cancel") { confirming = false }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $scanning) {
            ScanWalletView { scanning = false }
        }
    }

    private func evaluate() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            parsed = nil
            return
        }
        do {
            parsed = .success(try DescriptorImport.parse(text))
        } catch {
            parsed = .failure(error)
            // A private key must not linger in the editor or the undo stack longer than needed.
            if error == .containsPrivateKey { text = "" }
        }
    }
}

extension DescriptorImport.ScriptType {
    var label: LocalizedStringResource {
        switch self {
        case .pkh: "Legacy (P2PKH)"
        case .shWpkh: "Nested SegWit (P2SH-P2WPKH)"
        case .wpkh: "Native SegWit (P2WPKH)"
        case .tr: "Taproot (P2TR)"
        }
    }
}

extension DescriptorImport.Problem {
    var message: LocalizedStringResource {
        switch self {
        case .empty: "Paste a descriptor."
        case .containsPrivateKey: "This contains a private key. Kinglet is watch-only and never holds one, so the text was cleared. Export the public descriptor from your signer instead."
        case .missingOrigin: "The key origin [fingerprint/path] is missing or zero. Without it your signer cannot recognise its key."
        case .unsupportedType: "Kinglet supports single-key wallets only (P2PKH, P2SH-P2WPKH, P2WPKH and P2TR)."
        case .notAWalletPair: "Give one descriptor ending in /<0;1>/*, or the receive (/0/*) and change (/1/*) descriptors of the same key."
        case .scriptTypeMismatch: "The key's prefix and its derivation path name different address types."
        case .ambiguousScriptType: "The derivation path does not say which address type this xpub is for. Export the descriptor instead."
        case .testnet: "This is a testnet key. Kinglet is for mainnet only."
        case .invalid: "Not a valid mainnet descriptor."
        }
    }
}

#if DEBUG
#Preview("Import") { NavigationStack { ImportWalletView() }.previewing(.noWallet) }
#endif
