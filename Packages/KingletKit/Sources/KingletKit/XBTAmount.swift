import Foundation

/// The unit amounts are shown and typed in (db-35): XBT with eight decimals, or whole sats,
/// whichever the user's signer shows.
public enum AmountUnit: String, CaseIterable, Sendable {
    case xbt, sats

    /// Where the choice is kept (Settings › Display).
    public static let key = "unit"

    /// The user's choice. Read where an amount is shown or typed, never kept elsewhere.
    public static var current: AmountUnit { stored(in: .standard) }

    /// XBT unless sats was chosen, also for a value this version does not know.
    static func stored(in defaults: UserDefaults) -> AmountUnit {
        defaults.string(forKey: key).flatMap(AmountUnit.init) ?? .xbt
    }
}

/// Amounts as the user types and reads them; sats everywhere else.
public enum XBTAmount {
    /// Between groups of three digits: a full space that never wraps. The narrow one
    /// (U+202F) was too tight to see the groups (28 Oct).
    static let groupSeparator = "\u{00A0}"

    /// "0.0123" → 1_230_000. Nil for zero or anything but a plain decimal with at most
    /// 8 integer digits and 8 decimals. "," is accepted as the decimal separator, the integer
    /// part may be left out (",000003"), and spaces between digit groups are ignored, so an
    /// amount copied as Kinglet shows it reads back.
    public static func parse(_ text: String) -> UInt64? {
        let t = text.filter { !$0.isWhitespace }.replacing(",", with: ".")
        // Digits only, no floating point: a Double cannot hold every 8 decimal amount.
        guard t.contains(where: \.isNumber),
              let match = t.wholeMatch(of: /([0-9]{0,8})(?:\.([0-9]{0,8}))?/) else { return nil }
        let whole = UInt64(match.1) ?? 0
        let fraction = UInt64(String(match.2 ?? "").padding(toLength: 8, withPad: "0", startingAt: 0))!
        let sats = whole * 100_000_000 + fraction
        return sats > 0 ? sats : nil
    }

    /// The phone's decimal separator ("," in Sweden). Groups are always split by a space,
    /// never by the region's grouping separator: "0.00,001,172" would read wrong.
    public static var decimalSeparator: String { Locale.current.decimalSeparator ?? "." }

    /// Sats as XBT with all eight decimals, grouped in threes from the right so the last six
    /// digits read as sats: "0,03 957 733 XBT" in Sweden. Zero as a plain "0 XBT", which
    /// reads at a glance where eight zeros do not.
    public static func format(_ sats: UInt64, decimalSeparator: String = decimalSeparator) -> String {
        guard sats > 0 else { return "0 XBT" }
        let fraction = String(sats % 100_000_000)
        let padded = String(repeating: "0", count: 8 - fraction.count) + fraction
        return "\(group(String(sats / 100_000_000)))\(decimalSeparator)\(group(padded)) XBT"
    }

    /// "1 172 sats", the way SeedSigner counts.
    public static func formatSats(_ sats: UInt64) -> String {
        "\(group(String(sats))) \(sats == 1 ? "sat" : "sats")"
    }

    /// The amount in the unit the user chose: "0,01 234 567 XBT" or "1 234 567 sats". The
    /// number and the unit are split by a plain space; the number's groups never are.
    public static func string(_ sats: UInt64, in unit: AmountUnit = .current) -> String {
        switch unit {
        case .xbt: format(sats)
        case .sats: formatSats(sats)
        }
    }

    /// The amount field's text in `unit`. Nil for zero and for anything that is not an
    /// amount in that unit: sats take digits only, so "0,5" is never read as 5 sats.
    public static func parse(_ text: String, in unit: AmountUnit) -> UInt64? {
        switch unit {
        case .xbt: return parse(text)
        case .sats:
            let digits = text.filter { !$0.isWhitespace }
            // 16 digits: as much as XBT's 8 whole digits and 8 decimals.
            guard (1...16).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let sats = UInt64(digits), sats > 0 else { return nil }
            return sats
        }
    }

    /// Sats as the amount field shows them when typed in `unit`.
    public static func fieldText(_ sats: UInt64, in unit: AmountUnit, decimalSeparator: String = decimalSeparator) -> String? {
        switch unit {
        case .xbt:
            let fraction = String(sats % 100_000_000)
            let padded = String(repeating: "0", count: 8 - fraction.count) + fraction
            return typing("\(sats / 100_000_000)\(decimalSeparator)\(padded)", decimalSeparator: decimalSeparator)
        case .sats: return typing(String(sats), in: .sats)
        }
    }

    /// As `typing(_:decimalSeparator:)`, in `unit`. Sats are whole: only digits, at most 16,
    /// and no leading zero, grouped in threes ("1 234 567").
    public static func typing(_ text: String, in unit: AmountUnit, decimalSeparator: String? = nil) -> String? {
        switch unit {
        case .xbt: return typing(text, decimalSeparator: decimalSeparator)
        case .sats:
            let digits = text.filter { !$0.isWhitespace }
            guard digits.count <= 16, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                  !(digits.count > 1 && digits.hasPrefix("0")) else { return nil }
            return group(digits)
        }
    }

    /// The amount field's text as it is typed, grouped: "0,00 000 3" for 0,000003. The
    /// separator becomes `decimalSeparator` when given, else stays as typed. Nil when the
    /// keystroke cannot lead to an amount: anything but digits and one separator, or more
    /// than 8 digits on either side.
    public static func typing(_ text: String, decimalSeparator: String? = nil) -> String? {
        let raw = text.filter { !$0.isWhitespace }
        guard raw.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "," || $0 == ".") }) else { return nil }
        let parts = raw.split(separator: /[,.]/, maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count <= 2, parts[0].count <= 8 else { return nil }
        guard parts.count == 2 else { return group(String(parts[0])) }
        let fraction = parts[1]
        guard fraction.count <= 8 else { return nil }
        let separator = decimalSeparator ?? String(raw[raw.firstIndex(where: { $0 == "," || $0 == "." })!])
        // 2 + 3 + 3 from the separator: the groups a full eight decimals get from the right.
        var groups: [Substring] = []
        var start = fraction.startIndex
        for size in [2, 3, 3] where start < fraction.endIndex {
            let end = fraction.index(start, offsetBy: size, limitedBy: fraction.endIndex) ?? fraction.endIndex
            groups.append(fraction[start..<end])
            start = end
        }
        return "\(group(String(parts[0])))\(separator)\(groups.joined(separator: groupSeparator))"
    }

    /// Digits in groups of three from the right.
    private static func group(_ digits: String) -> String {
        var groups: [Substring] = []
        var end = digits.endIndex
        while end > digits.startIndex {
            let start = digits.index(end, offsetBy: -3, limitedBy: digits.startIndex) ?? digits.startIndex
            groups.insert(digits[start..<end], at: 0)
            end = start
        }
        return groups.joined(separator: groupSeparator)
    }
}
