import KingletKit
import SwiftUI

/// A send still waiting to confirm, and the way to replace it with a higher fee: then the
/// same review, signer round trip and broadcast as Send. Also the way to cancel it, always
/// for a dropped send and with Advanced for one still waiting (db-40).
struct SpeedUpView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(ServerStore.self) private var server
    let send: WaitingSend
    let onClose: () -> Void
    @State private var feeRateText = ""
    @State private var fees: FeeInfo?
    @State private var feeProblem: ConnectionProblem?
    @State private var result: Result<PSBTDraft, SendProblem>?
    @State private var reviewing = false
    @State private var cancelling = false
    @FocusState private var editing: Bool
    @AppStorage("showDetails") private var advanced = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("To")
                    AddressText(address: send.recipient, style: .subheadline, color: UIColor(.secondaryText))
                }
                LabeledContent { AmountText(sats: send.amount) } label: { Text("Amount") }
                LabeledContent {
                    AmountText(sats: send.fee)
                } label: {
                    Text("Fee paid")
                    Text("\(send.feeRate.formatted(.number.precision(.fractionLength(1)))) sat/vB")
                }
                if let suggested = fees?.suggested {
                    LabeledContent("Server suggests", value: "\(suggested.formatted()) sat/vB")
                }
                if let seen = send.seen {
                    LabeledContent("Sent") { Text(seen, format: .dateTime.day().month().hour().minute()) }
                }
                // Copied with the system's own menu (touch and hold), for a block explorer.
                VStack(alignment: .leading, spacing: 4) {
                    Text("Transaction ID")
                    Text(send.txid)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondaryText)
                        .textSelection(.enabled)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let suggested = fees?.suggested {
                        Text(send.feeRate >= Double(suggested.tenths) / 10
                             ? "Your fee is at least what your server suggests now, so it will likely confirm without speeding up."
                             : "Your server suggests \(suggested.formatted()) sat/vB now. With a higher fee it usually confirms sooner.")
                    }
                    if send.dropped {
                        Text("Your server no longer has this transaction. It is not cancelled. Other nodes may still have it. It can still confirm.")
                        // Cancel payment is not offered for a transaction to the wallet itself.
                        Text(send.toSelf ? "Tap Speed up to send it again with a higher fee."
                             : "Tap Speed up to send it again with a higher fee. Tap Cancel payment to send the XBT back to your wallet instead.")
                    } else {
                        Text("You can also wait. If it is not confirmed in a block after about two weeks, nodes usually drop it. It is not cancelled and can still confirm later.")
                    }
                }
            }
            if !send.toSelf, send.dropped || advanced {
                Section {
                    Button("Cancel payment", systemImage: "arrow.uturn.backward") { cancelling = true }
                } footer: {
                    Text("Cancel payment sends the XBT back to your wallet in a new transaction with a higher fee. Only one of the two can confirm. When one of your transactions is confirmed in a block, the other can never confirm.")
                }
            }

            FeeRateSection(fees: fees, problem: feeProblem, floor: send.minimumFeeRate, text: $feeRateText, editing: $editing)
            if send.sendsAll {
                Section {
                    Text("You sent everything, so the higher fee comes out of the amount.")
                        .font(.footnote)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            FlowButtonBar(title: "Speed up", problem: problemMessage) {
                editing = false
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                review()
                if case .success = result { reviewing = true }
            }
        }
        .navigationTitle("Speed up")
        .gradientTitle()
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $reviewing) {
            if case .success(let draft) = result {
                ReviewView(draft: draft, extraCoin: extraCoin, onClose: onClose)
            }
        }
        .navigationDestination(isPresented: $cancelling) {
            CancelPaymentView(send: send, onClose: onClose)
        }
        // Close, not Cancel, all through the flow: Cancel payment is another thing (db-40).
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Close", action: onClose)
            }
        }
        .onChange(of: feeRateText) { result = nil }
        .task { await loadFees() }
    }

    private func loadFees() async {
        guard let config = wallet.server(server) else { return }
        do {
            let info = try await wallet.feeInfo(config)
            fees = info
        } catch {
            feeProblem = error
        }
    }

    private var problemMessage: LocalizedStringResource? {
        if case .failure(let problem) = result { problem.message } else { nil }
    }

    /// Picking another coin on Review builds the replacement again with that coin.
    private var extraCoin: ExtraCoinChoice? {
        guard let fees, let feeRate = SatPerVB(feeRateText) else { return nil }
        return ExtraCoinChoice(send: send, feeRate: feeRate, minimumFeeRate: fees.minimum) { outpoint in
            do throws(SendProblem) {
                result = .success(try wallet.draftSpeedUp(send.txid, feeRate: feeRate, minimumFeeRate: fees.minimum,
                                                          adding: outpoint))
            } catch {
                result = .failure(error)
                reviewing = false
            }
        }
    }

    private func review() {
        guard let fees else {
            result = .failure(.other(feeProblem.map { String(localized: "\($0.title). \($0.advice)") } ?? String(localized: "Still asking your server for the fee rate. Try again in a moment.")))
            return
        }
        guard let feeRate = SatPerVB(feeRateText) else {
            result = .failure(.other(String(localized: "Enter the fee rate in sat/vB, with at most one decimal.")))
            return
        }
        do {
            result = .success(try wallet.draftSpeedUp(send.txid, feeRate: feeRate, minimumFeeRate: fees.minimum))
        } catch {
            result = .failure(error)
        }
    }
}

