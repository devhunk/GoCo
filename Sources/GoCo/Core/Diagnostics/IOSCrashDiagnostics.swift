#if os(iOS)
import Darwin.Mach
import Foundation
import GoCoMusicKit
import MetricKit
import os
import UIKit

/// Records abnormal exits, memory pressure, and MetricKit crash/exit payloads
/// into `GoCoRunLog` using sanctioned iOS APIs (no custom signal handlers).
@MainActor
public final class IOSCrashDiagnostics: NSObject {
    public static let shared = IOSCrashDiagnostics()

    private static let markerKey = "diagnostics.sessionMarker.v1"
    private var activated = false
    private var observers: [NSObjectProtocol] = []
    private nonisolated let metricSubscriber = MetricKitSubscriber()

    private override init() {
        super.init()
    }

    public func activate() {
        guard !activated else { return }
        activated = true

        checkPreviousSessionMarker()
        recordSessionState(UIApplication.shared.applicationState == .active ? "active" : "background")
        installLifecycleObservers()
        MXMetricManager.shared.add(metricSubscriber)
    }

    private func checkPreviousSessionMarker() {
        guard let marker = UserDefaults.standard.dictionary(forKey: Self.markerKey),
              let state = marker["state"] as? String else {
            return
        }
        guard state == "active" else { return }
        let prevVersion = (marker["version"] as? String) ?? "unknown"
        let prevBuild = (marker["build"] as? String) ?? "unknown"
        let prevAt = (marker["updatedAt"] as? String) ?? "unknown"
        let prevTransfers = (marker["activeTransfers"] as? Int) ?? 0
        GoCoRunLog.shared.writeSync(
            .warning,
            category: .app,
            message: "检测到上次会话异常终止（可能为崩溃或 Jetsam 内存回收） prevVersion=\(prevVersion) (\(prevBuild)) prevTransfers=\(prevTransfers) prevAt=\(prevAt)"
        )
    }

    private func recordSessionState(_ state: String) {
        let info = AppAboutInfo()
        let formatter = ISO8601DateFormatter()
        let activeTransfers = WatchCompanionBridge.shared.transfers.filter { !$0.isFinished }.count
        UserDefaults.standard.set([
            "state": state,
            "version": info.version,
            "build": info.build,
            "activeTransfers": activeTransfers,
            "updatedAt": formatter.string(from: Date()),
        ], forKey: Self.markerKey)
    }

    private func installLifecycleObservers() {
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.recordSessionState("active")
                }
            }
        )
        observers.append(
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.recordSessionState("background")
                    GoCoRunLog.flush()
                }
            }
        )
        observers.append(
            center.addObserver(
                forName: UIApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.recordSessionState("terminated")
                    GoCoRunLog.flush()
                }
            }
        )
        observers.append(
            center.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    let footprintMB = Self.currentFootprintMB()
                    let headroomMB = Double(os_proc_available_memory()) / 1_048_576.0
                    let transfers = WatchCompanionBridge.shared.transfers.filter { !$0.isFinished }.count
                    GoCoRunLog.shared.writeSync(
                        .warning,
                        category: .app,
                        message: String(
                            format: "收到系统内存警告 footprint=%.1fMB headroom=%.1fMB activeTransfers=%d",
                            footprintMB,
                            headroomMB,
                            transfers
                        )
                    )
                }
            }
        )
    }

    private nonisolated static func currentFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / 1_048_576.0
    }
}

private final class MetricKitSubscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            guard let exits = payload.applicationExitMetrics else { continue }
            let fg = exits.foregroundExitData
            let bg = exits.backgroundExitData
            let summary = [
                "fgJetsam=\(fg.cumulativeMemoryResourceLimitExitCount)",
                "bgJetsam=\(bg.cumulativeMemoryResourceLimitExitCount)",
                "bgMemPressure=\(bg.cumulativeMemoryPressureExitCount)",
                "fgAbnormal=\(fg.cumulativeAbnormalExitCount)",
                "bgAbnormal=\(bg.cumulativeAbnormalExitCount)",
                "fgBadAccess=\(fg.cumulativeBadAccessExitCount)",
                "bgBadAccess=\(bg.cumulativeBadAccessExitCount)",
                "fgWatchdog=\(fg.cumulativeAppWatchdogExitCount)",
                "bgWatchdog=\(bg.cumulativeAppWatchdogExitCount)",
                "bgLockedFile=\(bg.cumulativeSuspendedWithLockedFileExitCount)",
            ]
            let hasAny = fg.cumulativeMemoryResourceLimitExitCount > 0
                || bg.cumulativeMemoryResourceLimitExitCount > 0
                || bg.cumulativeMemoryPressureExitCount > 0
                || fg.cumulativeAbnormalExitCount > 0
                || bg.cumulativeAbnormalExitCount > 0
                || fg.cumulativeBadAccessExitCount > 0
                || bg.cumulativeBadAccessExitCount > 0
                || fg.cumulativeAppWatchdogExitCount > 0
                || bg.cumulativeAppWatchdogExitCount > 0
                || bg.cumulativeSuspendedWithLockedFileExitCount > 0
            if hasAny {
                GoCoRunLog.warning(.app, "MetricKit 退出统计 \(summary.joined(separator: " "))")
            }
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            if let crashes = payload.crashDiagnostics {
                for crash in crashes {
                    let sig = crash.signal?.stringValue ?? "-"
                    let excType = crash.exceptionType?.stringValue ?? "-"
                    let excCode = crash.exceptionCode?.stringValue ?? "-"
                    let reason = crash.terminationReason ?? "-"
                    let vmRegion = crash.virtualMemoryRegionInfo ?? "-"
                    let json = String(decoding: crash.jsonRepresentation(), as: UTF8.self)
                    let excerpt = json.prefix(800)
                    GoCoRunLog.error(
                        .app,
                        "MetricKit 崩溃诊断 signal=\(sig) excType=\(excType) excCode=\(excCode) reason=\(reason) vm=\(vmRegion) json=\(excerpt)"
                    )
                }
            }
            if let hangs = payload.hangDiagnostics {
                for hang in hangs {
                    GoCoRunLog.warning(.app, "MetricKit 卡顿诊断 duration=\(hang.hangDuration)")
                }
            }
            if let cpus = payload.cpuExceptionDiagnostics {
                for cpu in cpus {
                    GoCoRunLog.warning(.app, "MetricKit CPU 异常 totalTime=\(cpu.totalCPUTime)")
                }
            }
            if let disks = payload.diskWriteExceptionDiagnostics {
                for disk in disks {
                    GoCoRunLog.warning(.app, "MetricKit 磁盘写入异常 totalWrites=\(disk.totalWritesCaused)")
                }
            }
        }
    }
}
#endif
