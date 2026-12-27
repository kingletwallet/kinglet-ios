import KingletKit
import SwiftUI

/// Recipient, amount and fee rate; then review the unsigned transaction and show it to the
/// signer as an animated QR code. Nothing is signed or broadcast here.
struct SendView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(ServerStore.self) private var server
    @State private var address = ""
    @State private var amountText = ""
    /// Fixed when the sheet opens: the typed text is read in the unit it was typed in, even
    /// if the setting were to change meanwhile (db-35).
    @State private var unit = AmountUnit.current
    @State private var sendAll = false
    @State private var feeRateText = ""
    @State private var fees: FeeInfo?
    @State private var feeProblem: ConnectionProblem?
    @State private var result: Result<PSBTDraft, SendProblem>?
    /// The last draft's coins, so that a new amount does not draw other coins at random and
    /// Review's amounts for small change come out as said.
    @State private var lastCoins: [String]?
    @State private var reviewing = false
    /// Bumped on each paste that brought text, for the same haptic as Copy.
    @State private var pastes = 0
    @State private var scanningAddress = false
    /// The scanned code asked for an amount Kinglet could not read.
    @State private var scanAskedAmount = false
    /// The amount field's text as filled in from a scanned code, while it stands.
    @State private var scannedAmountText: String?
    @State private var noteText = ""
    @AppStorage("showDetails") private var advanced = false
    #if DEBUG
    @State private var debugFilled = false
    #endif
    /// The coins chosen in Coins: the send spends exactly these. nil lets Kinglet choose.
    var coins: [Coin]?
    /// Closes the send sheet: on Close at any step before sending, and on Done after.
    let onClose: () -> Void

    /// Any text field; cleared on Review so the keyboard does not hide the outcome.
    @FocusState private var editing: Bool

    /// What this send can spend: the chosen coins, or all that is spendable. Nil before the
    /// first sync.
    private var spendable: UInt64? {
        guard let snapshot = wallet.snapshot, snapshot.syncedHeight != nil else { return nil }
        return coins.map { $0.reduce(0) { $0 + $1.value } } ?? snapshot.balance.spendable
    }

    /// The typed amount when it is more than can be spent, said as soon as it is typed.
    private var overSpendable: UInt64? {
        guard !sendAll, let sats = XBTAmount.parse(amountText, in: unit), let spendable, sats > spendable else { return nil }
        return spendable
    }

    /// Why less can be sent than the balance shows, said only when the user asks for more
    /// than that or for all of it, and only for locked mining rewards (decision 26 Dec): the
    /// list and the wallet do not name them outside Advanced.
    private var lockedReason: LocalizedStringResource? {
        guard coins == nil, overSpendable != nil || sendAll,
              let balance = wallet.snapshot?.balance, balance.lockedCoinbase > 0 else { return nil }
        return balance.unconfirmed == 0 ? "The rest is locked mining rewards."
            : "Part of the rest is locked mining rewards."
    }

    var body: some View {
        Form {
            // Only when this send is bound to one: a pending consolidation, speed up or cancel
            // binds nothing, so the claim below would not hold.
            if !wallet.pendingCoins.isEmpty {
                Section {
                    Label("A payment may have been sent. This one uses one of its coins, so only one of the two transactions can confirm.",
                          systemImage: "clock.arrow.circlepath")
                        .foregroundStyle(.warning)
                }
            }
            if let coins {
                Section {
                    LabeledContent { AmountText(sats: coins.reduce(0) { $0 + $1.value }) } label: { Text("\(coins.count) coins") }
                } header: {
                    Text("From")
                } footer: {
                    Text("Only the coins you chose are spent.")
                }
            }
            Section("To") {
                WrappingTextField(text: $address, placeholder: "bc1…", accessibilityLabel: "Address to send to")
                // Filled buttons side by side, like Copy and Share on Receive. A bordered style
                // also keeps the row from triggering both at once.
                HStack(spacing: 12) {
                    Button {
                        address = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        scanAskedAmount = false
                        if !address.isEmpty { pastes += 1 }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    .secondaryButton()
                    Button { scanningAddress = true } label: {
                        Label("Scan", systemImage: "qrcode.viewfinder")
                    }
                    .secondaryButton()
                }
                .sensoryFeedback(.success, trigger: pastes)
                if scanAskedAmount {
                    Text("The code also asked for an amount. Enter it yourself below.")
                        .font(.footnote)
                        .foregroundStyle(.warning)
                }
            }

            Section {
                Toggle("Send all", isOn: $sendAll)
                if !sendAll {
                    AmountField(text: $amountText, unit: unit)
                    if amountText == scannedAmountText {
                        Text("This amount comes from the code. Check it.")
                            .font(.footnote)
                            .foregroundStyle(.warning)
                    }
                }
            } header: {
                Text(unit == .sats ? "Amount (sats)" : "Amount (XBT)")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let spendable {
                        if let overSpendable {
                            Text("More than you can spend. At most \(XBT.format(overSpendable)), and the fee comes on top.")
                                .foregroundStyle(.warning)
                        } else {
                            Text("You can send up to \(XBT.format(spendable)).")
                        }
                        if let lockedReason {
                            Text(lockedReason)
                        }
                    }
                }
            }

            FeeRateSection(fees: fees, problem: feeProblem, text: $feeRateText, editing: $editing)

            if advanced {
                Section {
                    TextField("Note", text: $noteText)
                } header: {
                    Text("Note")
                } footer: {
                    Text("For you, in Transactions. It is not sent with the payment.")
                }
            }
        }
        // A real button, like Send on the home screen, kept above the keyboard. Never
        // disabled: a tap that does nothing says nothing. What is missing is said right
        // above it instead, where the eye already is.
        .safeAreaInset(edge: .bottom) {
            FlowButtonBar(title: "Next", problem: problemMessage) {
                // Close the keyboard right away, before Review is pushed: closing it from a
                // later view update made the push get lost.
                editing = false
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                review()
                if case .success = result { reviewing = true }
            }
        }
        .navigationTitle("Send")
        .gradientTitle()
        // Close sits on the right in every step of this sheet, away from the back button.
        .navigationDestination(isPresented: $reviewing) {
            if case .success(let draft) = result {
                ReviewView(draft: draft.noting(advanced ? noteText : ""), onClose: onClose)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Close", action: onClose)
            }
        }
        .onChange(of: address) { result = nil }
        .sheet(isPresented: $scanningAddress) {
            AddressScanView { scanned in
                address = scanned.address
                // An amount from an earlier code must not stay with this address.
                if amountText == scannedAmountText { amountText = "" }
                scannedAmountText = scanned.amount.flatMap { XBTAmount.fieldText($0, in: unit) }
                if let scannedAmountText {
                    amountText = scannedAmountText
                    sendAll = false
                }
                scanAskedAmount = scanned.askedAmount && scannedAmountText == nil
                pastes += 1
            }
        }
        .onChange(of: amountText) { result = nil }
        .onChange(of: sendAll) { result = nil }
        .onChange(of: feeRateText) { result = nil }
        .task { await loadFees() }
        #if DEBUG
        // Once: coming back from Review must not type the amount again.
        .onAppear {
            guard !debugFilled else { return }
            debugFilled = true
            switch DebugScreen.current {
            case .lockedSend, .lockedSendUnconfirmed:
                let spendable = wallet.snapshot?.balance.spendable ?? 0
                amountText = XBTAmount.fieldText(spendable + 100_000_000, in: unit) ?? ""
            case .lockedSendAll: sendAll = true
            default: break
            }
        }
        #endif
        // The spendable amount above must be current when the screen opens.
        .task {
            if let config = wallet.server(server) { await wallet.sync(config) }
        }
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

    private func review() {
        if address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result = .failure(.other(String(localized: "Enter the address to send to.")))
            return
        }
        if !sendAll && amountText.isEmpty {
            result = .failure(.other(String(localized: "Enter an amount, or turn on Send all.")))
            return
        }
        if let overSpendable {
            result = .failure(.other(String(localized: "More than you can spend. At most \(XBT.format(overSpendable)), and the fee comes on top.")))
            return
        }
        guard let fees else {
            result = .failure(.other(feeProblem.map { String(localized: "\($0.title). \($0.advice)") } ?? String(localized: "Still asking your server for the fee rate. Try again in a moment.")))
            return
        }
        guard let feeRate = SatPerVB(feeRateText) else {
            result = .failure(.other(String(localized: "Enter the fee rate in sat/vB, with at most one decimal.")))
            return
        }
        var amount: UInt64?
        if !sendAll {
            guard let sats = XBTAmount.parse(amountText, in: unit) else {
                result = .failure(.other(unit == .sats ? String(localized: "Enter the amount as a whole number of sats.")
                                                       : String(localized: "Enter the amount in XBT with at most 8 decimals.")))
                return
            }
            amount = sats
        }
        do {
            let draft = try wallet.draft(SendRequest(address: address, amount: amount, feeRate: feeRate,
                                                     coins: coins?.map(\.outpoint), preferredCoins: lastCoins),
                                         minimumFeeRate: fees.minimum)
            lastCoins = draft.spentCoins
            result = .success(draft)
        } catch .insufficientFunds where coins != nil {
            result = .failure(.other(String(localized: "Not enough in the chosen coins for this amount and fee.")))
        } catch {
            result = .failure(error)
        }
    }
}

