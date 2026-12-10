import SwiftUI

@main
struct BadgerApp: App {
    init() {
        #if DEBUG
            AppLaunchConfig.apply()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
                RootView().preferredColorScheme(AppLaunchConfig.colorScheme)
            #else
                RootView()
            #endif
        }
    }
}
