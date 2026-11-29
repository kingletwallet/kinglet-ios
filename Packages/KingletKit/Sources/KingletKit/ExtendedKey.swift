import CryptoKit
import Foundation

/// A serialized BIP32 public key (78 bytes in Base58Check), with SLIP-132 prefixes
/// (ypub, zpub, ...) mapped to what they say about the script type. BDK's descriptors only
/// take xpub, so every accepted key is re-encoded with the xpub version.
struct ExtendedKey: Equatable {
    enum Kind: Equatable {
        /// Single-key mainnet public key; `scriptType` is nil for xpub, which says nothing.
        case singleKey(scriptType: DescriptorImport.ScriptType?)
        case multisig
        case testnet
        case privateKey
    }

    let kind: Kind
    let depth: UInt8
    let childNumber: UInt32
    /// The serialization with the xpub version, for a single-key key; otherwise nil.
    let xpub: String?

    static let versions: [UInt32: Kind] = [
        0x0488_B21E: .singleKey(scriptType: nil),     // xpub
        0x049D_7CB2: .singleKey(scriptType: .shWpkh), // ypub
        0x04B2_4746: .singleKey(scriptType: .wpkh),   // zpub
        0x0295_B43F: .multisig, 0x02AA_7ED3: .multisig,                    // Ypub, Zpub
        0x0435_87CF: .testnet, 0x044A_5262: .testnet, 0x045F_1CF6: .testnet, // tpub, upub, vpub
        0x0242_89EF: .testnet, 0x0257_5483: .testnet,                      // Upub, Vpub
        0x0488_ADE4: .privateKey, 0x049D_7878: .privateKey, 0x04B2_430C: .privateKey, // xprv, yprv, zprv
        0x0295_B005: .privateKey, 0x02AA_7A99: .privateKey,                // Yprv, Zprv
        0x0435_8394: .privateKey, 0x044A_4E28: .privateKey, 0x045F_18BC: .privateKey, // tprv, uprv, vprv
        0x0242_85B5: .privateKey, 0x0257_5048: .privateKey,                // Uprv, Vprv
    ]

    /// nil unless `text` is valid Base58Check of 78 bytes with a known version.
    init?(_ text: String) {
        guard let raw = Base58.decodeCheck(text), raw.count == 78 else { return nil }
        let version = raw.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard let kind = Self.versions[version] else { return nil }
        self.kind = kind
        depth = raw[raw.startIndex + 4]
        childNumber = raw.dropFirst(9).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        if case .singleKey = kind {
            // A public key starts with 02 or 03 (33 byte SEC); anything else is not a public key.
            guard [0x02, 0x03].contains(raw[raw.startIndex + 45]) else { return nil }
            xpub = Base58.encodeCheck(Data([0x04, 0x88, 0xB2, 0x1E]) + raw.dropFirst(4))
        } else {
            xpub = nil
        }
    }

    /// Builds an xpub from the parts a crypto-hdkey carries.
    static func xpub(depth: UInt8, parentFingerprint: UInt32, childNumber: UInt32,
                     chainCode: Data, publicKey: Data) -> String {
        var raw = Data([0x04, 0x88, 0xB2, 0x1E, depth])
        raw += withUnsafeBytes(of: parentFingerprint.bigEndian) { Data($0) }
        raw += withUnsafeBytes(of: childNumber.bigEndian) { Data($0) }
        return Base58.encodeCheck(raw + chainCode + publicKey)
    }
}

enum Base58 {
    static let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".utf8)

    /// The payload without its 4 byte checksum, or nil when a character, the checksum or the
    /// length is wrong. Input is limited to 200 characters (an extended key is 111).
    static func decodeCheck(_ text: String) -> Data? {
        let chars = Array(text.utf8)
        guard (5...200).contains(chars.count) else { return nil }
        var bytes: [UInt8] = []  // little-endian base-256 accumulator
        for c in chars {
            guard let digit = alphabet.firstIndex(of: c) else { return nil }
            var carry = digit
            for i in bytes.indices {
                carry += Int(bytes[i]) * 58
                bytes[i] = UInt8(carry & 0xff)
                carry >>= 8
            }
            while carry > 0 {
                bytes.append(UInt8(carry & 0xff))
                carry >>= 8
            }
        }
        let zeros = chars.prefix { $0 == alphabet[0] }.count
        let full = Data(repeating: 0, count: zeros) + Data(bytes.reversed())
        guard full.count >= 4 else { return nil }
        let payload = full.dropLast(4)
        guard Data(checksum(payload)) == full.suffix(4) else { return nil }
        return Data(payload)
    }

    static func encodeCheck(_ payload: Data) -> String {
        let full = [UInt8](payload) + checksum(payload)
        var digits: [Int] = []  // little-endian base-58
        for byte in full {
            var carry = Int(byte)
            for i in digits.indices {
                carry += digits[i] << 8
                digits[i] = carry % 58
                carry /= 58
            }
            while carry > 0 {
                digits.append(carry % 58)
                carry /= 58
            }
        }
        let zeros = full.prefix { $0 == 0 }.count
        return String(decoding: Array(repeating: alphabet[0], count: zeros) + digits.reversed().map { alphabet[$0] },
                      as: UTF8.self)
    }

    private static func checksum<D: DataProtocol>(_ payload: D) -> [UInt8] {
        Array(SHA256.hash(data: Data(SHA256.hash(data: Data(payload)))).prefix(4))
    }
}