/// Change below the dust limit went to the fee: how much, and the two amounts that keep it out
/// of the fee. Text only (db-d35): typed in Send, each gives exactly that transaction.
private struct SmallChangeText: View {
    let small: SmallChange

    var body: some View {
        Text("The \(XBT.format(small.sats)) left over is too little to come back as change, so it goes to the fee.")
        Text("**Send \(XBT.format(small.sendAll.amount)).** Fee \(XBT.format(small.sendAll.fee)), no change.")
        if let keep = small.keepChange {
            Text("**Send \(XBT.format(keep.amount)).** Fee \(XBT.format(keep.fee)), \(XBT.format(keep.change)) back.")
        }
    }
}

/// What the signer will be asked to sign, and the way to it. For a speed up, also what the
/// replaced send paid.
struct ReviewView: View {
    let draft: PSBTDraft
    /// For a speed up that adds a coin: the way to pick another.
    var extraCoin: ExtraCoinChoice?
    let onClose: () -> Void
    @State private var showingQR = false
    @AppStorage("showDetails") private var advanced = false
    @Environment(WalletStore.self) private var wallet

    /// Review's warning about the fee (HighFee): it stops nothing.
    @ViewBuilder private func highFeeText(_ high: HighFee) -> some View {
        switch high {
        case .moreThanAmount: Text("The fee is more than the amount.")
        case .share(let percent): Text("The fee is \(Int(clamping: percent))% of the amount.")
        case .rate(let rate): Text("\(rate.formatted()) sat/vB is a very high fee rate.")
        }
    }

