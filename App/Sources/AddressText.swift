import SwiftUI
import UIKit

/// An address shown in full, wrapping between characters. SwiftUI's Text hyphenates a long
/// address, showing a "-" that is not part of it, and has no setting against that.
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
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.hyphenationFactor = 0
        paragraph.alignment = alignment
        let size = UIFont.preferredFont(forTextStyle: style).pointSize
        label.attributedText = NSAttributedString(string: address, attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: color, .paragraphStyle: paragraph,
        ])
        label.accessibilityLabel = address
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: height)
    }
}
