import BadgerCore
import SwiftUI
import UIKit
import UserNotifications

/// Owns the app's store and the UIKit-only entry points: notification buttons and silent iCloud
/// pushes.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let store: AppStore
    private var opening: Task<Void, Never>?

    override init() {
        #if DEBUG
            AppLaunchConfig.apply()
            store = AppStore.live(config: AppLaunchConfig.current)
        #else
            store = AppStore.live(config: LaunchConfig())
        #endif
        super.init()
    }

    /// Opens the store once, whoever asks first: the UI, or a notification button or silent push
    /// that launched the app in the background.
    func openStore() async {
        if opening == nil { opening = Task { await store.bootstrap() } }
        await opening?.value
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        UserNotificationCenterClient.registerCategories()
        application.registerForRemoteNotifications()
        return true
    }

    /// A silent CloudKit push: something changed on another device.
    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        await openStore()
        await store.syncNow()
        return .newData
    }

    /// Reminders still show while Badger is open.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Done / Snooze on a reminder notification.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let action = NotificationAction(rawValue: response.actionIdentifier),
            let task = info[NotificationScheduler.taskKey] as? String,
            let reminder = info[NotificationScheduler.reminderKey] as? String
        else { return }
        await openStore()
        await store.handle(action, taskSyncId: task, reminderSyncId: reminder)
    }
}
