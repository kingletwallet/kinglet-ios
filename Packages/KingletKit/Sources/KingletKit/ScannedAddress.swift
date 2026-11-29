import BitcoinDevKit
import Foundation

/// A recipient read from a QR code: a plain address or a BIP21 `bitcoin:` URI.
public struct ScannedAddress: Equatable, Sendable {
    public let address: String
    /// The URI asked for an amount, readable or not.
    public let askedAmount: Bool
    /// That amount in sats, filled in for the user to check (db-53). Nil unless the URI holds
    /// exactly one plain decimal, and no parameter Kinglet is required to understand.
    public let amount: UInt64?

    public init(address: String, askedAmount: Bool, amount: UInt64? = nil) {
        self.address = address
        self.askedAmount = askedAmount
        self.amount = amount
    }

    /// Nil unless the code holds a mainnet address with a valid checksum.
    public init?(_ text: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var query = ""
        if rest.lowercased().hasPrefix("bitcoin:") {
            rest = String(rest.dropFirst("bitcoin:".count))
            if let mark = rest.firstIndex(of: "?") {
                query = String(rest[rest.index(after: mark)...])
                rest = String(rest[..<mark])
            }
        }
        // Bech32 may be all upper case (denser QR codes); base58 is case sensitive.
        if rest.hasPrefix("BC1"), rest == rest.uppercased() { rest = rest.lowercased() }
        guard (try? Address(address: rest, network: .bitcoin)) != nil else { return nil }
        let parameters = query.split(separator: "&").map { $0.lowercased() }
        let amounts = parameters.filter { $0.hasPrefix("amount=") }.map { $0.dropFirst("amount=".count) }
        var amount: UInt64?
        if amounts.count == 1, !parameters.contains(where: { $0.hasPrefix("req-") }),
           amounts[0].wholeMatch(of: /[0-9]{0,8}(\.[0-9]{0,8})?/) != nil {
            amount = XBTAmount.parse(String(amounts[0]))
        }
        self.init(address: rest, askedAmount: !amounts.isEmpty, amount: amount)
    }
}
