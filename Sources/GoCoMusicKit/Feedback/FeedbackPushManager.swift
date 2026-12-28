import Combine
import Foundation
import UserNotifications

#if os(iOS)
import UIKit
#elseif os(watchOS)
import WatchKit
#endif

public enum FeedbackPushAuthorizationStatus: String, Codable, Sendable {
    case notDetermined
    case denied
    case authorized
    case provisional
}

public enum FeedbackPushNotificationRoute {
    public static func issueNumber(from userInfo: [AnyHashable: Any]) -> Int? {
        guard let route = userInfo["route"] as? String,
              route.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "feedback" else {
            return nil
        }
        let candidate: Int?
        if let number = userInfo["issue_number"] as? Int {
            candidate = number
        } else if let number = userInfo["issue_number"] as? NSNumber {
            candidate = number.intValue
        } else if let string = userInfo["issue_number"] as? String {
            candidate = Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            candidate = nil
        }
        guard let candidate, candidate > 0 else { return nil }
        return candidate
    }
}

@MainActor
public final class FeedbackPushRouter: ObservableObject {
    public static let shared = FeedbackPushRouter()

    @Published public private(set) var pendingIssueNumber: Int?

    private static let pendingIssueDefaultsKey = "feedback.push.pendingIssueNumber"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let number = defaults.object(forKey: Self.pendingIssueDefaultsKey) as? NSNumber {
            let value = number.intValue
            self.pendingIssueNumber = value > 0 ? value : nil
        } else if let string = defaults.string(forKey: Self.pendingIssueDefaultsKey),
                  let value = Int(string),
                  value > 0 {
            self.pendingIssueNumber = value
        } else {
            self.pendingIssueNumber = nil
        }
    }

    public func open(issueNumber: Int) {
        guard issueNumber > 0 else { return }
        pendingIssueNumber = issueNumber
        defaults.set(issueNumber, forKey: Self.pendingIssueDefaultsKey)
    }

    @discardableResult
    public func consume() -> Int? {
        let issueNumber = pendingIssueNumber
        pendingIssueNumber = nil
        defaults.removeObject(forKey: Self.pendingIssueDefaultsKey)
        return issueNumber
    }
}

