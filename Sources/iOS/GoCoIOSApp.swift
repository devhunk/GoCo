import SwiftUI
import UIKit
import GoCoCore
import GoCoMusicKit

@main
struct GoCoIOSApp: App {
    @UIApplicationDelegateAdaptor(DownloadAppDelegate.self) private var downloadDelegate
    var body: some Scene {
        WindowGroup {
            IOSMainWindow()
        }
    }
}

final class DownloadAppDelegate: NSObject, UIApplicationDelegate {
    private var telemetryObservers: [NSObjectProtocol] = []

    deinit {
        for observer in telemetryObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        GoCoRunLog.recordLaunch()
        IOSCrashDiagnostics.shared.activate()
        installTelemetryLifecycleObservers()
        LocalAudioTagBootstrap.install()
        let hasPreExistingPlugins = PluginManager.shared.hasPreExistingInstalledPlugins
        Task { @MainActor in
            await SponsorEntitlementManager.shared.bootstrap(
                hasPreExistingPlugins: hasPreExistingPlugins
            )
        }
        PluginInterfaceBootstrap.install()
        WatchCompanionBridge.shared.activate()
        PlaybackLiveActivityController.shared.activate()
        FeedbackPushManager.shared.activate()
        return true
    }

    private func installTelemetryLifecycleObservers() {
        guard telemetryObservers.isEmpty else { return }
        let center = NotificationCenter.default
        telemetryObservers.append(
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    TelemetryManager.shared.recordForeground()
                    await SponsorEntitlementManager.shared.handleForeground()
                }
            }
        )
        telemetryObservers.append(
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    TelemetryManager.shared.recordBackground()
                }
            }
        )
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        FeedbackPushManager.shared.didRegisterRemoteNotifications(deviceToken: deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        FeedbackPushManager.shared.didFailToRegisterRemoteNotifications(error: error)
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard CloudSyncEngine.shared.isEnabled else {
            completionHandler(.noData)
            return
        }
        Task { @MainActor in
            let handled = await CloudSyncEngine.shared.handleRemoteNotification(userInfo)
            if handled { await PluginCloudSync.shared.finishRemoteChange() }
            completionHandler(handled ? .newData : .noData)
        }
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        OfflineDownloadEvents.handleBackgroundSession(identifier: identifier, completion: completionHandler)
    }
}
