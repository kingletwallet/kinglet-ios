import Testing
@testable import KingletKit

struct ScannedServerTests {
    static let onion = String(repeating: "a", count: 55) + "d.onion"

    /// What StartOS shows for Fulcrum (TLS on the LAN and over Tor), and a plain onion server.
    @Test func startOSAddresses() {
        #expect(ScannedServer.url(from: "ssl://my-node.local:50002") == "ssl://my-node.local:50002")
        #expect(ScannedServer.url(from: "ssl://192.168.1.10:50002") == "ssl://192.168.1.10:50002")
        #expect(ScannedServer.url(from: "tcp://\(Self.onion):50001") == "tcp://\(Self.onion):50001")
        #expect(ScannedServer.url(from: "ssl://\(Self.onion):50002") == "ssl://\(Self.onion):50002")
    }

    /// Whitespace, a trailing slash and upper case come from other apps' codes.
    @Test func tidiedUp() {
        #expect(ScannedServer.url(from: " ssl://my-node.local:50002/\n") == "ssl://my-node.local:50002")
        #expect(ScannedServer.url(from: "SSL://My-Node.LOCAL:50002") == "ssl://my-node.local:50002")
        #expect(ScannedServer.url(from: "TCP://\(Self.onion.uppercased()):50001") == "tcp://\(Self.onion):50001")
    }

    /// Without a scheme: TLS, except an onion host on 50001, Electrum's plain TCP port.
    /// StartOS serves its onion address over TLS on 50002, so plain TCP there would fail.
    @Test func bareHostAndPort() {
        #expect(ScannedServer.url(from: "electrum.example:50002") == "ssl://electrum.example:50002")
        #expect(ScannedServer.url(from: "\(Self.onion):50001") == "tcp://\(Self.onion):50001")
        #expect(ScannedServer.url(from: "\(Self.onion):50002") == "ssl://\(Self.onion):50002")
        #expect(ScannedServer.url(from: "\(Self.onion):60002") == "ssl://\(Self.onion):60002")
    }

    @Test(arguments: [
        "",
        "my-node.local",                                  // no port
        "ssl://my-node.local",                            // no port
        "ssl://my-node.local:0",
        "ssl://my-node.local:65536",
        "tcp://192.168.1.10:50001",                       // plain TCP only to an onion service
        "tcp://abc.onion:50001",                          // not a v3 onion address
        "https://my-node.local:50002",
        "ssl://user@my-node.local:50002",
        "ssl://my-node.local:50002/path",
        "ssl://[::1]:50002",
        "bc1qc6ccyhv8lcgggfqp6vwr3jfrwyj5a4wd33dwka",    // a wallet address
        "UR:CRYPTO-OUTPUT/ABC",
        "ssl://" + String(repeating: "a", count: 300) + ":50002",
    ])
    func refused(code: String) {
        #expect(ScannedServer.url(from: code) == nil)
    }

    /// Whatever it returns passes the same static check as a typed address.
    @Test func resultPassesValidation() throws {
        for code in ["ssl://my-node.local:50002", "electrum.example:50002"] {
            let url = try #require(ScannedServer.url(from: code))
            try ConnectionCheck.validate(ServerConfig(url: url, trust: .publicCertificate))
        }
        let onion = try #require(ScannedServer.url(from: "\(Self.onion):50001"))
        try ConnectionCheck.validate(ServerConfig(url: onion, trust: .onion))
    }
}
