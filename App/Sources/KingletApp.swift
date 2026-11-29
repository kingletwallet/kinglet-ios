import KingletKit
import SwiftUI

@main
struct KingletApp: App {
    @State private var store = ServerStore()
    @State private var wallets = WalletList(storage: DeviceWallets.storage())
    /// Shown while there is no wallet: the start screen and the demo.
    @State private var noWallet = WalletStore(storage: NoWalletStorage())

    init() {
        HeadingGradient.applyToNavigationBars()
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let screen = DebugScreen.current {
                DebugScreenView(screen: screen).scrollDismissesKeyboard(.immediately)
            } else {
                app
            }
            #else
            app
            #endif
        }
    }

    private var app: some View {
        RootView()
            // The keyboard covers much of the screen: scrolling puts it away, everywhere.
            // Sheets inherit this from the root.
            .scrollDismissesKeyboard(.immediately)
            .environment(store)
            .environment(wallets)
            .environment(noWallet)
    }
}
