import KingletKit
import SwiftUI

/// An amount as the user chose to see it (Settings › Display, db-35): the number in
/// monospace like addresses and fingerprints, and bright, the unit faint, so the number reads
/// as the signer shows it. One Text, so a smaller size fits both parts alike.
struct AmountText: View {
    let sats: UInt64
    /// "+" or "−", kept with the number.
    var sign = ""
    var color: Color = .primary
    /// Off in list rows: the unit is the same everywhere and the row needs the room (db-35).
    var showsUnit = true
    @AppStorage(AmountUnit.key) private var unit = AmountUnit.xbt.rawValue

    var body: some View {
        let parts = XBTAmount.string(sats, in: AmountUnit(rawValue: unit) ?? .xbt).split(separator: " ", maxSplits: 1)
        // The space before the unit is monospace too, as wide as those between the groups.
        if showsUnit {
            let number = Text(verbatim: sign + parts[0] + " ").monospaced().foregroundStyle(color)
            let unitText = Text(verbatim: parts.count > 1 ? String(parts[1]) : "").foregroundStyle(.secondaryText)
            Text("\(number)\(unitText)", comment: "An amount: the number with a space, then its unit (XBT or sats)")
                .lineLimit(1)
        } else {
            Text(verbatim: sign + parts[0]).monospaced().foregroundStyle(color).lineLimit(1)
        }
    }
}

/// A row's date: without the year when it is this year, as in Mail, so the amount beside it
/// keeps its room.
struct RowDate: View {
    let date: Date

    var body: some View {
        // Never wrapped: a large amount beside it shrinks instead (rowAmount).
        if Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) {
            Text(date, format: .dateTime.day().month()).fixedSize()
        } else {
            Text(date, format: .dateTime.day().month().year()).fixedSize()
        }
    }
}

extension View {
    /// An amount on the right of a list row: never cut or wrapped, and first to get the room.
    /// When even that is too little (a very large amount with a large text size), it shrinks
    /// rather than squeeze the date beside it.
    func rowAmount() -> some View {
        lineLimit(1).minimumScaleFactor(0.5).layoutPriority(1)
    }
}
