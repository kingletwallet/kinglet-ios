import BitcoinDevKit
import Foundation

/// Turns a fully signed PSBT into a transaction the app may broadcast.
///
/// The recipe is `finalize()` followed by `extractTxVerified()`. `finalize()` alone is not
/// enough: it skips inputs that already carry a final script, so an already finalized
/// but tampered PSBT would pass. `extractTxVerified()` runs the script interpreter over
/// every input, finalized or not (miniscript `PsbtExt::extract`, patched for unified
/// sighash).
///
/// This does not check the opt-in bit; a valid `0x01` signature passes. Replay protection
/// is judged separately.
public enum PSBTFinalizer {
    public enum Failure: Error, Equatable {
        /// `finalize()` could not complete one or more inputs (missing or invalid signatures).
        case couldNotFinalize(String)
        /// The finalized transaction failed script verification.
        case verificationFailed(String)
    }

    public static func finalizeAndVerify(_ psbt: Psbt) throws(Failure) -> Transaction {
        let result = psbt.finalize()
        guard result.couldFinalize else {
            throw .couldNotFinalize(result.errors.map { "\($0)" } ?? "unknown")
        }
        do {
            return try result.psbt.extractTxVerified()
        } catch {
            throw .verificationFailed("\(error)")
        }
    }
}
