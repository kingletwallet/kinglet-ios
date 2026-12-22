import BitcoinDevKit
import Foundation

/// The two public descriptors of a single-key wallet, as BDK prints them
/// (with checksum). They hold an xpub, which reveals the whole wallet's history: treat them
/// as private, never log them.
public struct WalletDescriptors: Equatable, Sendable {
    public let external: String
    public let `internal`: String
    public let scriptType: DescriptorImport.ScriptType
    /// The master key fingerprint from the key origin; the signer finds its key by it. Nil for
    /// a key imported without origin: Kinglet can watch that wallet but not send from it.
    public let fingerprint: String?

    /// Whether a signer could sign what Kinglet builds for this wallet.
    public var canSend: Bool { fingerprint != nil }
}

/// Turns what the user pastes into the wallet's descriptors, or says why not.
///
/// Accepted: one BIP 389 multipath descriptor (`.../<0;1>/*`) or two lines, receive (`/0/*`)
/// then change (`/1/*`), single key, with a key origin, mainnet. Also SeedSigner's xpub
/// export, a key with its origin and no script (`[fingerprint/84h/0h/0h]zpub...`): the type
/// comes from the prefix (ypub, zpub) or the path's purpose (44h, 49h, 84h, 86h).
public enum DescriptorImport {
    public enum ScriptType: String, Sendable, CaseIterable {
        case pkh, shWpkh, wpkh, tr
    }

    public enum Problem: Error, Equatable, Sendable {
        case empty
        /// An xprv or WIF key: the app must never hold one.
        case containsPrivateKey
        /// A zero fingerprint, or a QR export without origin: a signer would not find its key.
        case missingOrigin
        /// Multisig, scripts, or anything but pkh, sh(wpkh), wpkh and tr.
        case unsupportedType
        /// Not a ranged receive/change pair of the same wallet.
        case notAWalletPair
        /// The key's prefix (ypub, zpub) and its path (44h, 49h, 84h, 86h) name different types.
        case scriptTypeMismatch
        /// An xpub whose path does not say which script type it is for.
        case ambiguousScriptType
        /// A testnet key or export.
        case testnet
        /// BDK could not parse it (includes testnet keys).
        case invalid(String)
    }

    public static func parse(_ text: String) throws(Problem) -> WalletDescriptors {
        // Before BDK sees it: BDK refuses some private key descriptors (multipath) with a
        // generic parse error, and the user must be told what they pasted.
        if text.contains(/[a-zA-Z]prv[1-9A-HJ-NP-Za-km-z]{100,}/) { throw .containsPrivateKey }
        var lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if lines.count == 1, let text = try descriptorText(fromKey: lines[0]) { lines = [text] }
        let pair: [Descriptor]
        switch lines.count {
        case 0:
            throw .empty
        case 1:
            let d = try descriptor(lines[0])
            guard d.isMultipath() else { throw .notAWalletPair }
            do {
                pair = try d.toSingleDescriptors()
            } catch {
                throw .invalid("\(error)")
            }
            guard pair.count == 2 else { throw .notAWalletPair }
        case 2:
            pair = [try descriptor(lines[0]), try descriptor(lines[1])]
        default:
            throw .notAWalletPair
        }
        // A WIF key or anything else BDK keeps in its key map.
        if pair.contains(where: { $0.toStringWithSecret() != "\($0)" }) { throw .containsPrivateKey }
        let external = "\(pair[0])", internalDesc = "\(pair[1])"
        let type: ScriptType = switch pair[0].descType() {
        case .pkh: .pkh
        case .shWpkh: .shWpkh
        case .wpkh: .wpkh
        case .tr: .tr
        default: throw .unsupportedType
        }
        guard isBranch(external, 0), isBranch(internalDesc, 1),
              withoutChecksum(external).replacing("/0/*)", with: "/1/*)") == withoutChecksum(internalDesc)
        else { throw .notAWalletPair }
        // No origin at all: watch only. A zero fingerprint is a made-up origin, refused.
        let fingerprint = originFingerprint(in: external)
        guard fingerprint != "00000000" else { throw .missingOrigin }
        return WalletDescriptors(external: external, internal: internalDesc, scriptType: type, fingerprint: fingerprint)
    }

