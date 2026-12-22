import Testing
@testable import KingletKit

struct ConnectionProblemTests {
    // Strings observed on device (blake-bdk/pin-tls/device-run.log and earlier sync runs).
    @Test func certificateErrors() {
        #expect(ConnectionProblem.classify(message: #"IoError(errorMessage: "invalid peer certificate: UnknownIssuer")"#) == .untrustedCertificate)
        #expect(ConnectionProblem.classify(message: #"IoError(errorMessage: "invalid peer certificate: BadSignature")"#) == .untrustedCertificate)
        let name = #"IoError(errorMessage: "invalid peer certificate: certificate not valid for name \"192.168.1.11\"; certificate is only valid for IpAddress(192.168.1.10)")"#
        guard case .certificateNameMismatch = ConnectionProblem.classify(message: name) else {
            Issue.record("name mismatch must not be reported as an untrusted CA")
            return
        }
    }

    @Test(arguments: ["IoError(errorMessage: \"Connection refused (os error 61)\")",
                      "IoError(errorMessage: \"Operation timed out (os error 60)\")",
                      "IoError(errorMessage: \"Network is down (os error 50)\")",
                      #"AllAttemptsErrored(errorMessage: "")"#,
                      #"AllAttemptsErrored(errorMessage: "Connection reset by peer (os error 54)")"#])
    func unreachable(message: String) {
        guard case .unreachable = ConnectionProblem.classify(message: message) else {
            Issue.record("\(message) must be unreachable")
            return
        }
    }

    /// One address of the host unreachable and another that answered but refused TLS: the
    /// server was reached, so "not reachable" would send the user looking in the wrong place.
    @Test(arguments: [#"AllAttemptsErrored(errorMessage: "I/O error: Network is unreachable (os error 51); I/O error: received fatal alert: UnrecognizedName")"#,
                      #"AllAttemptsErrored(errorMessage: "I/O error: Connection refused (os error 61); I/O error: received corrupt message of type InvalidContentType")"#])
    func aRefusedHandshakeIsNotUnreachable(message: String) {
        if case .unreachable = ConnectionProblem.classify(message: message) {
            Issue.record("\(message) reached a server and must not be unreachable")
        }
    }

    // Seen on device over Tor (Orbot), 14 Oct 2026: a read hit the 10 s socket timeout.
    @Test(arguments: [#"IoError(errorMessage: "Resource temporarily unavailable (os error 35)")"#,
                      #"SharedIoError(errorMessage: "Resource temporarily unavailable (os error 35)")"#,
                      #"AllAttemptsErrored(errorMessage: "I/O error: Resource temporarily unavailable (os error 35)")"#])
    func slowServer(message: String) {
        guard case .slowServer = ConnectionProblem.classify(message: message) else {
            Issue.record("\(message) must be slowServer")
            return
        }
    }

    // Seen on device with an outdated Orbot, 14 Oct 2026.
    @Test func onionLookupFailureIsTor() async {
        let lookup = #"IoError(errorMessage: "failed to lookup address information: nodename nor servname provided, or not known")"#
        let onion = "ssl://\(ServerTrustTests.onionHost):50002"
        let problem = await ConnectionCheck.diagnose(ConnectionProblem.classify(message: lookup), url: onion)
        guard case .torUnavailable = problem else {
            Issue.record("an unreachable onion address must point at Orbot, got \(problem)")
            return
        }
    }

    // With Tor running the name resolves, so the server itself is the problem, not Tor.
    @Test func anOnionServerThatDoesNotAnswerIsUnreachable() async {
        let onion = "tcp://\(ServerTrustTests.onionHost):50001"
        // The last as Orbot answered on device with the service gone, 2 Nov 2026.
        for message in [#"IoError(errorMessage: "Connection refused (os error 61)")"#,
                        #"IoError(errorMessage: "connection timed out")"#,
                        #"SharedIoError(errorMessage: "Connection reset by peer (os error 54)")"#] {
            let problem = await ConnectionCheck.diagnose(ConnectionProblem.classify(message: message), url: onion)
            guard case .unreachable = problem else {
                Issue.record("Tor resolved the name; \(message) is the server, got \(problem)")
                continue
            }
        }
    }

    @Test func onionTimeout() {
        #expect(ServerConfig(url: "ssl://abc.onion:50002", caCertificatePEM: "").isOnion)
        #expect(ServerConfig(url: " ssl://ABC.ONION:50002 ", caCertificatePEM: "").timeoutSeconds == 60)
        #expect(!ServerConfig(url: "ssl://murky-sails.local:50002", caCertificatePEM: "").isOnion)
        #expect(ServerConfig(url: "ssl://192.168.1.10:50002", caCertificatePEM: "").timeoutSeconds == 10)
    }

    @Test func validation() {
        let pem = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n"
        #expect(throws: ConnectionProblem.invalidURL) { try ConnectionCheck.validate(.init(url: "tcp://192.168.1.10:50001", caCertificatePEM: pem)) }
        #expect(throws: ConnectionProblem.invalidURL) { try ConnectionCheck.validate(.init(url: "192.168.1.10:50002", caCertificatePEM: pem)) }
        #expect(throws: ConnectionProblem.invalidCertificate) { try ConnectionCheck.validate(.init(url: "ssl://192.168.1.10:50002", caCertificatePEM: "-----BEGIN PRIVATE KEY-----")) }
        #expect(throws: Never.self) { try ConnectionCheck.validate(.init(url: "ssl://192.168.1.10:50002", caCertificatePEM: pem)) }
        #expect(throws: Never.self) { try ConnectionCheck.validate(.init(url: "ssl://murky-sails.local:50002", caCertificatePEM: pem)) }
    }

    @Test func versions() {
        #expect(ConnectionCheck.versionAtLeast("1.6", "1.6"))
        #expect(ConnectionCheck.versionAtLeast("1.10", "1.6"))
        #expect(!ConnectionCheck.versionAtLeast("1.4", "1.6"))
        #expect(!ConnectionCheck.versionAtLeast("1.5.9", "1.6"))
    }
}

struct RetryOverTorTests {
    // 14 Oct 2026, 20:53: a dead circuit; the connect waited 49.6 s and the first call failed.
    @Test func slowFailureIsNotRetried() {
        #expect(!ConnectionProblem.unreachable("could not connect").worthRetrying(onion: true, after: 49.6))
    }

    @Test func fastFailureOverTorIsRetried() {
        #expect(ConnectionProblem.unreachable("could not connect").worthRetrying(onion: true, after: 2))
        #expect(ConnectionProblem.other("reset").worthRetrying(onion: true, after: 2))
    }

    @Test func notOverTorIsNotRetried() {
        #expect(!ConnectionProblem.unreachable("could not connect").worthRetrying(onion: false, after: 2))
    }

    @Test(arguments: [ConnectionProblem.untrustedCertificate, .certificateNameMismatch("x"),
                      .wrongChain("x"), .protocolTooOld("1.4"), .invalidCertificate, .invalidURL])
    func definiteProblemsAreNotRetried(problem: ConnectionProblem) {
        #expect(!problem.worthRetrying(onion: true, after: 2))
    }
}
