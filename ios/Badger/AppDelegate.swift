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
        return switch await store.handlePush() {
        case .newData: .newData
        case .noData: .noData
        case .failed: .failed
        }
    }

    /// Reminders still show while Badger is open; refresh asynchronously so a stalled
    /// `UNUserNotificationCenter` cannot delay banner presentation.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        Task { await store.refresh() }
        return [.banner, .list, .sound, .badge]
    }

    /// Tapping a reminder opens the task, a daily notification Today; buttons and swipe-to-dismiss
    /// update the store and sync.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let daily = (info[NotificationScheduler.dailyKey] as? String).flatMap(DailyNotification.init) {
            guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
            await openStore()
            store.requestOpen(daily)
            return
        }
        guard let task = info[NotificationScheduler.taskKey] as? String else { return }
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            await openStore()
            store.requestOpenTask(syncId: task)
            return
        }
        guard let action = NotificationAction(actionIdentifier: response.actionIdentifier),
            let reminder = info[NotificationScheduler.reminderKey] as? String
        else { return }
        await openStore()
        await store.handle(action, taskSyncId: task, reminderSyncId: reminder)
    }
}
