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
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        GoCoRunLog.recordLaunch()
        LocalAudioTagBootstrap.install()
        ShakeOrientationController.shared.activate()
        WatchCompanionBridge.shared.activate()
        PlaybackLiveActivityController.shared.activate()
        return true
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

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        ShakeOrientationController.supportedOrientations
    }
}
