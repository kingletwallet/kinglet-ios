#if DEBUG
import KingletKit
import SwiftUI

/// Debug builds only: the app started on one screen in a fixed state, with the preview wallets
/// (PreviewSupport.swift) and a made-up server, so every step can be seen in the simulator or on
/// the phone without a signer, a server or coins. Launch with `-screen <name>`, e.g.
/// `xcrun simctl launch <sim> local.kinglet -screen sent`; without it the app is the app.
/// What these show is the screens, not that the app gets there: that is the tests' work.
enum DebugScreen: String, CaseIterable {
    /// The wallet list with three wallets in two categories, one receiving.
    case home
    /// One wallet, opened from the list.
    case wallet
    case transactions, coins, receive, send, review, qr, settings
    /// The signer's answer is awaited (no camera in the simulator).
    case scanning
    /// Signed and checked, ready to send.
    case signed
    /// The signer's answer is not replay protected.
    case refused
    case sending, sent
    /// The connection broke while sending.
    case unknownOutcome
    /// The node refused the transaction.
    case sendRefused
    /// A wallet with a send whose outcome is unknown, the server still away.
    case waiting
    /// A wallet whose latest sync failed.
    case syncFailed
    /// No wallet yet, and the built-in demo.
    case start, demo
    /// The saved server, checked; and the same server out of reach.
    case server, serverFailed
    /// No server yet: the address field with Scan.
    case addServer
    /// A wallet whose keys are not on the phone, and one whose keys could not be read.
    case keysMissing, keysUnreadable
    /// A wallet without key origin, on import, after Send, and in its settings.
    case watchOnlyFound, watchOnlySend, watchOnlySettings
    /// The same two with a fingerprint, to compare.
    case originFound, originSettings
    /// The wallet with its fingerprint while its watch-only copy is in the list: its name filled in.
    case originUpgrade
    /// A send made elsewhere, in the wallet and in the list; a long wallet name; Kinglet's own send.
    case spentElsewhere, spentElsewhereList, longTitle, ownWaiting
    /// A send to the wallet itself made with another app, in the wallet and in the list.
    case toSelfElsewhere, toSelfElsewhereList
    /// Locked mining rewards: in the list, in the wallet, in Send with too much typed, with
    /// Send all, with a payment in waiting too, and Send's alert when nothing else is there.
    case lockedList, lockedWallet, lockedSend, lockedSendAll, lockedSendUnconfirmed, lockedOnlySend
    /// Review's fee warning: a small payment at 10 sat/vB, a server's 100 000 sat/vB, and
    /// 700 sat/vB beside a large amount.
    case reviewFeeShare, reviewFeeServer, reviewFeeRate

    static var current: DebugScreen? {
        UserDefaults.standard.string(forKey: "screen").flatMap(DebugScreen.init)
    }

    /// The made-up server's check, for the server screens.
    var serverProbe: ServerProbe? {
        switch self {
        case .server:
            ServerProbe(fetchChain: { _ throws(ConnectionProblem) in throw .invalidURL },
                        check: { _ in .debug(serverVersion: "Fulcrum 2.1.4+blake2b", tipHeight: 983_914) },
                        now: { Self.checkedAt })
        case .serverFailed:
            ServerProbe(fetchChain: { _ throws(ConnectionProblem) in throw .invalidURL },
                        check: { _ throws(ConnectionProblem) in throw .unreachable("Connection refused") })
        default:
            nil
        }
    }

    /// A minute before the 9:41 that screenshots show in the status bar.
    nonisolated private static var checkedAt: Date {
        Calendar.current.date(bySettingHour: 9, minute: 40, second: 0, of: .now) ?? .now
    }

    /// A server with a made-up address and fingerprint, never the user's.
    static let demoServer = ServerConfig(
        url: "ssl://my-node.local:50002",
        trust: .fingerprint(CertificateFingerprint("D2B0C2BF97C576B1B3EA079AD2B972C0E8248F4C66FDD37FB0593F3B38B22833")!))
}

/// The screen, with the wallets and the server around it as the app's root gives them.
struct DebugScreenView: View {
    let screen: DebugScreen

