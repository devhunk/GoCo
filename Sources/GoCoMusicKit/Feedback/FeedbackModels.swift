import Foundation

#if canImport(Darwin)
    import Darwin
#endif

public enum FeedbackCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case playback
    case syncOffline
    case searchLyrics
    case accountPlugin
    case suggestion
    case other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .playback: return "播放异常"
        case .syncOffline: return "同步与离线"
        case .searchLyrics: return "搜索与歌词"
        case .accountPlugin: return "账户与插件"
        case .suggestion: return "功能建议"
        case .other: return "其他问题"
        }
    }

    public var githubLabel: String {
        switch self {
        case .playback: return "playback"
        case .syncOffline: return "sync-offline"
        case .searchLyrics: return "search-lyrics"
        case .accountPlugin: return "account-plugin"
        case .suggestion: return "enhancement"
        case .other: return "other"
        }
    }

    public var systemImage: String {
        switch self {
        case .playback: return "play.slash"
        case .syncOffline: return "arrow.triangle.2.circlepath"
        case .searchLyrics: return "magnifyingglass"
        case .accountPlugin: return "person.crop.circle"
        case .suggestion: return "lightbulb"
        case .other: return "ellipsis.bubble"
        }
    }

    public var shortSubtitle: String {
        switch self {
        case .playback: return "无法播放、卡顿、外放中断"
        case .syncOffline: return "传输至 Apple Watch 卡住、未同步、离线失败"
        case .searchLyrics: return "搜不到、歌词不同步、缺歌词"
        case .accountPlugin: return "登录失效、插件安装/音源异常"
        case .suggestion: return "新功能、交互或音质优化"
        case .other: return "闪退、显示错乱、耗电异常"
        }
    }

    public var quickPrompts: [String] {
        switch self {
        case .playback:
            return ["无法播放", "播放卡顿或加载慢", "外放中断", "切歌或进度异常"]
        case .syncOffline:
            return ["传输至 Apple Watch 失败", "播放列表或账户未同步", "已下载歌曲无法播放", "手表缓存异常"]
        case .searchLyrics:
            return ["搜不到歌曲", "歌词不同步", "缺少歌词", "封面或信息错误"]
        case .accountPlugin:
            return ["账户登录已失效", "插件安装失败", "插件音源无结果", "插件更新异常"]
        case .suggestion:
            return ["希望增加新功能", "界面或交互优化", "手表操作优化", "音质或播放优化"]
        case .other:
            return ["应用闪退", "界面显示错乱", "耗电或发热明显", "其他体验问题"]
        }
    }
}

public enum FeedbackMessageComposer {
    public static func compose(
        orderedPrompts: [String],
        selectedPrompts: Set<String>,
        note: String
    ) -> String {
        let chosen = orderedPrompts.filter { selectedPrompts.contains($0) }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        if !chosen.isEmpty && !trimmedNote.isEmpty {
            return "\(chosen.joined(separator: "、"))\n\n\(trimmedNote)"
        }
        if !chosen.isEmpty {
            return chosen.joined(separator: "、")
        }
        return trimmedNote
    }
}

public enum FeedbackPlatform: String, Codable, Sendable {
    case watchos
    case ios
    case macos

    public static var current: FeedbackPlatform {
        #if os(watchOS)
            return .watchos
        #elseif os(iOS)
            return .ios
        #else
            return .macos
        #endif
    }

    public var displayName: String {
        switch self {
        case .watchos: return "Apple Watch"
        case .ios: return "iPhone"
        case .macos: return "Mac"
        }
    }
}

public struct FeedbackDiagnostics: Codable, Equatable, Sendable {
    public let platform: String
    public let deviceModel: String
    public let osVersion: String
    public let appVersion: String
    public let appBuild: String
    public let gitCommit: String?
    public let verboseLoggingEnabled: Bool
    public let extra: [String: String]

    public init(
        platform: String,
        deviceModel: String,
        osVersion: String,
        appVersion: String,
        appBuild: String,
        gitCommit: String?,
        verboseLoggingEnabled: Bool,
        extra: [String: String] = [:]
    ) {
        self.platform = platform
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.gitCommit = gitCommit
        self.verboseLoggingEnabled = verboseLoggingEnabled
        self.extra = extra
    }