/// Cancelling a waiting send: its coins back to the wallet at a higher fee, then the same
/// review, signer round trip and broadcast as Send. The lowest rate is the cancel's own,
/// above Speed up's, since a cancel is smaller than the payment it replaces.
struct CancelPaymentView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(ServerStore.self) private var server
    let send: WaitingSend
    let onClose: () -> Void
    @State private var feeRateText = ""
    @State private var fees: FeeInfo?
    @State private var floor: SatPerVB?
    @State private var feeProblem: ConnectionProblem?
    @State private var result: Result<PSBTDraft, SendProblem>?
    @State private var reviewing = false
    @FocusState private var editing: Bool

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("To")
                    AddressText(address: send.recipient, style: .subheadline, color: UIColor(.secondaryText))
                }
                LabeledContent { AmountText(sats: send.amount) } label: { Text("Amount") }
                LabeledContent {
                    AmountText(sats: send.fee)
                } label: {
                    Text("Fee paid")
                    Text("\(send.feeRate.formatted(.number.precision(.fractionLength(1)))) sat/vB")
                }
            } footer: {
                // Why the rate must be higher, once the cancel's own minimum is known.
                if let floor {
                    Text("You paid \(send.feeRate.formatted(.number.precision(.fractionLength(1)))) sat/vB. Cancel payment needs at least \(floor.formatted()) sat/vB. A higher fee makes it more likely that the cancel is confirmed before the old payment.")
                }
            }
            FeeRateSection(fees: fees, problem: feeProblem, floor: floor ?? send.minimumFeeRate, text: $feeRateText,
                           editing: $editing)
        }
        .safeAreaInset(edge: .bottom) {
            FlowButtonBar(title: "Cancel payment", problem: problemMessage) {
                editing = false
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                review()
                if case .success = result { reviewing = true }
            }
        }
        .navigationTitle("Cancel payment")
        .gradientTitle()
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $reviewing) {
            if case .success(let draft) = result {
                ReviewView(draft: draft, onClose: onClose)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Close", action: onClose)
            }
        }
        .onChange(of: feeRateText) { result = nil }
        .task { await loadFees() }
    }

    private func loadFees() async {
        guard let config = wallet.server(server) else { return }
        do {
            let info = try await wallet.feeInfo(config)
            // The floor first, so the fee choices start from it.
            floor = try? wallet.cancelMinimumFeeRate(send.txid, minimumFeeRate: info.minimum)
            fees = info
        } catch {
            feeProblem = error
        }
    }

    private var problemMessage: LocalizedStringResource? {
        if case .failure(let problem) = result { problem.message } else { nil }
    }

    private func review() {
        guard let fees else {
            result = .failure(.other(feeProblem.map { String(localized: "\($0.title). \($0.advice)") } ?? String(localized: "Still asking your server for the fee rate. Try again in a moment.")))
            return
        }
        guard let feeRate = SatPerVB(feeRateText) else {
            result = .failure(.other(String(localized: "Enter the fee rate in sat/vB, with at most one decimal.")))
            return
        }
        do {
            result = .success(try wallet.draftCancel(send.txid, feeRate: feeRate, minimumFeeRate: fees.minimum))
        } catch {
            result = .failure(error)
        }
    }
}

/// A send waiting to confirm, on the home screen; tapping it opens Speed up.
struct WaitingSendRow: View {
    let amount: UInt64
    let dropped: Bool
    /// Back to this wallet, said as Transactions says it.
    var toSelf = false

    var body: some View {
        HStack {
            // White text and a grey icon: a state, like Unconfirmed in Transactions. The accent
            // is for what the user does.
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if toSelf {
                            Text("Sending \(XBT.format(amount)) to yourself")
                        } else {
                            Text("Sending \(XBT.format(amount))")
                        }
                    }
                    .foregroundStyle(Color.primary)
                    Text(dropped ? "Dropped by your server" : "Waiting to confirm")
                        .font(.caption)
                        .foregroundStyle(Color.secondaryText)
                }
            } icon: {
                // Breathes while it waits for a block; a dropped send is not waiting.
                Image(systemName: "hourglass")
                    .foregroundStyle(Color.secondaryText)
                    .symbolEffect(.breathe, isActive: !dropped)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(uiColor: .tertiaryLabel))
        }
        .contentShape(.rect)
    }
}

extension WaitingSendRow {
    init(send: WaitingSend) {
        self.init(amount: send.amount, dropped: send.dropped, toSelf: send.toSelf)
    }
}

#if DEBUG
#Preview("Waiting sends") {
    List {
        WaitingSendRow(amount: 25_000, dropped: false)
        WaitingSendRow(amount: 25_000, dropped: true)
        WaitingSendRow(amount: 500, dropped: false, toSelf: true)
    }
}
#endif
