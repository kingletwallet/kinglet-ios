import Testing
@testable import KingletKit

/// Keys are published test vectors, never a real wallet: the BIP84 account xpub of
/// "abandon ... about" (fingerprint 73c5da0a) and the BIP32 test vector 1 master xprv.
struct DescriptorImportTests {
    static let origin = "[73c5da0a/84h/0h/0h]"
    static let xpub = "xpub6CatWdiZiodmUeTDp8LT5or8nmbKNcuyvz7WyksVFkKB4RHwCD3XyuvPEbvqAQY3rAPshWcMLoP2fMFMKHPJ4ZeZXYVUhLv1VMrjPC7PW6V"
    static let xprv = "xprv9s21ZrQH143K3QTDL4LXw2F7HEK3wJUD2nW2nRk4stbPy6cq3jPPqjiChkVvvNKmPGJxWUtg6LnF5kejMRNNU3TGtRBeJgk33yuGBxrMPHi"
    static let tpub = "tpubD6NzVbkrYhZ4XgiXtGrdW5XDAPFCL9h7we1vwNCpn8tGbBcgfVYjXyhWo4E1xkh56hjod1RhGjxbaTLV3X4FyWuejifB9jusQ46QzG87VKp"

    @Test func multipathDescriptorGivesBothBranches() throws {
        let d = try DescriptorImport.parse("wpkh(\(Self.origin)\(Self.xpub)/<0;1>/*)")
        #expect(d.external.hasPrefix("wpkh([73c5da0a/84'/0'/0']\(Self.xpub)/0/*)#"))
        #expect(d.internal.hasPrefix("wpkh([73c5da0a/84'/0'/0']\(Self.xpub)/1/*)#"))
        #expect(d.scriptType == .wpkh)
        #expect(d.fingerprint == "73c5da0a")
    }

    @Test func twoLinesGiveReceiveAndChange() throws {
        let text = """
            wpkh(\(Self.origin)\(Self.xpub)/0/*)
            wpkh(\(Self.origin)\(Self.xpub)/1/*)
            """
        let d = try DescriptorImport.parse(text)
        #expect(d == (try DescriptorImport.parse("wpkh(\(Self.origin)\(Self.xpub)/<0;1>/*)")))
    }

    @Test(arguments: [
        ("tr", DescriptorImport.ScriptType.tr),
        ("pkh", .pkh),
    ])
    func singleKeyTypesAreAccepted(wrapper: String, type: DescriptorImport.ScriptType) throws {
        let d = try DescriptorImport.parse("\(wrapper)(\(Self.origin)\(Self.xpub)/<0;1>/*)")
        #expect(d.scriptType == type)
    }

    @Test func nestedSegwitIsAccepted() throws {
        let d = try DescriptorImport.parse("sh(wpkh(\(Self.origin)\(Self.xpub)/<0;1>/*))")
        #expect(d.scriptType == .shWpkh)
    }

    @Test func privateKeyIsRefused() {
        #expect(throws: DescriptorImport.Problem.containsPrivateKey) {
            try DescriptorImport.parse("wpkh([73c5da0a/84h/0h/0h]\(Self.xprv)/<0;1>/*)")
        }
    }

    /// WIF of private key 1 (a published example), as two non-ranged lines.
    @Test func wifKeyIsRefused() {
        let wif = "KwDiBf89QgGbjEhKnhXJuH7LrciVrZi3qYjgd9M7rFU73sVHnoWn"
        #expect(throws: DescriptorImport.Problem.containsPrivateKey) {
            try DescriptorImport.parse("wpkh(\(wif))\nwpkh(\(wif))")
        }
    }

    /// A bare xpub syncs, but a signer cannot find its key in a PSBT without the origin.
    @Test(arguments: [
        "wpkh(\(xpub)/<0;1>/*)",
        "wpkh([00000000/84h/0h/0h]\(xpub)/<0;1>/*)",
    ])
    func missingOriginIsRefused(text: String) {
        #expect(throws: DescriptorImport.Problem.missingOrigin) { try DescriptorImport.parse(text) }
    }

    @Test func testnetKeyIsRefused() {
        #expect(throws: DescriptorImport.Problem.self) {
            try DescriptorImport.parse("wpkh([73c5da0a/84h/1h/0h]\(Self.tpub)/<0;1>/*)")
        }
    }

    @Test func multisigIsRefused() {
        let k = "\(Self.origin)\(Self.xpub)/<0;1>/*"
        #expect(throws: DescriptorImport.Problem.unsupportedType) {
            try DescriptorImport.parse("wsh(sortedmulti(1,\(k),\(k.replacing("84h", with: "48h"))))")
        }
    }

    @Test(arguments: [
        "",
        "not a descriptor",
        "wpkh(\(origin)\(xpub)/0/*)",                               // receive only
        "wpkh(\(origin)\(xpub)/0/*)\nwpkh(\(origin)\(xpub)/0/*)",  // receive twice
        "wpkh(\(origin)\(xpub)/0/*)\ntr(\(origin)\(xpub)/1/*)",    // two different wallets
        "wpkh(\(origin)\(xpub)/0/5)\nwpkh(\(origin)\(xpub)/1/5)",  // single address, not ranged
    ])
    func malformedInputIsRefused(text: String) {
        #expect(throws: DescriptorImport.Problem.self) { try DescriptorImport.parse(text) }
    }
}
