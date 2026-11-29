import BlakeUR
import Foundation

/// Collects scanned QR frames of a wallet export until the wallet is known, or says why not.
///
/// Accepted, all single key and mainnet, everything ending in `DescriptorImport.parse`:
/// - SeedSigner "Export Xpub": `ur:crypto-account` (animated, the default), or the text
///   `[fingerprint/path]zpub...` as one static QR or as Specter's `p1of3 ...` parts.
/// - Shrike "Output Descriptor": `ur:crypto-output`, or BBQr of the descriptor text.
/// - Coldcard "Export Wallet" (Sparrow, Generic JSON and the others that share it): JSON with
///   one descriptor per account, as BBQr type J or one plain QR. All its single-key accounts
///   are returned and the caller picks the one in use (`AccountChooser`).
/// - Any descriptor text as one plain QR.
/// The format is read from each code, not assumed. The first frame of a code fixes its
/// format; frames of another format are ignored while it is incomplete. A code that cannot
/// be used sets `problem` and scanning starts over, so the user can simply point the camera
/// at the right code; nothing from a refused code is kept.
public final class WalletQRScanner {
    public enum Problem: Error, Equatable, Sendable {
        case descriptor(DescriptorImport.Problem)
        /// A transaction, a PSBT or anything else that is not a wallet export.
        case notAWallet
        /// An account export holding more than one wallet.
        case severalWallets
        /// The frames do not decode or contradict each other.
        case corruptQR
    }

    public enum State: Equatable {
        case scanning(progress: Double?)
        /// One wallet; done.
        case found(WalletDescriptors)
        /// An export with several accounts, in the order wpkh, sh(wpkh), pkh; done.
        case foundAccounts([WalletDescriptors])
    }

    private enum Mode {
        case ur(URDecoder)
        case bbqr(BBQrJoiner)
        case specter(total: Int, parts: [Int: String])
    }

    public private(set) var state: State = .scanning(progress: nil)
    /// Why the last code was not used. Scanning goes on; cleared when a wallet is found.
    public private(set) var problem: Problem?
    private var mode: Mode?

    public init() {}

    @discardableResult
    public func receive(_ frame: String) -> State {
        guard case .scanning = state else { return state }
        guard frame.utf8.count <= 64 * 1024 else {
            fail(.corruptQR)
            return state
        }
        let frame = frame.trimmingCharacters(in: .whitespacesAndNewlines)
        if frame.lowercased().hasPrefix("ur:") {
            receiveUR(frame)
        } else if BBQrJoiner.looksLike(frame) {
            receiveBBQr(frame)
        } else if let match = frame.wholeMatch(of: /p([1-9][0-9]{0,2})of([1-9][0-9]{0,2}) (.+)/) {
            receiveSpecter(index: Int(match.1)!, total: Int(match.2)!, String(match.3))
        } else if mode == nil {
            finish(text: frame)
        }
        return state
    }

    // MARK: Formats

    private func receiveUR(_ frame: String) {
        let decoder: URDecoder
        switch mode {
        case nil:
            decoder = URDecoder()
            mode = .ur(decoder)
        case .ur(let d)?:
            decoder = d
        default:
            return
        }
        decoder.receivePart(frame)
        if let type = decoder.expectedType, type != UR.cryptoOutputType, type != UR.cryptoAccountType {
            return fail(.notAWallet)
        }
        switch decoder.result {
        case nil:
            state = .scanning(progress: decoder.expectedType == nil ? nil : decoder.estimatedPercentComplete)
        case .failure?:
            fail(.corruptQR)
        case .success(let ur)?:
            do throws(Problem) {
                finish(text: try Self.descriptorText(ur))
            } catch {
                fail(error)
            }
        }
    }

    private func receiveBBQr(_ frame: String) {
        var joiner: BBQrJoiner
        switch mode {
        case nil: joiner = BBQrJoiner()
        case .bbqr(let j)?: joiner = j
        default: return
        }
        do {
            let outcome = try joiner.add(frame)
            mode = .bbqr(joiner)
            switch outcome {
            case .incomplete(let received, let total):
                state = .scanning(progress: Double(received) / Double(total))
            case .complete(let type, let data):
                guard type == "U" || type == "J" else { return fail(.notAWallet) }
                guard let text = String(data: data, encoding: .utf8) else { return fail(.corruptQR) }
                finish(text: text)
            }
        } catch {
            fail(.corruptQR)
        }
    }

    private func receiveSpecter(index: Int, total: Int, _ body: String) {
        var parts: [Int: String]
        switch mode {
        case nil:
            parts = [:]
        case .specter(let t, let p)?:
            guard t == total else { return fail(.corruptQR) }
            parts = p
        default:
            return
        }
        guard index <= total, total <= 100 else { return fail(.corruptQR) }
        if let seen = parts[index], seen != body { return fail(.corruptQR) }
        parts[index] = body
        mode = .specter(total: total, parts: parts)
        if parts.count == total {
            finish(text: (1...total).map { parts[$0]! }.joined())
        } else {
            state = .scanning(progress: Double(parts.count) / Double(total))
        }
    }

    // MARK: Results

    private func finish(text: String) {
        if text.first == "{" {
            do throws(Problem) {
                state = .foundAccounts(try Self.accounts(fromJSON: text))
                problem = nil
            } catch {
                fail(error)
            }
            return
        }
        do throws(DescriptorImport.Problem) {
            state = .found(try DescriptorImport.parse(text))
            problem = nil
        } catch {
            fail(.descriptor(error))
        }
    }

