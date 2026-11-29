import KingletKit
import SwiftUI

/// What Kinglet needs, and the way into the demo wallet. From "?" on the start screen, so
/// App Review and new users find it without a server or a signer, and from Settings.
struct HelpView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(WalletList.self) private var wallets
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                Text("Kinglet is a wallet coordinator for Bitcoin XBT on the BLAKE2b chain. Import your watch-only wallets to see their balances and build transactions. Your signer signs and Kinglet sends. Kinglet never holds a private key.")
            }
            Section("What you need") {
                HelpRow("A signer that signs with unified sighash (0x21). Kinglet shows it the transaction as a QR code and scans the signed one back.", systemImage: "qrcode")
                HelpRow("Your own Electrum server on the BLAKE2b chain, for example on StartOS or Umbrel.", systemImage: "externaldrive.connected.to.line.below")
            }
            Section("Privacy") {
                Text("We can't see your wallets, balances or transactions. Kinglet talks only to your own server and sends nothing to us.")
            }
            // The demo is never shown with a wallet of the user's, so with one it is not offered.
            if wallets.entries.isEmpty {
                Section {
                    if wallet.isDemo {
                        HelpRow("You are using the demo wallet. Tap Leave demo in the orange bar to leave it.", systemImage: "theatermasks")
                    } else {
                        Button("Try the demo wallet", systemImage: "play.circle") {
                            wallet.startDemo()
                            dismiss()
                        }
                    }
                } footer: {
                    Text("The demo is an example wallet with made-up XBT. It uses no server and cannot send anything.")
                }
            }
            Section {
                NavigationLink("Licenses") { LicensesView() }
            }
        }
        .navigationTitle("Help")
        .gradientTitle()
    }
}

/// Text beside a grey icon: orange is for what can be tapped.
private struct HelpRow: View {
    let text: LocalizedStringKey
    let systemImage: String

    init(_ text: LocalizedStringKey, systemImage: String) {
        self.text = text
        self.systemImage = systemImage
    }

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(.secondaryText)
        }
        .padding(.vertical, 4)
        .listRowSeparator(.hidden)
    }
}

/// Help as the start screen shows it, over everything, with its own way back.
struct HelpSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HelpView()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

/// A strip over every screen while the demo wallet is shown, with the way out.
private struct DemoBanner: ViewModifier {
    @Environment(WalletStore.self) private var wallet
    let edge: VerticalEdge

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: edge, spacing: 0) {
            if wallet.isDemo {
                HStack {
                    Label("Demo wallet.", systemImage: "theatermasks")
                        .font(.footnote.weight(.semibold))
                    Spacer()
                    Button("Leave demo") { wallet.leaveDemo() }
                        .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .foregroundStyle(.black)
                .background(.accentFill)
            }
        }
    }
}

extension View {
    /// At the bottom of the home screen. In a sheet use `.top` on the content inside its
    /// NavigationStack: below the bar's buttons and clear of the keyboard.
    func demoBanner(_ edge: VerticalEdge = .bottom) -> some View { modifier(DemoBanner(edge: edge)) }
}

#if DEBUG
#Preview("Help") { HelpSheet().previewing(.noWallet, server: nil) }
#Preview("Help, wallet") { NavigationStack { HelpView() }.previewing(.funded) }
#Preview("Help, demo") { NavigationStack { HelpView() }.previewing(.demo) }
#endif
