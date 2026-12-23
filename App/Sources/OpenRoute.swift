import SwiftUI

extension EnvironmentValues {
    /// Pushes a screen on the app's navigation stack, for what a NavigationLink cannot do,
    /// such as a VoiceOver action on a card whose link is invisible.
    @Entry var openRoute: (Route) -> Void = { _ in }
    /// Shows this wallet in place of whatever is open, as after an import. A watch-only
    /// wallet imported again with its origin keeps its id, so the list alone does not see it.
    @Entry var openWallet: (String) -> Void = { _ in }
}
