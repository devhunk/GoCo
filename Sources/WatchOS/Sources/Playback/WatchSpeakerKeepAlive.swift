import Darwin
import Foundation
import GoCoMusicKit
import WatchKit

/// Hardware and OS capability checks for watchOS built-in speaker playback.
enum WatchHardwareSpeakerSupport {
    static let machineIdentifier: String = {
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else {
            return "unknown"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &buffer, &size, nil, 0) == 0 else {
            return "unknown"
        }
        return String(cString: buffer)
    }()

    static var osMajorVersion: Int {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    }

    static var supportsNativeLongFormSpeaker: Bool {
        WatchSpeakerPlaybackPolicy.supportsNativeLongFormSpeaker(
            machineIdentifier: machineIdentifier,
            osMajorVersion: osMajorVersion
        )
    }

    @MainActor
    static var isCharging: Bool {
        let device = WKInterfaceDevice.current()
        if !device.isBatteryMonitoringEnabled {
            device.isBatteryMonitoringEnabled = true
        }
        return device.batteryState == .charging || device.batteryState == .full
    }
}

/// Optional `WKExtendedRuntimeSession` keep-alive used only while compatible
/// built-in speaker playback is active, so lowering the wrist does not
/// immediately suspend playback on older watches or watchOS 10.
///
/// The session type (`mindfulness`) is declared via `WKBackgroundModes` in
/// `Sources/WatchOS/Config/Info.plist` and requires no extra entitlement.
@MainActor
final class WatchSpeakerKeepAlive: NSObject, WKExtendedRuntimeSessionDelegate {
    private var session: WKExtendedRuntimeSession?

    var isRunning: Bool {
        session?.state == .running || session?.state == .scheduled
    }

    func startIfNeeded() {
        if let session, session.state != .invalid {
            return
        }
        let next = WKExtendedRuntimeSession()
        next.delegate = self
        session = next
        next.start()
        GoCoRunLog.info(.watch, "请求启动扬声器后台播放保持")
    }

    func stop() {
        guard let current = session else { return }
        session = nil
        if current.state != .invalid {
            current.invalidate()
        }
    }

    // MARK: - WKExtendedRuntimeSessionDelegate

    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        Task { @MainActor in
            GoCoRunLog.info(.watch, "扬声器后台播放保持已启动")
        }
    }

    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        Task { @MainActor in
            // Do not pause playback; let audio continue as long as watchOS permits.
            GoCoRunLog.warning(.watch, "扬声器后台播放保持即将到期")
        }
    }

    nonisolated func extendedRuntimeSession(
        _ extendedRuntimeSession: WKExtendedRuntimeSession,
        didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
        error: Error?
    ) {
        let description = error.map(GoCoRunLog.describe) ?? "none"
        Task { @MainActor in
            if self.session === extendedRuntimeSession {
                self.session = nil
            }
            GoCoRunLog.info(
                .watch,
                "扬声器后台播放保持已失效 reason=\(reason.rawValue) error=\(description)"
            )
        }
    }
}
