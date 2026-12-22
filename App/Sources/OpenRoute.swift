import SwiftUI

extension EnvironmentValues {
    /// Pushes a screen on the app's navigation stack, for what a NavigationLink cannot do,
    /// such as a VoiceOver action on a card whose link is invisible.
    @Entry var openRoute: (Route) -> Void = { _ in }
}
