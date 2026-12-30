import Foundation

/// QQ 音乐不给播放地址的原因。
 public enum QQPlaybackError: LocalizedError, Sendable, Equatable {
    /// 登录凭证失效，QQ 按未登录处理。
    case loginExpired
    /// 带了登录凭证但 QQ 没有识别到账号。
    case loginUnrecognized
    /// 未登录，歌曲需要登录或会员。
    case needsLogin
    /// 已登录，账号没有这首歌的播放权限。
    case needsMembership
    /// vkey 给了地址，但音频节点上没有文件。
    case fileMissing
    case refused(Int)
    case http(Int)
    case invalidResponse

    /// `midurlinfo.result`：104003 为无播放权限（会员、付费专辑或版权）。
     public static func from(code: Int, loggedIn: Bool, loginIgnored: Bool) -> Self {
        if loginIgnored { return .loginUnrecognized }
        switch code {
        case 0, 104003: return loggedIn ? .needsMembership : .needsLogin
        default: return .refused(code)
        }
    }

    /// QQ 明确作答的原因；其余可能只是一次网络问题。
     public var isDefinite: Bool {
        switch self {
        case .needsLogin, .needsMembership, .fileMissing, .refused: return true
        case .loginExpired, .loginUnrecognized, .http, .invalidResponse: return false
        }
    }

    private var weight: Int {
        switch self {
        case .loginExpired, .loginUnrecognized: return 5
        case .needsMembership, .needsLogin: return 4
        case .refused: return 3
        case .fileMissing: return 2
        case .http, .invalidResponse: return 1
        }
    }

    /// 各档位原因不同时，保留最能说明问题的一个。
     public static func moreTelling(_ first: Self?, _ second: Self?) -> Self? {
        guard let first else { return second }
        guard let second else { return first }
        return second.weight > first.weight ? second : first
    }

     public var errorDescription: String? {
        switch self {
        case .loginExpired: return String(localized: "登录已失效，请重新登录")
        case .loginUnrecognized: return String(localized: "登录未被识别，请重新登录后再试")
        case .needsLogin: return String(localized: "需要登录会员账户")
        case .needsMembership: return String(localized: "当前账户无播放权限（需会员、购买专辑或无版权）")
        case .fileMissing: return String(localized: "音频节点上没有这首歌的文件")
        case .refused(let code): return String(localized: "平台拒绝了播放请求（\(code)）")
        case .http(let code): return String(localized: "播放接口响应异常（HTTP \(code)）")
        case .invalidResponse: return String(localized: "播放接口返回了无法识别的数据")
        }
    }
}