    public static func collect(
        bundle: Bundle = .main,
        extra: [String: String] = [:]
    ) -> FeedbackDiagnostics {
        let app = AppAboutInfo(bundle: bundle)
        return FeedbackDiagnostics(
            platform: FeedbackPlatform.current.rawValue,
            deviceModel: currentDeviceModel(),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            appVersion: app.version,
            appBuild: app.build,
            gitCommit: app.commit,
            verboseLoggingEnabled: GoCoRunLog.isVerboseEnabled,
            extra: extra
        )
    }

    private static func currentDeviceModel() -> String {
        #if canImport(Darwin)
            var size: size_t = 0
            sysctlbyname("hw.machine", nil, &size, nil, 0)
            var machine = ""
            if size > 0 {
                var buffer = [CChar](repeating: 0, count: size)
                if sysctlbyname("hw.machine", &buffer, &size, nil, 0) == 0 {
                    machine = String(cString: buffer)
                }
            }
            if machine == "x86_64" || machine == "arm64" {
                if let simModel = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"],
                    !simModel.isEmpty
                {
                    return "\(simModel) (Simulator)"
                }
            }
            if !machine.isEmpty {
                return machine
            }
        #endif
        return "unknown"
    }
}

public struct FeedbackSubmissionRequest: Codable, Equatable, Sendable {
    public let category: String
    public let categoryTitle: String
    public let message: String
    public let contact: String?
    public let clientID: String
    public let diagnostics: FeedbackDiagnostics
    public let runLogExcerpt: String?
    public let runLogTruncated: Bool
    public let submittedAt: String

    public init(
        category: String,
        categoryTitle: String,
        message: String,
        contact: String?,
        clientID: String,
        diagnostics: FeedbackDiagnostics,
        runLogExcerpt: String?,
        runLogTruncated: Bool,
        submittedAt: String
    ) {
        self.category = category
        self.categoryTitle = categoryTitle
        self.message = message
        self.contact = contact
        self.clientID = clientID
        self.diagnostics = diagnostics
        self.runLogExcerpt = runLogExcerpt
        self.runLogTruncated = runLogTruncated
        self.submittedAt = submittedAt
    }
}

public struct FeedbackSubmissionResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let issueNumber: Int
    public let receivedAt: String?

    public init(ok: Bool, issueNumber: Int, receivedAt: String? = nil) {
        self.ok = ok
        self.issueNumber = issueNumber
        self.receivedAt = receivedAt
    }
}

public enum FeedbackSubmissionError: LocalizedError, Equatable, Sendable {
    case emptyMessage
    case messageTooLong(limit: Int)
    case contactTooLong(limit: Int)
    case networkUnavailable
    case rateLimited(retryAfterSeconds: Int?)
    case serviceUnavailable(String)
    case serverRejected(statusCode: Int, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .emptyMessage:
            return "请输入反馈内容"
        case .messageTooLong(let limit):
            return "反馈内容不能超过 \(limit) 个字符"
        case .contactTooLong(let limit):
            return "联系方式不能超过 \(limit) 个字符"
        case .networkUnavailable:
            return "无法连接网络，请确认设备已联网后重试"
        case .rateLimited(let seconds):
            if let seconds, seconds > 0 {
                if seconds >= 60 {
                    let minutes = max(1, (seconds + 59) / 60)
                    return "提交过于频繁，请约 \(minutes) 分钟后再试"
                }
                return "提交过于频繁，请 \(seconds) 秒后再试"
            }
            return "提交过于频繁，请稍后再试"
        case .serviceUnavailable(let message):
            return message.isEmpty ? "反馈服务暂不可用，请稍后再试" : message
        case .serverRejected(let statusCode, let message):
            return message.isEmpty ? "提交失败（HTTP \(statusCode)）" : message
        case .invalidResponse:
            return "反馈服务返回了无效响应，请稍后再试"
        }
    }
}
