import SwiftUI
import UIKit

/// The website's gradient (kingletwallet.com, --grad) on the app's headings: the Kinglet
/// title, the categories and every large navigation bar title, each word over its own width as on
/// the website (db-d40). Darker in light mode, so the text keeps 3:1 on the light background.
enum HeadingGradient {
    static let stops = ["HeadingOrange", "HeadingGold", "HeadingOlive"] // verbatim

    static var linear: LinearGradient {
        LinearGradient(colors: stops.map { Color($0) }, startPoint: .leading, endPoint: .trailing)
    }

    /// The large titles' typeface, Poppins Black at the large title's 34 points, scaled with
    /// the text size the user has chosen. No kerning: Poppins gets too tight with negative tracking.
    static var largeTitleFont: UIFont {
        let font = UIFont(name: "Poppins-Black", size: 34) ?? .systemFont(ofSize: 34, weight: .bold) // verbatim
        return UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: font)
    }

    /// Lines no taller than the system large title's: Poppins' are about a quarter taller, and
    /// iOS 26.5 then showed a pushed screen with only its small title.
    static var titleLines: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.maximumLineHeight = UIFontMetrics(forTextStyle: .largeTitle).scaledValue(for: 41)
        return style
    }

    /// Navigation bar titles take only a color, so the gradient is a pattern: one point high,
    /// running over `span` points from where the title starts, then its last color.
    static func patternColor(span: CGFloat) -> UIColor {
        UIColor { traits in
            let colors = stops.map { UIColor(named: $0)!.resolvedColor(with: traits).cgColor }
            let image = UIGraphicsImageRenderer(size: CGSize(width: max(span, 1) + 400, height: 1)).image { context in
                let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 0.55, 1])!
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: max(span, 1), y: 0),
                                                     options: .drawsAfterEndLocation)
            }
            return UIColor(patternImage: image)
        }
    }

    /// Before a screen has measured its title: a typical title's width. Large titles only:
    /// a pattern color does not show in the small inline ones (the Receive sheet's title
    /// vanished), which get a view of their own instead.
    /// Only the color: a font set here, in the app's init, left SwiftUI's buttons in the system
    /// blue. Each screen's title gets the typeface with `gradientTitle()`.
    static func applyToNavigationBars() {
        UINavigationBar.appearance().largeTitleTextAttributes = [.foregroundColor: patternColor(span: 150)]
    }
}

extension View {
    /// The gradient over this screen's own navigation title, large and inline, so a short
    /// title gets all of it as a long one does.
    func gradientTitle() -> some View {
        background(GradientTitle().frame(width: 0, height: 0))
    }
}

private struct GradientTitle: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.apply() }

    final class Controller: UIViewController {
        private var observation: NSKeyValueObservation?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            observation = screen?.navigationItem.observe(\.title) { [weak self] _, _ in
                DispatchQueue.main.async { self?.apply() }
            }
            apply()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        /// The screen in the navigation stack this view is part of.
        private var screen: UIViewController? {
            var candidate = parent
            while let current = candidate {
                if current.navigationController?.viewControllers.contains(current) == true { return current }
                candidate = current.parent
            }
            return nil
        }

        func apply() {
            guard let screen, let bar = screen.navigationController?.navigationBar,
                  let title = screen.navigationItem.title, !title.isEmpty else { return }
            // A title wider than the bar shrinks to fit, to 60 %, then ends in an ellipsis
            // instead of running off the screen.
            var large = HeadingGradient.largeTitleFont
            let full = (title as NSString).size(withAttributes: [.font: large]).width
            let room = bar.bounds.width - bar.layoutMargins.left - bar.layoutMargins.right
            if room > 0, full > room {
                large = large.withSize(large.pointSize * max(0.6, room / full))
            }
            let lines = HeadingGradient.titleLines.mutableCopy() as! NSMutableParagraphStyle
            lines.lineBreakMode = .byTruncatingTail
            let largeColor = HeadingGradient.patternColor(span: min(full, room > 0 ? room : full))
            // Copies of the bar's own, so only the title's color and typeface change.
            func styled(_ appearance: UINavigationBarAppearance) -> UINavigationBarAppearance {
                let copy = appearance.copy()
                copy.largeTitleTextAttributes[.foregroundColor] = largeColor
                copy.largeTitleTextAttributes[.font] = large
                copy.largeTitleTextAttributes[.kern] = 0
                copy.largeTitleTextAttributes[.paragraphStyle] = lines
                return copy
            }
            let item = screen.navigationItem
            // The inline title, also when a large one has scrolled away: SwiftUI text in the
            // title view, since the bar draws no pattern color there.
            let inline = item.titleView as? InlineTitle ?? InlineTitle()
            inline.title = title
            item.titleView = inline
            item.standardAppearance = styled(bar.standardAppearance)
            item.scrollEdgeAppearance = styled(bar.scrollEdgeAppearance ?? bar.standardAppearance)
            item.compactAppearance = styled(bar.compactAppearance ?? bar.standardAppearance)
        }
    }
}

/// A navigation bar's inline title in the gradient, as large as the bar's own.
private final class InlineTitle: UIView {
    private let host = UIHostingController(rootView: AnyView(EmptyView()))

    var title = "" {
        didSet {
            guard title != oldValue else { return }
            host.rootView = AnyView(Text(verbatim: title).font(.headline).lineLimit(1)
                .foregroundStyle(HeadingGradient.linear).accessibilityAddTraits(.isHeader))
            invalidateIntrinsicContentSize()
        }
    }

    init() {
        super.init(frame: .zero)
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize { host.view.intrinsicContentSize }

    private var barHeight: NSKeyValueObservation?

    /// The bar shows a title view also under a large title, so it stays hidden until the
    /// large title has scrolled away and the bar is compact again.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        var view = superview
        while let current = view, !(current is UINavigationBar) { view = current.superview }
        guard let bar = view as? UINavigationBar else { return }
        barHeight = bar.layer.observe(\.bounds, options: [.initial, .new]) { [weak self] layer, _ in
            let height = layer.bounds.height
            DispatchQueue.main.async { self?.alpha = height < InlineTitle.compactBarLimit ? 1 : 0 }
        }
    }

    /// Taller than a compact bar, shorter than one with a large title.
    static let compactBarLimit: CGFloat = 70
}
