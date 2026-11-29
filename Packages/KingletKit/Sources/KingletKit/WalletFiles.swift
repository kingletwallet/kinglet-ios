import Foundation

/// The user's notes as a BIP-329 label file, one JSON object per line (db-52). Kinglet keeps
/// `tx` and `output` labels. The other types have no place here and are passed over.
public enum NoteFile {
    /// Far above any wallet's notes. A larger file is not read at all.
    public static let maximumSize = 5_000_000

    private struct Label: Codable {
        let type: String
        let ref: String
        var label: String?
    }

    public static func text(_ notes: WalletNotes) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let labels = notes.transactions.sorted { $0.key < $1.key }.map { Label(type: "tx", ref: $0.key, label: $0.value) }
            + notes.coins.sorted { $0.key < $1.key }.map { Label(type: "output", ref: $0.key, label: $0.value) }
        return labels.compactMap { (try? encoder.encode($0)).map { String(decoding: $0, as: UTF8.self) + "\n" } }.joined()
    }

    /// The notes in a file, nil if no line of it is a label. A line that is not one is
    /// skipped, and of two labels on the same transaction or coin the first counts.
    public static func notes(in data: Data) -> WalletNotes? {
        guard data.count <= maximumSize, let text = String(data: data, encoding: .utf8) else { return nil }
        let decoder = JSONDecoder()
        var notes = WalletNotes()
        var isLabelFile = false
        for line in text.split(whereSeparator: \.isNewline) {
            let json = line.hasPrefix("\u{FEFF}") ? line.dropFirst() : line
            guard let label = try? decoder.decode(Label.self, from: Data(json.utf8)) else { continue }
            isLabelFile = true
            guard let note = label.label.flatMap(UserNote.normalized) else { continue }
            switch label.type {
            case "tx":
                if let txid = txid(label.ref), notes.transactions[txid] == nil { notes.transactions[txid] = note }
            case "output":
                if let outpoint = outpoint(label.ref), notes.coins[outpoint] == nil { notes.coins[outpoint] = note }
            default: break
            }
        }
        return isLabelFile ? notes : nil
    }

    private static func txid(_ ref: String) -> String? {
        ref.wholeMatch(of: /[0-9a-fA-F]{64}/) == nil ? nil : ref.lowercased()
    }

    private static func outpoint(_ ref: String) -> String? {
        let parts = ref.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let txid = txid(String(parts[0])),
              parts[1].wholeMatch(of: /[0-9]+/) != nil, let vout = UInt32(parts[1]) else { return nil }
        return "\(txid):\(vout)"
    }
}

/// What importing a note file came to.
public enum NotesImport: Equatable, Sendable {
    case added(Int)
    case notANotesFile
    /// Before the first sync there is nothing to tell the wallet's transactions by.
    case notSynced
}

/// The history as CSV for a spreadsheet (db-52). XBT with a decimal point, whatever unit the
/// app shows, and sats beside it: a spreadsheet set to a decimal comma reads XBT as text, and
/// can only add up the whole numbers (Numbers, 31 Oct).
public enum HistoryFile {
    static let header = "Date,Type,Amount XBT,Fee XBT,Amount sat,Fee sat,Block,Transaction ID,Note"

    /// Starts with a byte order mark: without one Excel reads å, ä and ö wrongly.
    public static func text(_ history: [HistoryEntry], notes: WalletNotes, timeZone: TimeZone = .current) -> String {
        let rows = history.map { row($0, note: notes.transactions[$0.txid], timeZone: timeZone) }
        return "\u{FEFF}" + ([header] + rows).joined(separator: "\n") + "\n"
    }

    private static func row(_ entry: HistoryEntry, note: String?, timeZone: TimeZone) -> String {
        let type: String, amount: UInt64
        var sign = ""
        var fee = entry.fee
        if entry.toSelf {
            type = "To yourself"
            amount = 0
            fee = fee ?? entry.sent - min(entry.sent, entry.received)
        } else if entry.received >= entry.sent {
            type = "Received"
            amount = entry.received - entry.sent
            fee = nil
        } else {
            // What left the wallet, and of that what was the fee.
            let out = entry.sent - entry.received
            type = "Sent"
            amount = out - min(fee ?? 0, out)
            sign = amount > 0 ? "-" : ""
        }
        return [date(entry.time, timeZone: timeZone), type, sign + xbt(amount), fee.map(xbt) ?? "",
                sign + String(amount), fee.map { String($0) } ?? "", entry.confirmationHeight.map(String.init) ?? "", entry.txid, cell(note ?? "")].joined(separator: ",")
    }

    private static func xbt(_ sats: UInt64) -> String {
        let fraction = String(sats % 100_000_000)
        return "\(sats / 100_000_000)." + String(repeating: "0", count: 8 - fraction.count) + fraction
    }

    /// Local time, as a spreadsheet reads a date.
    private static func date(_ time: Date?, timeZone: TimeZone) -> String {
        guard let time else { return "" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: time)
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// A note can come from an imported file: one starting like a formula must not run as one
    /// when the spreadsheet opens.
    private static func cell(_ text: String) -> String {
        let safe = text.first.map { "=+-@\t".contains($0) } == true ? "'" + text : text
        guard safe.contains(where: { ",\"".contains($0) || $0.isNewline }) else { return safe }
        return "\"" + safe.replacing("\"", with: "\"\"") + "\""
    }
}
