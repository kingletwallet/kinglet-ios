import SwiftUI

extension ShapeStyle where Self == Color {
    /// Warnings and errors. Brighter than `.red` in dark mode, deeper in light mode, so it
    /// reads on the list rows and stays apart from the orange accent.
    static var warning: Color { Color("Warning") } // verbatim

    /// Money in and checks that passed. Deeper than `.green` in light mode, where the system
    /// green is 2.2:1 on white; this is 4.5:1 on the sheets' grey too (WCAG AA).
    static var positive: Color { Color("Positive") } // verbatim

    /// Destructive actions such as Remove server. The system red is 3.5:1 on white; this is
    /// the warning's red in light mode and the system red in dark mode.
    static var destructive: Color { Color("Destructive") } // verbatim

    /// Secondary text: notes, hints and units. The system's secondary label is 3.3:1 on
    /// white; this is at least 4.5:1 on every background the app uses (WCAG AA).
    static var secondaryText: Color { Color("SecondaryText") } // verbatim
}