    var body: some View {
        List {
        // Above the rows, as Send's warnings are, so it is read before the numbers.
        if let high = draft.highFee {
            Section {
                Label { highFeeText(high) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .foregroundStyle(.warning)
            }
        }
        Section {
            // The address under its label, left aligned like everywhere else: it is read and
            // compared from the left.
            VStack(alignment: .leading, spacing: 4) {
                RecipientHeading(draft: draft)
                AddressText(address: draft.recipient, style: .subheadline, color: UIColor(.secondaryText))
            }
            PaymentRows(draft: draft, showsFeeRate: true)
            // Among the main rows, not under Advanced: a coin the user did not choose is spent.
            // Coins belong to Advanced: without it Kinglet's choice stands.
            if advanced, let extraCoin, let outpoint = draft.addedCoins.first {
                ExtraCoinLink(outpoint: outpoint, choice: extraCoin)
            }
            if let note = draft.note {
                LabeledContent("Note", value: note)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let small = draft.smallChange {
                    SmallChangeText(small: small)
                }
                if !draft.addedCoins.isEmpty {
                    Text(advanced
                         ? "Your change cannot cover the higher fee, so Kinglet adds one more coin. Tap Extra coin to choose a different one."
                         : "The change from your transaction cannot cover the higher fee, so the rest of the fee comes from your balance.")
                }
                if draft.replacing?.cancels == true {
                    Text("This cancels your payment. Only one of the two can confirm. When one of your transactions is confirmed in a block, the other can never confirm.")
                } else if draft.replacing != nil {
                    Text("This replaces your waiting transaction. Only one of the two can confirm.")
                }
                if draft.recipientIsOwn {
                    Text("The address is yours, so your signer shows it all as change.")
                }
                Text("Check the address and amount again on your signer. It should say unified sighash (0x21).")
            }
        }
        }
        // The next step as a button at the bottom, like Next on the form before it.
        .safeAreaInset(edge: .bottom) {
            FlowButtonBar(title: "Show QR", systemImage: "qrcode",
                          hint: "Your signer scans the code to sign the transaction.") { showingQR = true }
        }
        .navigationDestination(isPresented: $showingQR) {
            AnimatedQRView(draft: draft, onClose: onClose, fingerprint: wallet.descriptors?.fingerprint)
        }
        .navigationTitle("Review")
        .gradientTitle()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Close", action: onClose)
            }
        }
    }
}