public final class FeedbackPushManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public static let shared = FeedbackPushManager()

    @Published public private(set) var authorizationStatus: FeedbackPushAuthorizationStatus = .notDetermined
    @Published public private(set) var isRemotePushActive: Bool

    public let platform: FeedbackPushPlatform
    public let environment: FeedbackPushEnvironment

    private static let tokenDefaultsKey = "feedback.push.apnsToken"
    private static let activeDefaultsKey = "feedback.push.remoteActive"

    private let service: FeedbackService
    private let defaults: UserDefaults
    private let stateLock = NSLock()
    private var registeredToken: String?

    public init(
        service: FeedbackService = .shared,
        defaults: UserDefaults = .standard,
        platform: FeedbackPushPlatform = .current,
        environment: FeedbackPushEnvironment = .current
    ) {
        self.service = service
        self.defaults = defaults
        self.platform = platform
        self.environment = environment
        self.registeredToken = defaults.string(forKey: Self.tokenDefaultsKey)
        self.isRemotePushActive = defaults.bool(forKey: Self.activeDefaultsKey)
        super.init()
    }

    public func activate() {
        UNUserNotificationCenter.current().delegate = self
        Task { [weak self] in
            guard let self else { return }
            await self.refreshRegistrationIfAuthorized()
        }
    }

    public func refreshRegistrationIfAuthorized() async {
        await refreshAuthorizationStatus()
        await registerIfAuthorizedAndRetry()
    }

    public func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let status = Self.mapAuthorizationStatus(settings.authorizationStatus)
        await MainActor.run {
            self.authorizationStatus = status
            if status == .denied || status == .notDetermined {
                self.setRemotePushActiveOnMain(false)
            }
        }
    }

    @discardableResult
    public func requestAuthorizationAndRegister() async -> Bool {
        let granted: Bool
        do {
            granted = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound]
            )
        } catch {
            GoCoRunLog.warning(.app, "反馈通知授权请求失败 \(GoCoRunLog.describe(error))")
            await refreshAuthorizationStatus()
            return false
        }

        await refreshAuthorizationStatus()
        let status = await MainActor.run { self.authorizationStatus }
        guard granted || status == .authorized || status == .provisional else {
            return false
        }
        await registerForRemoteNotifications()
        await uploadStoredTokenIfAvailable()
        return true
    }

    public func prepareForFeedbackUpdates() async {
        await refreshAuthorizationStatus()
        let status = await MainActor.run { self.authorizationStatus }
        switch status {
        case .notDetermined:
            _ = await requestAuthorizationAndRegister()
        case .authorized, .provisional:
            await registerForRemoteNotifications()
            await uploadStoredTokenIfAvailable()
        case .denied:
            break
        }
    }

    public func didRegisterRemoteNotifications(deviceToken: Data) {
        guard !deviceToken.isEmpty else {
            GoCoRunLog.warning(.app, "反馈推送收到空 APNs token")
            return
        }
        let token = Self.hexEncodedToken(deviceToken)
        let previousToken = currentToken()
        persistToken(token)
        if previousToken != token {
            setRemotePushActive(false)
        }
        Task { [weak self] in
            await self?.uploadRegisteredToken(token)
        }
    }

    public func didFailToRegisterRemoteNotifications(error: Error) {
        GoCoRunLog.warning(.app, "反馈 APNs 注册失败 \(GoCoRunLog.describe(error))")
    }

    public func unregister() async {
        do {
            try await service.unregisterPushToken(platform: platform)
            persistToken(nil)
            await MainActor.run {
                self.setRemotePushActiveOnMain(false)
            }
            GoCoRunLog.info(.app, "反馈远程推送已注销 platform=\(platform.rawValue)")
        } catch {
            GoCoRunLog.warning(
                .network,
                "反馈推送注销失败 platform=\(platform.rawValue) reason=\(GoCoRunLog.describe(error))"
            )
        }
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        guard FeedbackPushNotificationRoute.issueNumber(
            from: notification.request.content.userInfo
        ) != nil else {
            completionHandler([])
            return
        }
        completionHandler([.banner, .sound])
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let issueNumber = FeedbackPushNotificationRoute.issueNumber(
                  from: response.notification.request.content.userInfo
              ) else {
            completionHandler()
            return
        }
        Task { @MainActor in
            FeedbackPushRouter.shared.open(issueNumber: issueNumber)
            completionHandler()
        }
    }

    func uploadRegisteredToken(_ token: String) async {
        do {
            try await service.registerPushToken(
                token,
                platform: platform,
                environment: environment
            )
            guard currentToken() == token else { return }
            await MainActor.run {
                self.setRemotePushActiveOnMain(true)
            }
            GoCoRunLog.info(
                .app,
                "反馈远程推送已启用 platform=\(platform.rawValue) environment=\(environment.rawValue)"
            )
        } catch {
            guard currentToken() == token else { return }
            await MainActor.run {
                self.setRemotePushActiveOnMain(false)
            }
            GoCoRunLog.warning(
                .network,
                "反馈推送注册失败 platform=\(platform.rawValue) environment=\(environment.rawValue) reason=\(GoCoRunLog.describe(error))"
            )
        }
    }

    static func hexEncodedToken(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private func registerIfAuthorizedAndRetry() async {
        let status = await MainActor.run { self.authorizationStatus }
        guard status == .authorized || status == .provisional else { return }
        await registerForRemoteNotifications()
        await uploadStoredTokenIfAvailable()
    }

    private func uploadStoredTokenIfAvailable() async {
        guard let token = currentToken(),
              !token.isEmpty else {
            return
        }
        await uploadRegisteredToken(token)
    }

    private func registerForRemoteNotifications() async {
        #if os(iOS)
        await MainActor.run {
            UIApplication.shared.registerForRemoteNotifications()
        }
        #elseif os(watchOS)
        await MainActor.run {
            WKApplication.shared().registerForRemoteNotifications()
        }
        #endif
    }

    private func currentToken() -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return registeredToken
    }

    private func persistToken(_ token: String?) {
        stateLock.lock()
        registeredToken = token
        stateLock.unlock()
        if let token {
            defaults.set(token, forKey: Self.tokenDefaultsKey)
        } else {
            defaults.removeObject(forKey: Self.tokenDefaultsKey)
        }
    }

    private func setRemotePushActive(_ active: Bool) {
        defaults.set(active, forKey: Self.activeDefaultsKey)
        if Thread.isMainThread {
            isRemotePushActive = active
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.isRemotePushActive = active
            }
        }
    }

    private func setRemotePushActiveOnMain(_ active: Bool) {
        defaults.set(active, forKey: Self.activeDefaultsKey)
        isRemotePushActive = active
    }

    private static func mapAuthorizationStatus(
        _ status: UNAuthorizationStatus
    ) -> FeedbackPushAuthorizationStatus {
        switch status {
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .authorized:
            return .authorized
        case .provisional:
            return .provisional
        #if os(iOS)
        case .ephemeral:
            return .authorized
        #endif
        default:
            return .notDetermined
        }
    }
}
