import KingletKit
import SwiftUI

/// The chosen coins to one new coin of the wallet's own: the fee rate and a note, then the
/// same review and signer round trip as Send. Worth it while fees are low (db-18).
struct ConsolidateView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(ServerStore.self) private var server
    let coins: [Coin]
    let onClose: () -> Void
    @State private var feeRateText = ""
    @State private var fees: FeeInfo?
    @State private var feeProblem: ConnectionProblem?
    @State private var result: Result<PSBTDraft, SendProblem>?
    @State private var reviewing = false
    @State private var noteText = ""
    @FocusState private var editing: Bool

    /// A pending send that spends one of the chosen coins, a payment first.
    private var pendingSharing: PendingSend? {
        let chosen = Set(coins.map(\.outpoint))
        let sharing = wallet.pendingSends.filter { !chosen.isDisjoint(with: $0.inputs) }
        return sharing.first(where: \.binds) ?? sharing.first
    }

    var body: some View {
        Form {
            // Not bound by an earlier send, as it pays no one, but it can still undo one.
            // Any pending send, bound or not, and any of its coins.
            if let sharing = pendingSharing {
                Section {
                    Label(sharing.binds ? "A payment may have been sent with one of these coins. Only one of the two transactions can confirm."
                                        : "A transaction may have been sent with one of these coins. Only one of the two transactions can confirm.",
                          systemImage: "clock.arrow.circlepath")
                        .foregroundStyle(.warning)
                }
            }
            Section {
                LabeledContent { AmountText(sats: coins.reduce(0) { $0 + $1.value }) } label: { Text("\(coins.count) coins") }
            } footer: {
                Text("They become one coin in your wallet. You pay only the fee.")
            }
            FeeRateSection(fees: fees, problem: feeProblem, text: $feeRateText, editing: $editing)
            Section {
                TextField("Note", text: $noteText)
                    .focused($editing)
            } header: {
                Text("Note")
            } footer: {
                Text("For you, in Transactions.")
            }
        }
        .safeAreaInset(edge: .bottom) {
            FlowButtonBar(title: "Next", problem: problemMessage) {
                editing = false
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                review()
                if case .success = result { reviewing = true }
            }
        }
        .navigationTitle("Consolidate")
        .gradientTitle()
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $reviewing) {
            if case .success(let draft) = result {
                ReviewView(draft: draft.noting(noteText), onClose: onClose)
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
            fees = try await wallet.feeInfo(config)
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
        guard let address = wallet.consolidationAddress() else {
            result = .failure(.other("no wallet"))
            return
        }
        do {
            result = .success(try wallet.draftConsolidation(SendRequest(address: address, amount: nil, feeRate: feeRate,
                                                                        coins: coins.map(\.outpoint)),
                                                            minimumFeeRate: fees.minimum))
        } catch .insufficientFunds {
            result = .failure(.other(String(localized: "The coins do not cover the fee at this rate.")))
        } catch {
            result = .failure(error)
        }
    }
}

/// How Review shows a speed up that spends one coin more, and the way to pick another.
struct ExtraCoinChoice {
    let send: WaitingSend
    let feeRate: SatPerVB
    let minimumFeeRate: SatPerVB
    let pick: (String) -> Void
}

/// On Review: the coin a speed up adds, and the way to pick another.
struct ExtraCoinLink: View {
    @Environment(WalletStore.self) private var wallet
    let outpoint: String
    let choice: ExtraCoinChoice

    var body: some View {
        let coin = wallet.snapshot?.coins.first { $0.outpoint == outpoint }
        NavigationLink {
            ExtraCoinList(choice: choice, current: outpoint)
        } label: {
            LabeledContent {
                if let coin { AmountText(sats: coin.value) }
            } label: {
                Text("Extra coin")
                if let note = coin.flatMap(wallet.note(for:)) {
                    Text(note)
                }
            }
        }
    }
}

/// The coins a speed up can add. Only those that are enough can be picked; the others say
/// why and do nothing (the user's choice, 24 Oct). The one in use comes first.
struct ExtraCoinList: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss
    let choice: ExtraCoinChoice
    let current: String
    @State private var coins: Result<[SpeedUpCoin], SendProblem>?

    var body: some View {
        List {
            switch coins {
            case .success(let list):
                Section {
                    ForEach(list.sorted { ($0.id == current ? 0 : 1) < ($1.id == current ? 0 : 1) }) { item in
                        if item.usable {
                            Button {
                                choice.pick(item.id)
                                dismiss()
                            } label: {
                                ExtraCoinRow(item: item, note: wallet.note(for: item.coin), chosen: item.id == current)
                            }
                            .foregroundStyle(Color.primary)
                        } else {
                            ExtraCoinRow(item: item, note: wallet.note(for: item.coin), chosen: false)
                        }
                    }
                } footer: {
                    Text("At \(choice.feeRate.formatted()) sat/vB.")
                }
            case .failure(let problem):
                Text(problem.message).foregroundStyle(.warning)
            case nil:
                ProgressView()
            }
        }
        .navigationTitle("Extra coin")
        .gradientTitle()
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do throws(SendProblem) {
                coins = .success(try wallet.speedUpCoins(choice.send.txid, feeRate: choice.feeRate,
                                                         minimumFeeRate: choice.minimumFeeRate))
            } catch {
                coins = .failure(error)
            }
        }
    }
}

private struct ExtraCoinRow: View {
    let item: SpeedUpCoin
    let note: String?
    let chosen: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "checkmark")
                .foregroundStyle(Color.accentColor)
                .opacity(chosen ? 1 : 0)
            VStack(alignment: .leading, spacing: 2) {
                if let time = item.coin.time {
                    RowDate(date: time)
                }
                if let reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondaryText)
                }
                if let note {
                    Text(note)
                        .font(.caption)
                }
            }
            Spacer()
            AmountText(sats: item.coin.value, showsUnit: false)
                .rowAmount()
        }
        .foregroundStyle(item.usable ? Color.primary : Color.secondaryText)
    }

    private var reason: LocalizedStringResource? {
        switch item.state {
        // Statements, not a switch expression: the compiler lists only the first literal of
        // a switch expression whose type is optional, and the catalog would miss the rest.
        case .usable: return nil
        case .tooSmall: return "Too small"
        case .unconfirmed: return "Not confirmed"
        case .locked: return "Locked"
        case .unusable: return "Can't be added"
        }
    }
}
