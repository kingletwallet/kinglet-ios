import Foundation

/// The user's own words about a coin or a transaction (db-18). Only the user writes one,
/// except on a cancel, which says what it cancelled (db-40). What the app knows from the
/// chain (Received, Change, Mining reward) is shown apart from it.
public enum UserNote {
    /// Long enough for "Pool payouts October" or an exchange's name, short enough for one
    /// line in a list.
    public static let maximumLength = 80

    /// The note as stored: one line, trimmed, at most `maximumLength` characters. Nil when
    /// nothing is left, which removes the note.
    public static func normalized(_ text: String) -> String? {
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return String(line.prefix(maximumLength)).trimmingCharacters(in: .whitespaces)
    }
}

/// All the user's notes in a wallet. A coin's note is about the coin ("Exchange"), a
/// transaction's about the payment ("Rent"), as BIP-329 keeps output and tx labels apart.
public struct WalletNotes: Codable, Equatable, Sendable {
    /// By "txid:vout".
    public var coins: [String: String] = [:]
    /// By txid.
    public var transactions: [String: String] = [:]

    public init(coins: [String: String] = [:], transactions: [String: String] = [:]) {
        self.coins = coins
        self.transactions = transactions
    }

    public var isEmpty: Bool { coins.isEmpty && transactions.isEmpty }
}
