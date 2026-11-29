#if DEBUG
import BitcoinDevKit
import Foundation

// Debug builds only: what the app's previews and debug screens (App/Sources/DebugScreens.swift)
// need to show a step that otherwise takes a signer or a server. A Ready made here carries no
// signatures, so no node would take it.

extension SignedPSBT.Ready {
    /// The draft's own unsigned transaction, standing in for the signer's answer.
    public static func unsigned(_ draft: PSBTDraft) throws -> SignedPSBT.Ready {
        let tx = try Psbt(psbtBase64: draft.base64).extractTxUncheckedFeeRate()
        return SignedPSBT.Ready(transaction: tx, txid: tx.computeTxid().description)
    }
}

extension ConnectionReport {
    /// What a server's check answered, without a server.
    public static func debug(serverVersion: String, tipHeight: UInt32) -> ConnectionReport {
        ConnectionReport(serverVersion: serverVersion, protocolMax: ConnectionCheck.requiredProtocol, tipHeight: tipHeight)
    }
}
#endif
