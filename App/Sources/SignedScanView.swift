import KingletKit
import SwiftUI

/// Scans the signer's answer, checks it against the reviewed draft and broadcasts it.
/// Nothing is sent unless every signature verifies and carries the opt-in bit (0x21).
struct SignedScanView: View {
    let draft: PSBTDraft
    let onDone: () -> Void
    /// Closes the whole sheet, not just this step.
    let onCancel: () -> Void
    @Environment(WalletStore.self) private var wallet
    @Environment(WalletList.self) private var wallets
    @Environment(ServerStore.self) private var server
    @State private var send: SignedSend
    @State private var camera: CameraAccess.Status?

    init(draft: PSBTDraft, onDone: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.draft = draft
        self.onDone = onDone
        self.onCancel = onCancel
        _send = State(initialValue: SignedSend(draft: draft))
    }

    #if DEBUG
    /// A send already some way along, for previews and debug screens.
    init(send: SignedSend, onDone: @escaping () -> Void = {}, onCancel: @escaping () -> Void = {}) {
        self.draft = send.draft
        self.onDone = onDone
        self.onCancel = onCancel
        _send = State(initialValue: send)
    }
    #endif

    var body: some View {
        Group {
            switch send.phase {
            case .scanning: scanningView
            case .ready(let ready): readyView(ready)
            case .refused(let problem): refusedView(problem)
            case .broadcasting: ProgressView("Sending…")
            case .sent(let txid): SentView(txid: txid, replacing: draft.replacing)
            case .failed(let problem, let ready): failedView(problem, ready)
            }
        }
        .padding()
        // Each step's one action, at the bottom like the rest of the send flow.
        .safeAreaInset(edge: .bottom) {
            switch send.phase {
            case .ready:
                FlowButtonBar(title: draft.replacing == nil ? "Send" : draft.replacing?.cancels == true ? "Cancel payment" : "Speed up",
                              systemImage: "paperplane",
                              hint: server.config == nil ? "Set your server first." : nil) {
                    // No confirmation after this: the screen shows what is sent, and the signer
                    // has already asked (decision db-d15).
                    Task { await broadcast() }
                }
            case .refused:
                FlowButtonBar(title: "Scan again", systemImage: "qrcode.viewfinder") { send.scanAgain() }
            case .sent:
                FlowButtonBar(title: "Done", action: onDone)
            // A refusal comes back the same however often it is sent, so only Close.
            case .failed(let problem, _) where problem.refusal == nil:
                FlowButtonBar(title: "Send again", systemImage: "arrow.clockwise",
                              hint: problem.mayHaveBeenSent ? "Sending again cannot pay twice." : nil) {
                    Task { await broadcast() }
                }
            case .scanning, .broadcasting, .failed:
                EmptyView()
            }
        }
        .navigationTitle("Signed transaction")
        .gradientTitle()
        .navigationBarTitleDisplayMode(.inline)
        // Once sending has started there is no way back: only Done, after it is sent.
        .navigationBarBackButtonHidden(send.isFinal)
        .interactiveDismissDisabled(send.isFinal)
        .toolbar {
            if !send.isFinal {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", action: onCancel)
                }
            }
        }
        .task { camera = await CameraAccess.request() }
    }

    private var scanningView: some View {
        VStack(spacing: 16) {
            switch camera {
            case .allowed?:
                QRCameraView { send.receive($0) }
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 12))
                    .accessibilityLabel("Camera viewfinder")
            case .denied?:
                Label("Kinglet may not use the camera. Allow it in Settings → Privacy & Security → Camera.",
                      systemImage: "camera.badge.ellipsis")
            case .unavailable?:
                Label("This device has no camera.", systemImage: "camera")
            case nil:
                ProgressView()
            }
            if let problem = send.scanProblem {
                Label(problem.message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.warning)
            }
            if let progress = send.progress {
                ProgressView(value: progress)
                Text("Keep the camera on the animated code.")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            } else {
                Text("On your signer, after approving, show the signed transaction's QR code.")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            }
            Spacer()
        }
    }

    private func readyView(_ ready: SignedPSBT.Ready) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.positive)
                    .accessibilityHidden(true)
                // Under the seal, before the payment: signed, and safe from replay on SHA256.
                VStack(spacing: 8) {
                    Text("Signed and checked").font(.title2.bold())
                    Label("Replay protected (unified sighash 0x21).",
                          systemImage: "lock.shield")
                        .font(.subheadline)
                        .foregroundStyle(.positive)
                }
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        RecipientHeading(draft: draft)
                        AddressText(address: draft.recipient, color: UIColor(.secondaryText))
                    }
                    PaymentRows(draft: draft)
                }
                .padding()
                .background(.fill.tertiary, in: .rect(cornerRadius: 12))
            }
        }
    }

    private func refusedView(_ problem: SignedPSBT.Problem) -> some View {
        ContentUnavailableView {
            Label(problem.title, systemImage: "xmark.octagon")
        } description: {
            Text(problem.message)
        }
    }

    private func failedView(_ problem: BroadcastProblem, _ ready: SignedPSBT.Ready) -> some View {
        ContentUnavailableView {
            Label(problem.title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(problem.message)
            if let advice = problem.refusalAdvice {
                Text(advice)
            }
        }
    }

    private func broadcast() async {
        guard let config = server.config else { return }
        await send.send(to: config) { [wallet, draft] (ready, server) async throws(BroadcastProblem) -> String in
            try await wallet.broadcast(ready, for: draft, server: server)
        }
        // Then the other wallets, so a payment to one of them shows as Moving without a pull.
        if case .sent(let txid) = send.phase {
            await wallets.syncAfterSend(txid, from: wallets.entry(of: wallet)?.id, to: draft.recipient, config)
        }
    }
}