    /// The key origin's fingerprint, in lower case, nil when the descriptor names none.
    /// Hardened steps may be written ' or h.
    static func originFingerprint(in descriptor: String) -> String? {
        descriptor.firstMatch(of: /\[([0-9a-fA-F]{8})(\/[0-9]+['hH]?)*\]/).map { String($0.1).lowercased() }
    }

    /// The multipath descriptor for a key expression `[fingerprint/path]xpub` (or ypub, zpub,
    /// optionally ending in `/<0;1>/*`), nil if `line` is not one. A bare ypub or zpub becomes
    /// a watch-only descriptor; a bare xpub is refused, since it does not name its type.
    static func descriptorText(fromKey line: String) throws(Problem) -> String? {
        let base58 = "[1-9A-HJ-NP-Za-km-z]{100,120}"
        if let bare = try? Regex("^\(base58)$"), line.wholeMatch(of: bare) != nil, let key = ExtendedKey(line) {
            switch key.kind {
            case .privateKey: throw .containsPrivateKey
            case .multisig: throw .unsupportedType
            case .testnet: throw .testnet
            // A bare ypub or zpub names its type, so it can be watched. A bare xpub does not.
            case .singleKey(let type?):
                let keyText = "\(key.xpub ?? line)/<0;1>/*"
                return type == .shWpkh ? "sh(wpkh(\(keyText)))" : "wpkh(\(keyText))"
            case .singleKey(nil): throw .ambiguousScriptType
            }
        }
        guard let match = line.wholeMatch(of: /\[([0-9a-fA-F]{8})((?:\/[0-9]{1,10}[h'H]?)*)\]([1-9A-HJ-NP-Za-km-z]{100,120})(\/<0;1>\/\*)?/)
        else { return nil }
        guard let key = ExtendedKey(String(match.3)) else { throw .invalid("not an extended key") }
        let versionType: ScriptType?
        switch key.kind {
        case .privateKey: throw .containsPrivateKey
        case .multisig: throw .unsupportedType
        case .testnet: throw .testnet
        case .singleKey(let type): versionType = type
        }
        var path: [(index: UInt32, hardened: Bool)] = []
        for step in match.2.split(separator: "/") {
            let hardened = step.last.map { "h'H".contains($0) } ?? false
            guard let index = UInt32(hardened ? step.dropLast() : step), index < 0x8000_0000 else {
                throw .invalid("path index out of range")
            }
            path.append((index, hardened))
        }
        // The key must sit where its origin says: the depth and last child number are in the key.
        let lastChild = path.last.map { $0.index | ($0.hardened ? 0x8000_0000 : 0) } ?? 0
        guard Int(key.depth) == path.count, key.childNumber == lastChild, let xpub = key.xpub else {
            throw .invalid("key does not match its origin")
        }
        let purposeType: ScriptType? = path.first.flatMap { $0.hardened ? purposes[$0.index] : nil }
        if let versionType, let purposeType, versionType != purposeType { throw .scriptTypeMismatch }
        guard let type = versionType ?? purposeType else { throw .ambiguousScriptType }
        let origin = match.1.lowercased() + path.map { "/\($0.index)\($0.hardened ? "h" : "")" }.joined()
        let keyText = "[\(origin)]\(xpub)/<0;1>/*"
        return switch type {
        case .pkh: "pkh(\(keyText))"
        case .shWpkh: "sh(wpkh(\(keyText)))"
        case .wpkh: "wpkh(\(keyText))"
        case .tr: "tr(\(keyText))"
        }
    }

    /// BIP44, 49, 84 and 86 purposes.
    private static let purposes: [UInt32: ScriptType] = [44: .pkh, 49: .shWpkh, 84: .wpkh, 86: .tr]

    /// True when the descriptor's one key derives `/<branch>/*`, i.e. a ranged receive (0) or
    /// change (1) branch.
    private static func isBranch(_ descriptor: String, _ branch: Int) -> Bool {
        let body = withoutChecksum(descriptor)
        return body.ranges(of: "/\(branch)/*)").count == 1 && body.ranges(of: "*").count == 1
    }

    private static func withoutChecksum(_ descriptor: String) -> Substring {
        descriptor.split(separator: "#", maxSplits: 1).first ?? ""
    }

    private static func descriptor(_ text: String) throws(Problem) -> Descriptor {
        do {
            return try Descriptor(descriptor: text, networkKind: .main)
        } catch {
            throw .invalid("\(error)")
        }
    }
}
