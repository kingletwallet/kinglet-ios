import KingletKit
import SwiftUI
import UIKit

/// The amount in `unit`, grouped while it is typed ("10 000", "0,00 000 3", "1 234 567"),
/// as a SwiftUI TextField cannot: its format is applied only when editing ends. The caret
/// keeps its place among the digits when spaces come and go.
struct AmountField: UIViewRepresentable {
    @Binding var text: String
    let unit: AmountUnit

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        // Whole sats have no decimal key to type a wrong one with.
        field.keyboardType = unit == .sats ? .numberPad : .decimalPad
        field.placeholder = unit == .sats ? "0" : "0\(XBTAmount.decimalSeparator)00 000 000"
        // Monospace, as amounts are shown everywhere else.
        field.font = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize,
                                                 weight: .regular)
        field.adjustsFontForContentSizeCategory = true
        field.delegate = context.coordinator
        field.accessibilityLabel = unit == .sats ? String(localized: "Amount in sats") : String(localized: "Amount in XBT")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        let shown = XBTAmount.typing(text, in: unit, decimalSeparator: XBTAmount.decimalSeparator) ?? text
        if field.text != shown { field.text = shown }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AmountField

        init(parent: AmountField) { self.parent = parent }

        func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            let old = field.text ?? ""
            guard let swap = Range(range, in: old) else { return false }
            // The caret's place counted in digits and separators, which grouping does not move.
            var caret = old[..<swap.lowerBound].filter { !$0.isWhitespace }.count + string.count
            var proposed = old.replacingCharacters(in: swap, with: string)
            // Deleting just a group space deletes the digit before it, as the user meant.
            if string.isEmpty, !old[swap].isEmpty, old[swap].allSatisfy(\.isWhitespace), caret > 0 {
                let before = old.index(before: swap.lowerBound)
                proposed = old.replacingCharacters(in: before..<swap.upperBound, with: "")
                caret -= 1
            }
            guard let grouped = XBTAmount.typing(proposed, in: parent.unit, decimalSeparator: XBTAmount.decimalSeparator) else { return false }
            field.text = grouped
            parent.text = grouped
            var offset = 0, seen = 0
            for character in grouped where seen < caret {
                offset += 1
                if !character.isWhitespace { seen += 1 }
            }
            if let position = field.position(from: field.beginningOfDocument, offset: offset) {
                field.selectedTextRange = field.textRange(from: position, to: position)
            }
            return false
        }
    }
}