    var body: some View {
        switch screen {
        case .home:
            RootView().previewing([("Savings", .funded), ("Inheritance", .funded), ("Daily", .receiving)],
                                  categories: [("Cold storage", 0), ("Spending", 2)], server: DebugScreen.demoServer)
        case .wallet:
            // With one wallet the app starts in it.
            RootView().previewing([("Savings", .funded)], server: DebugScreen.demoServer)
        case .waiting:
            RootView().previewing([("Savings", .pendingSend)], server: DebugScreen.demoServer)
        case .syncFailed:
            RootView().previewing([("Savings", .syncFailed(.unreachable("Connection refused")))], server: DebugScreen.demoServer)
        case .keysMissing:
            RootView().previewing([("Savings", .keysMissing)], server: DebugScreen.demoServer)
        case .keysUnreadable:
            RootView().previewing([("Savings", .keysUnreadable)], server: DebugScreen.demoServer)
        case .start:
            RootView().previewing(.noWallet, server: nil)
        case .demo:
            RootView().previewing(.demo, server: nil)
        case .watchOnlySend:
            RootView().previewing([("Lightning node", .watchOnly)], server: DebugScreen.demoServer)
        case .watchOnlySettings:
            NavigationStack { WalletInfoView() }.previewing([("Lightning node", .watchOnly)], server: DebugScreen.demoServer)
        case .originSettings:
            NavigationStack { WalletInfoView() }.previewing([("Savings", .funded)], server: DebugScreen.demoServer)
        case .watchOnlyFound, .originFound:
            if let demo = try? DemoWallet(),
               let d = screen == .originFound ? demo.descriptors
                   : try? DescriptorImport.parse(PreviewStorage.withoutOrigin(demo.descriptors)) {
                Color.clear.sheet(isPresented: .constant(true)) {
                    NavigationStack {
                        FoundWalletView(descriptors: d, checked: nil) {}
                            .navigationTitle("Check wallet")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
                .previewing([("Savings", .funded)], server: DebugScreen.demoServer)
            }
        case .originUpgrade:
            if let demo = try? DemoWallet() {
                Color.clear.sheet(isPresented: .constant(true)) {
                    NavigationStack {
                        FoundWalletView(descriptors: demo.descriptors, checked: nil) {}
                            .navigationTitle("Check wallet")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
                .previewing([("Lightning node", .watchOnly)], server: DebugScreen.demoServer)
            }
        case .spentElsewhere:
            RootView().previewing([("Lightning fork", .spentElsewhere)], server: DebugScreen.demoServer)
        case .spentElsewhereList:
            RootView().previewing([("Hot", .funded), ("Lightning fork", .spentElsewhere),
                                   ("Lightning fork taproot", .receiving)], server: DebugScreen.demoServer)
        case .toSelfElsewhere:
            RootView().previewing([("Savings", .toSelfElsewhere)], server: DebugScreen.demoServer)
        case .toSelfElsewhereList:
            RootView().previewing([("Savings", .toSelfElsewhere), ("Daily", .funded)], server: DebugScreen.demoServer)
        case .ownWaiting:
            RootView().previewing([("Savings", .sendingToReceiving)], server: DebugScreen.demoServer)
        case .longTitle:
            RootView().previewing([("Lightning fork taproot savings", .receiving)], server: DebugScreen.demoServer)
        case .lockedList:
            RootView().previewing([("Pool payouts", .lockedRewards), ("Savings", .funded)], server: DebugScreen.demoServer)
        case .lockedWallet:
            RootView().previewing([("Pool payouts", .lockedRewards)], server: DebugScreen.demoServer)
        case .lockedSend, .lockedSendAll:
            NavigationStack { SendView {} }.previewing([("Pool payouts", .lockedRewards)], server: DebugScreen.demoServer)
        case .lockedSendUnconfirmed:
            NavigationStack { SendView {} }.previewing([("Pool payouts", .lockedRewardsUnconfirmed)],
                                                      server: DebugScreen.demoServer)
        case .lockedOnlySend:
            RootView().previewing([("Pool payouts", .lockedOnly)], server: DebugScreen.demoServer)
        case .addServer:
            NavigationStack { ServerSettingsView() }.previewing([("Savings", .funded)], server: nil)
        default:
            inWallet.previewing([("Savings", .funded)], server: DebugScreen.demoServer)
        }
    }

    @ViewBuilder private var inWallet: some View {
        switch screen {
        case .transactions: NavigationStack { TransactionsView() }
        case .coins: NavigationStack { CoinsView() }
        // Over the wallet, as the Receive button opens it, pulled up to full height.
        case .receive:
            RootView().sheet(isPresented: .constant(true)) {
                ReceiveView().presentationDetents([.medium, .large], selection: .constant(.large))
            }
        case .send: NavigationStack { SendView {} }
        case .settings: NavigationStack { SettingsView() }
        case .server, .serverFailed: NavigationStack { ServerSettingsView() }
        case .review: WithPreviewDraft { draft in NavigationStack { ReviewView(draft: draft) {} } }
        case .reviewFeeShare:
            WithPreviewDraft(amount: 20_000, feeRate: 10) { draft in NavigationStack { ReviewView(draft: draft) {} } }
        case .reviewFeeServer:
            WithPreviewDraft(feeRate: 100_000) { draft in NavigationStack { ReviewView(draft: draft) {} } }
        case .reviewFeeRate:
            WithPreviewDraft(amount: 50_000_000, feeRate: 700) { draft in NavigationStack { ReviewView(draft: draft) {} } }
        case .qr: WithPreviewDraft { draft in NavigationStack { AnimatedQRView(draft: draft, onClose: {}, fingerprint: nil) } }
        default: WithPreviewDraft { draft in NavigationStack { SignedScanView(send: signing(draft)) } }
        }
    }

    /// The send at this screen's step. The ready transaction is the draft's own, unsigned.
    private func signing(_ draft: PSBTDraft) -> SignedSend {
        guard let ready = try? SignedPSBT.Ready.unsigned(draft) else { return SignedSend(draft: draft) }
        let phase: SignedSend.Phase = switch screen {
        case .signed: .ready(ready)
        case .refused: .refused(.notReplayProtected(hashTypes: [0x01]))
        case .sending: .broadcasting
        case .sent: .sent(txid: ready.txid)
        case .unknownOutcome: .failed(.outcomeUnknown("Connection reset by peer"), ready)
        case .sendRefused: .failed(.refused("min relay fee not met"), ready)
        default: .scanning
        }
        return SignedSend(draft: draft, showing: phase)
    }
}
#endif