    /// Notes the problem and starts over with the next code.
    private func fail(_ problem: Problem) {
        self.problem = problem
        mode = nil
        state = .scanning(progress: nil)
    }

    /// Coldcard's generic wallet export (shared/export.py `generate_generic_export`): the
    /// single-key accounts bip84, bip49 and bip44, each with a descriptor and the first
    /// receive address Coldcard derived itself. Every descriptor passes `DescriptorImport`,
    /// must carry the export's fingerprint and type, and must give the same first address.
    /// Multisig entries are skipped.
    static func accounts(fromJSON text: String) throws(Problem) -> [WalletDescriptors] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data)
        else { throw .corruptQR }
        guard let json = object as? [String: Any], let xfp = json["xfp"] as? String,
              let chain = json["chain"] as? String
        else { throw .notAWallet }
        guard chain == "BTC" else { throw chain == "XTN" || chain == "XRT" ? .descriptor(.testnet) : .notAWallet }
        guard xfp.wholeMatch(of: /[0-9A-Fa-f]{8}/) != nil else { throw .descriptor(.invalid("bad fingerprint")) }
        var result: [WalletDescriptors] = []
        for (name, type) in [("bip84", DescriptorImport.ScriptType.wpkh), ("bip49", .shWpkh), ("bip44", .pkh)] {
            guard let entry = json[name] else { continue }
            guard let entry = entry as? [String: Any], let desc = entry["desc"] as? String,
                  let first = entry["first"] as? String
            else { throw .descriptor(.invalid("malformed account")) }
            let d: WalletDescriptors
            do throws(DescriptorImport.Problem) {
                d = try DescriptorImport.parse(desc)
            } catch {
                throw .descriptor(error)
            }
            guard d.scriptType == type, d.fingerprint == xfp.lowercased() else {
                throw .descriptor(.invalid("account does not match the export"))
            }
            guard (try? WalletEngine.inMemory(d).receiveAddress(index: 0)) == first else {
                throw .descriptor(.invalid("first address differs from the signer's"))
            }
            result.append(d)
        }
        guard !result.isEmpty else { throw .descriptor(.unsupportedType) }
        return result
    }

    /// The descriptor text for a scanned `crypto-output` or `crypto-account`.
    static func descriptorText(_ ur: UR) throws(Problem) -> String {
        let output: CryptoOutput, accountFingerprint: UInt32?
        do {
            if ur.type == UR.cryptoAccountType {
                let account = try ur.cryptoAccount()
                guard account.outputs.count == 1 else { throw Problem.severalWallets }
                output = account.outputs[0]
                accountFingerprint = account.masterFingerprint
            } else {
                output = try ur.cryptoOutput()
                accountFingerprint = nil
            }
        } catch let problem as Problem {
            throw problem
        } catch {
            throw .corruptQR
        }
        guard case .hd(let key) = output.key else { throw .descriptor(.unsupportedType) }
        let wrap: (String) -> String
        switch output.scriptExpressions {
        case [403]: wrap = { "pkh(\($0))" }
        case [400, 404]: wrap = { "sh(wpkh(\($0)))" }
        case [404]: wrap = { "wpkh(\($0))" }
        case [409]: wrap = { "tr(\($0))" }
        default: throw .descriptor(.unsupportedType)
        }
        if key.isPrivate { throw .descriptor(.containsPrivateKey) }
        guard !key.isMaster, key.coinType ?? 0 == 0 else { throw .descriptor(.invalid("not a bitcoin account key")) }
        guard key.network ?? 0 == 0 else { throw .descriptor(.testnet) }
        // Children other than the usual receive/change branches would derive other addresses.
        guard key.children == nil else { throw .descriptor(.unsupportedType) }
        guard key.keyData.count == 33, [0x02, 0x03].contains(key.keyData.first), key.chainCode?.count == 32,
              let chainCode = key.chainCode
        else { throw .descriptor(.invalid("malformed key")) }
        guard let origin = key.origin, let fingerprint = origin.sourceFingerprint ?? accountFingerprint,
              !origin.components.isEmpty
        else { throw .descriptor(.missingOrigin) }
        if let accountFingerprint, accountFingerprint != fingerprint {
            throw .descriptor(.invalid("account and key fingerprints differ"))
        }
        var path = "", lastChild: UInt32 = 0
        for c in origin.components {
            guard let index = c.index else { throw .descriptor(.invalid("wildcard in origin")) }
            path += "/\(index)\(c.hardened ? "h" : "")"
            lastChild = index | (c.hardened ? 0x8000_0000 : 0)
        }
        guard origin.depth.map({ $0 == UInt64(origin.components.count) }) ?? true, origin.components.count <= 255 else {
            throw .descriptor(.invalid("depth does not match origin"))
        }
        let xpub = ExtendedKey.xpub(depth: UInt8(origin.components.count),
                                    parentFingerprint: key.parentFingerprint ?? 0, childNumber: lastChild,
                                    chainCode: chainCode, publicKey: key.keyData)
        let fp = String(format: "%08x", fingerprint)
        return wrap("[\(fp)\(path)]\(xpub)/<0;1>/*")
    }
}
