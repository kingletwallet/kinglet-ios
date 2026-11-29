import BitcoinDevKit
import Foundation

/// The signer's answer, checked before anything is broadcast.
///
/// SeedSigner returns a trimmed PSBT: the unsigned transaction plus `partial_sigs` and
/// `sighash_type`, or `final_scriptwitness` for taproot. It is combined with the app's own
/// PSBT, which carries the UTXOs and derivations, then finalized and verified. Only a
/// transaction whose every input is signed with the opt-in bit (0x21) is ready: a valid
/// 0x01 signature is accepted by BLAKE2b and can be replayed to bitcoin.
public enum SignedPSBT {
    public enum Problem: Error, Equatable, Sendable {
        case notAPSBT
        /// The answer is for another transaction than the one the app built.
        case differentTransaction
        /// Not fully signed, or a signature does not verify.
        case rejected(String)
        /// Valid, but not every input is signed with the opt-in bit (0x21): replayable to bitcoin.
        case notReplayProtected(hashTypes: [UInt8?])
    }

    public struct Ready: Sendable {
        public let transaction: Transaction
        public let txid: String
    }

    static let unified: UInt8 = 0x21

    public static func verify(answer: SignerAnswer, draft: Data) throws(Problem) -> Ready {
        switch answer {
        case .psbt(let signed): try verify(signed: signed, draft: draft)
        case .transaction(let tx): try verify(transaction: tx, draft: draft)
        }
    }

    /// A signer that finalizes (Coldcard) answers with the transaction itself. Its scriptSigs
    /// and witnesses go into the app's own PSBT as final fields, and from there it is the
    /// PSBT path: the interpreter runs over every input against the app's UTXOs.
    public static func verify(transaction: Data, draft: Data) throws(Problem) -> Ready {
        let answer: Transaction, own: Psbt
        do {
            own = try Psbt(psbtBase64: draft.base64EncodedString())
        } catch {
            throw .notAPSBT
        }
        do {
            answer = try Transaction(transactionBytes: transaction)
        } catch {
            throw .notAPSBT
        }
        let expected = Skeleton(own.extractTxUncheckedFeeRate())
        guard Skeleton(answer) == expected else { throw .differentTransaction }
        let inputs = answer.input()
        let finished: Psbt
        do {
            let bytes = try PSBTFinals.insert(into: draft, scriptSigs: inputs.map { $0.scriptSig.toBytes() },
                                              witnesses: inputs.map(\.witness))
            finished = try Psbt(psbtBase64: bytes.base64EncodedString())
        } catch {
            throw .rejected("could not take the signatures: \(error)")
        }
        let tx: Transaction
        do {
            tx = try PSBTFinalizer.finalizeAndVerify(finished)
        } catch {
            throw .rejected("\(error)")
        }
        // What verified must be what the signer sent, byte for byte.
        guard Skeleton(tx) == expected, tx.serialize() == answer.serialize() else { throw .differentTransaction }
        let types = hashTypes(of: tx)
        guard !types.isEmpty, types.allSatisfy({ $0 == unified }) else { throw .notReplayProtected(hashTypes: types) }
        return Ready(transaction: tx, txid: tx.computeTxid().description)
    }

    public static func verify(signed: Data, draft: Data) throws(Problem) -> Ready {
        let answer: Psbt, own: Psbt
        do {
            answer = try Psbt(psbtBase64: signed.base64EncodedString())
            own = try Psbt(psbtBase64: draft.base64EncodedString())
        } catch {
            throw .notAPSBT
        }
        // Compared here rather than left to combine(): what is signed must be exactly
        // what the user reviewed.
        let expected = Skeleton(own.extractTxUncheckedFeeRate())
        guard Skeleton(answer.extractTxUncheckedFeeRate()) == expected else { throw .differentTransaction }
        let combined: Psbt
        do {
            combined = try own.combine(other: answer)
        } catch {
            throw .rejected("could not combine: \(error)")
        }
        let tx: Transaction
        do {
            tx = try PSBTFinalizer.finalizeAndVerify(combined)
        } catch {
            throw .rejected("\(error)")
        }
        guard Skeleton(tx) == expected else { throw .differentTransaction }
        let types = hashTypes(of: tx)
        guard !types.isEmpty, types.allSatisfy({ $0 == unified }) else { throw .notReplayProtected(hashTypes: types) }
        return Ready(transaction: tx, txid: tx.computeTxid().description)
    }

    /// The hash type byte of each input's signature in a final transaction, read from what
    /// will be broadcast: the first witness item, or the signature in a P2PKH scriptSig. A 64
    /// byte taproot signature is SIGHASH_DEFAULT, 0x00, and cannot carry the opt-in bit.
    /// nil when no signature can be found.
    public static func hashTypes(of tx: Transaction) -> [UInt8?] {
        tx.input().map { input in
            if let sig = input.witness.first {
                if sig.count == 64 { return 0x00 }
                return sig.last
            }
            // Only P2PKH's own form, a signature push then a key push and nothing else: a looser
            // read could take the byte from a push in front of the signature that was checked.
            let script = Array(input.scriptSig.toBytes())
            guard let sigLength = script.first.map(Int.init), (9...73).contains(sigLength),
                  script.count > sigLength + 1 else { return nil }
            let keyLength = Int(script[sigLength + 1])
            guard keyLength == 33 || keyLength == 65, script.count == sigLength + 2 + keyLength else { return nil }
            return script[sigLength]
        }
    }

    /// Everything a signature commits to apart from the signatures themselves.
    private struct Skeleton: Equatable {
        let version: Int32
        let lockTime: UInt32
        let inputs: [String]
        let outputs: [String]

        init(_ tx: Transaction) {
            version = tx.version()
            lockTime = tx.lockTime()
            inputs = tx.input().map { "\($0.previousOutput.txid):\($0.previousOutput.vout):\($0.sequence)" }
            outputs = tx.output().map { "\($0.value.toSat()):\($0.scriptPubkey.toBytes().base64EncodedString())" }
        }
    }
}
