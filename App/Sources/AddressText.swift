import SwiftUI
import UIKit

/// Text that wraps between characters and never hyphenates. SwiftUI's Text and TextField
/// hyphenate a long address or descriptor, showing a "-" that is not part of it, and have no
/// setting against that.
private func wrappingAttributes(_ style: UIFont.TextStyle, color: UIColor,
                                alignment: NSTextAlignment = .natural) -> [NSAttributedString.Key: Any] {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byCharWrapping
    paragraph.hyphenationFactor = 0
    paragraph.alignment = alignment
    let size = UIFont.preferredFont(forTextStyle: style).pointSize
    return [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: color, .paragraphStyle: paragraph]
}

/// An address shown in full, wrapping between characters.
struct AddressText: UIViewRepresentable {
    let address: String
    var style: UIFont.TextStyle = .callout
    var alignment: NSTextAlignment = .natural
    var color: UIColor = .label

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.attributedText = NSAttributedString(
            string: address, attributes: wrappingAttributes(style, color: color, alignment: alignment))
        label.accessibilityLabel = address
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: height)
    }
}

/// An address shown in full that can be selected and copied, for the first address the user
/// compares with the signer.
struct SelectableAddressText: UIViewRepresentable {
    let address: String
    var style: UIFont.TextStyle = .callout
    var color: UIColor = .label

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        view.attributedText = NSAttributedString(string: address, attributes: wrappingAttributes(style, color: color))
        view.accessibilityLabel = address
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: height)
    }
}

/// A text field for an address or a descriptor that wraps between characters.
/// With `multiline`, Return starts a new line (a descriptor pair is two lines); otherwise
/// Return closes the keyboard.
struct WrappingTextField: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String = ""
    var style: UIFont.TextStyle = .body
    var multiline = false
    var minHeight: CGFloat = 0
    let accessibilityLabel: LocalizedStringResource

    private var attributes: [NSAttributedString.Key: Any] { wrappingAttributes(style, color: .label) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartDashesType = .no
        view.smartQuotesType = .no
        view.smartInsertDeleteType = .no
        view.keyboardType = .asciiCapable
        view.typingAttributes = attributes
        view.delegate = context.coordinator
        view.accessibilityLabel = String(localized: accessibilityLabel)
        context.coordinator.placeholder.text = placeholder
        context.coordinator.placeholder.font = attributes[.font] as? UIFont
        context.coordinator.placeholder.textColor = .placeholderText
        context.coordinator.placeholder.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(context.coordinator.placeholder)
        NSLayoutConstraint.activate([
            context.coordinator.placeholder.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            context.coordinator.placeholder.topAnchor.constraint(equalTo: view.topAnchor),
        ])
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text { view.attributedText = NSAttributedString(string: text, attributes: attributes) }
        context.coordinator.placeholder.isHidden = !text.isEmpty
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: max(height, minHeight, UIFont.preferredFont(forTextStyle: style).lineHeight))
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: WrappingTextField
        let placeholder = UILabel()

        init(parent: WrappingTextField) { self.parent = parent }

        func textViewDidChange(_ view: UITextView) {
            parent.text = view.text
            placeholder.isHidden = !view.text.isEmpty
        }

        /// Without `multiline`, Return closes the keyboard; an address has no line breaks.
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n", !parent.multiline else { return true }
            view.resignFirstResponder()
            return false
        }
    }
}

/// A transaction ID with a copy icon. A tap anywhere on it copies, as Copy on Receive does;
/// touch and hold shows the system's Copy menu.
struct TransactionIDCopy: View {
    let txid: String
    /// In a box of its own, as on Sent, rather than a list row: the whole box copies.
    var boxed = false
    @State private var copied = false

    var body: some View {
        Button(action: copy) {
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Transaction ID")
                    AddressText(address: txid, style: .caption1, color: UIColor(.secondaryText))
                }
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 28)
            }
            .padding(boxed ? 16 : 0)
            .background(boxed ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc", action: copy)
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(copied ? "Transaction ID, copied" : "Copy transaction ID")
        .accessibilityValue(txid)
        .accessibilityAddTraits(.isButton)
    }

    private func copy() {
        UIPasteboard.general.string = txid
        copied = true
    }
}
