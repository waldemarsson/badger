import BadgerCore
import SwiftUI

@main
struct BadgerApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            RootView(store: delegate.store, open: delegate.openStore)
        }
    }
}
