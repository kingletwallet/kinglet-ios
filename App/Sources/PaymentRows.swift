import KingletKit
import SwiftUI

/// Over the recipient's address: To yourself for the sending wallet's own address, the
/// wallet's name for another wallet the list shows (db-d47), otherwise To.
struct RecipientHeading: View {
    let draft: PSBTDraft
    @Environment(WalletList.self) private var wallets
    @Environment(WalletStore.self) private var wallet

    var body: some View {
        if draft.recipientIsOwn {
            Text("To yourself")
        } else if let other = wallets.wallet(receiving: draft.recipient, from: wallets.entry(of: wallet)?.id) {
            Text("To \(other.name)")
        } else {
            Text("To")
        }
    }
}

/// The amounts of a transaction: what the recipient gets, the fee, what the wallet pays and
/// what it holds afterwards. With Advanced also the coins, as SeedSigner's "Transaction Math"
/// screen counts them, so every number the signer shows can be found here. SeedSigner counts
/// every output it can derive from the key as change, a payment to one of the wallet's own
/// addresses too, so then the two are shown as one sum, as SeedSigner does.
struct PaymentRows: View {
    let draft: PSBTDraft
    /// The rate under the fee, where it was chosen: what the fee pays, which is more than the
    /// rate chosen when change below the dust limit went to it.
    var showsFeeRate = false
    @Environment(WalletStore.self) private var wallet
    @AppStorage("showDetails") private var showDetails = false

    var body: some View {
        LabeledContent {
            AmountText(sats: draft.amount)
        } label: {
            Text("Amount")
            // A cancel's amount is what comes back, not a changed payment.
            if let was = draft.replacing, !was.cancels, was.previousAmount != draft.amount {
                Text("was \(XBT.format(was.previousAmount))")
            }
        }
        // The rate under the label, so it cannot be read as a factor of the amount.
        LabeledContent {
            AmountText(sats: draft.fee)
        } label: {
            Text("Fee")
            if showsFeeRate, let feeRate = draft.feeRate {
                Text("\(feeRate.formatted()) sat/vB")
            }
            if let was = draft.replacing {
                Text("was \(XBT.format(was.previousFee))")
            }
        }
        // To the wallet itself it would only repeat the fee.
        if !draft.recipientIsOwn {
            LabeledContent { AmountText(sats: draft.paid) } label: { Text("You pay") }
        }
        if let after = wallet.balance(after: draft) {
            LabeledContent { AmountText(sats: after) } label: { Text("Balance after") }
        }
        if showDetails {
            LabeledContent { AmountText(sats: draft.spent) } label: { Text("\(draft.inputCount) coins spent") }
            if draft.recipientIsOwn {
                LabeledContent { AmountText(sats: draft.amount + draft.change) } label: { Text("\(draft.change > 0 ? 2 : 1) coins back") }
            } else if draft.change > 0 {
                LabeledContent { AmountText(sats: draft.change) } label: { Text("Change") }
            }
        }
    }
}

#if DEBUG
#Preview("Payment rows") {
    WithPreviewDraft { draft in
        List { PaymentRows(draft: draft, showsFeeRate: true) }
    }
    .previewing(.funded)
}
#endif