/// The server took the transaction. The icon arrives with a spring and a success tap, the one
/// moment in the flow that celebrates, and says no more than Sent: it still waits for a block.
struct SentView: View {
    let txid: String
    let replacing: Replacement?
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "paperplane.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.positive)
                .symbolEffect(.bounce.up, value: shown)
                .scaleEffect(shown || reduceMotion ? 1 : 0.5)
                .opacity(shown ? 1 : 0)
                .accessibilityHidden(true)
            Text(replacing == nil || replacing?.cancels == true ? "Sent" : "Sped up").font(.title2.bold())
            VStack(alignment: .leading, spacing: 4) {
                Text("Transaction ID")
                SelectableAddressText(address: txid, style: .caption1, color: UIColor(.secondaryText))
            }
            .padding()
            .background(.fill.tertiary, in: .rect(cornerRadius: 12))
            Text(replacing == nil ? "It shows as unconfirmed until it is confirmed in a block."
                 : replacing?.cancels == true ? "It cancels your payment. When it is confirmed in a block, the old transaction can never confirm."
                 : "It replaces your waiting transaction. It shows as unconfirmed until it is confirmed in a block.")
                .font(.footnote)
                .foregroundStyle(.secondaryText)
            Spacer()
        }
        .sensoryFeedback(.success, trigger: shown) { _, new in new }
        .onAppear {
            withAnimation(.spring(duration: 0.5, bounce: 0.45)) { shown = true }
        }
    }
}

#if DEBUG
#Preview("Signed and checked") { DebugScreenView(screen: .signed) }
#Preview("Refused") { DebugScreenView(screen: .refused) }
#Preview("Outcome unknown") { DebugScreenView(screen: .unknownOutcome) }
#Preview("Send refused") { DebugScreenView(screen: .sendRefused) }

#Preview("Sent") {
    SentView(txid: "6c2e8831f0a4b1d7c95e3a2b7d4f60e18c9a5b3d2e1f7a6c4b8d9e0f1a2b3c4d", replacing: nil)
        .padding()
}
#endif

extension PSBTScanner.Problem {
    var message: LocalizedStringResource {
        switch self {
        case .notAPSBT: "That QR code is not a signed transaction. Show the signed transaction on your signer."
        case .corruptQR: "That QR code could not be read. Keep scanning. If it keeps failing, use a lower density on the signer."
        }
    }
}

extension SignedPSBT.Problem {
    var title: LocalizedStringResource {
        switch self {
        case .notAPSBT: "Not a transaction"
        case .differentTransaction: "Not the transaction you reviewed"
        case .rejected: "Signature check failed"
        case .notReplayProtected: "Not replay protected"
        }
    }

    var message: LocalizedStringResource {
        switch self {
        case .notAPSBT: "The code could not be read as a transaction."
        case .differentTransaction: "The signed transaction differs from the one Kinglet built. Nothing was sent. Tap Close and make the payment again."
        case .rejected(let detail): "The transaction is not completely and correctly signed, so it was not sent. Did you sign with the right seed? (\(detail))"
        case .notReplayProtected: "At least one signature is standard (0x01) instead of unified (0x21). It is valid on BLAKE2b, but the same transaction could be replayed on BTC, so Kinglet does not send it. Sign again and check that your signer supports unified sighash (0x21)."
        }
    }
}

extension BroadcastProblem {
    var mayHaveBeenSent: Bool {
        if case .outcomeUnknown = self { true } else { false }
    }

    var title: LocalizedStringResource {
        if case .outcomeUnknown = self { return "It may have been sent" }
        return "Not sent"
    }

    var message: LocalizedStringResource {
        switch self {
        case .connection(let problem): "\(problem.title). \(problem.advice) Nothing was sent."
        case .refused: refusalMessage
        case .txidMismatch(let txid): "Your server reported another transaction ID (\(txid)). Check your wallet before trying again."
        case .outcomeUnknown: "The connection broke before your server answered. Check your connection and tap Send again."
        }
    }

    // `return` in each case: on a switch over an optional the compiler extracts only the
    // first literal into the String Catalog otherwise.
    private var refusalMessage: LocalizedStringResource {
        switch refusal {
        case .dust: return "An amount is too small for your server. Nothing was sent."
        case .feeTooLow: return "The fee is too low for your server. Nothing was sent."
        case .replacementFeeTooLow: return "The fee is too low to replace your waiting transaction. Nothing was sent."
        case .alreadySpent: return "A coin in it is already spent. Nothing was sent."
        case .other(let reason): return "Your server did not accept the transaction. It said \"\(reason)\". Nothing was sent."
        case nil: return "Your server did not accept the transaction. Nothing was sent."
        }
    }

    /// What to do after a refusal, on the screen with Close.
    var refusalAdvice: LocalizedStringResource? {
        switch refusal {
        case .dust: return "Tap Close and send a larger amount."
        case .feeTooLow, .replacementFeeTooLow: return "Tap Close and choose a higher fee."
        case .alreadySpent: return "Tap Close and pull to refresh."
        case .other, nil: return nil
        }
    }
}