extension SendProblem {
    var message: LocalizedStringResource {
        switch self {
        case .invalidAddress: "Not a valid address. Bitcoin XBT uses mainnet addresses (bc1…, 1…, 3…)."
        case .insufficientFunds: "Not enough funds for this amount and fee."
        case .feeRateBelowMinimum(let minimum): "Your server does not relay below \(minimum.formatted()) sat/vB."
        case .amountTooSmall(let minimum): minimum == 0 ? "Enter an amount above zero." : "Below the dust limit. At least \(XBTAmount.string(minimum)) to this kind of address."
        case .earlierSendUnsettled: "A payment may have been sent. Tap Close, pull to refresh, then try again."
        case .speedUpBelowMinimum(let minimum): "At least \(minimum.formatted()) sat/vB to replace it."
        case .coinsNotSpendable: "Some of the chosen coins cannot be spent now. Choose again in Coins."
        case .selectionMissesEarlierSend: "A payment may have been sent. In Coins, choose the coin marked May be spent too, so only one of the two transactions can confirm."
        case .notEnoughToSpeedUp: "Not enough to speed up at this fee rate. Try a lower one."
        case .notEnoughToCancel: "The coins hold too little to cancel at this fee rate. Try a lower one."
        case .failedSelfCheck(let detail): "The transaction failed Kinglet's own check and is not shown to the signer. (\(detail))"
        case .noLongerWaiting: "This transaction is no longer waiting. Tap Close, pull to refresh."
        case .cancelToSelf: "This transaction goes to your own wallet. There is no payment to cancel."
        case .unreadableAddress: "An address in this transaction could not be read."
        case .notInDemo: "The demo wallet has nothing to speed up or cancel."
        case .watchOnly: "This wallet is watch-only. To send, add the wallet again from your signer."
        // Either a library's own words or a sentence the app wrote with String(localized:).
        case .other(let detail): "\(detail)"
        }
    }
}

/// Reads a recipient from a QR code: an address or a bitcoin: URI. Anything else says why and
/// scanning goes on.
private struct AddressScanView: View {
    let onFound: (ScannedAddress) -> Void

    var body: some View {
        SingleCodeScanView(title: "Scan address",
                           refusal: "Not a Bitcoin XBT address (bc1…, 1…, 3…).",
                           noCamera: "This device has no camera. Paste the address instead.") { code in
            guard let scanned = ScannedAddress(code) else { return false }
            onFound(scanned)
            return true
        }
    }
}

#if DEBUG
#Preview("Send") { NavigationStack { SendView {} }.previewing(.funded) }
#Preview("Send, pending") { NavigationStack { SendView {} }.previewing(.pendingSend) }
#endif

#if DEBUG
#Preview("Review") {
    WithPreviewDraft { draft in
        NavigationStack { ReviewView(draft: draft) {} }
    }
    .previewing(.funded)
}
#endif
