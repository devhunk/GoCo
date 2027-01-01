import GoCoMusicKit
import SwiftUI
import WatchKit

@MainActor
final class GoCoWatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        GoCoRunLog.recordLaunch()
        // Preload cached iPhone-hosted plugin descriptors before WatchAccountStore
        // decodes and normalizes persisted providerOrder on cold start.
        WatchCompanionClient.preloadCachedPluginDescriptors()
        WatchAccountStore.shared.activate()
        WatchCompanionClient.shared.activate()
        WatchPlaybackCoordinator.shared.activate()
        FeedbackPushManager.shared.activate()
    }

    func didRegisterForRemoteNotifications(withDeviceToken deviceToken: Data) {
        FeedbackPushManager.shared.didRegisterRemoteNotifications(deviceToken: deviceToken)
    }

    func didFailToRegisterForRemoteNotificationsWithError(_ error: Error) {
        FeedbackPushManager.shared.didFailToRegisterRemoteNotifications(error: error)
    }

    func didReceiveRemoteNotification(_ userInfo: [AnyHashable: Any]) async -> WKBackgroundFetchResult {
        guard CloudSyncEngine.shared.isEnabled else { return .noData }
        let handled = await CloudSyncEngine.shared.handleRemoteNotification(userInfo)
        return handled ? .newData : .noData
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            if let urlTask = task as? WKURLSessionRefreshBackgroundTask {
                WatchOfflineManager.shared.handleBackgroundURLSessionRefresh(urlTask)
            } else if let wcTask = task as? WKWatchConnectivityRefreshBackgroundTask {
                WatchCompanionClient.shared.handleBackgroundTask(wcTask)
            } else {
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }
}

@main
@MainActor
struct GoCoWatchApp: App {
    @WKApplicationDelegateAdaptor(GoCoWatchAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var coordinator = WatchPlaybackCoordinator.shared
    @StateObject private var catalog = WatchMusicCatalogService.shared
    @StateObject private var lyrics = WatchLyricsController.shared
    @StateObject private var offlineManager = WatchOfflineManager.shared
    @StateObject private var accountStore = WatchAccountStore.shared
    @StateObject private var companionClient = WatchCompanionClient.shared
    @ObservedObject private var telemetry = TelemetryManager.shared
    @StateObject private var router = WatchNavigationRouter()

    var body: some Scene {
        WindowGroup {
            WatchMainView()
                .environmentObject(coordinator)
                .environmentObject(catalog)
                .environmentObject(lyrics)
                .environmentObject(offlineManager)
                .environmentObject(accountStore)
                .environmentObject(companionClient)
                .environmentObject(router)
                .onOpenURL { url in
                    router.handleDeepLink(url, coordinator: coordinator)
                }
                .task {
                    recordTelemetryLaunch()
                    Task { await AppUpdateManager.shared.checkOnLaunch() }
                    await FeedbackCenterModel.shared.refreshTicketsOnLaunch()
                    await FeedbackDeviceMessageManager.shared.checkMessages()
                    WatchCompanionClient.shared.requestFeedbackSync()
                }
                .onChange(of: telemetry.hasAcceptedDisclaimer) { _, accepted in
                    if accepted { recordTelemetryLaunch() }
                }
                .onChange(of: companionClient.isReachable) { _, isReachable in
                    if isReachable {
                        companionClient.requestFeedbackSync()
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        companionClient.refreshSessionState()
                        coordinator.handleAppBecameActive()
                        TelemetryManager.shared.recordForeground()
                    case .inactive:
                        coordinator.saveLocalCheckpointNow()
                    case .background:
                        coordinator.saveLocalCheckpointNow()
                        TelemetryManager.shared.recordBackground()
                    @unknown default:
                        break
                    }
                }
        }
    }

    private func recordTelemetryLaunch() {
        guard telemetry.isUploadPermitted else { return }
        let pluginIDs = Set(companionClient.pluginCatalog.sources.map(\.pluginID).filter { !$0.isEmpty })
        let officialIDs = Set(companionClient.builtInPluginFeed.entries.map(\.id))
        let officialCount = pluginIDs.intersection(officialIDs).count
        let customCount = pluginIDs.count - officialCount
        telemetry.recordLaunch(
            watchPaired: nil,
            watchAppInstalled: nil,
            iCloudSyncEnabled: CloudSyncEngine.shared.isEnabled && offlineManager.config.iCloudAutoSyncEnabled,
            connectedPlatforms: accountStore.signedInProviders.map(\.rawValue),
            installedPluginCount: pluginIDs.count,
            officialPluginCount: officialCount,
            customPluginCount: customCount
        )
    }
}
