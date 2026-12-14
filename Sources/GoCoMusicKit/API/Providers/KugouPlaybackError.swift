import Foundation

/// Why KuGou handed out no playback address.
 public enum KugouPlaybackError: LocalizedError, Equatable {
    case missingHash, needsLogin, needsMembership, needsPurchase, loginExpired, verification, noRights
    case refused(Int)

     public static func from(_ json: [String: Any], signedIn: Bool) -> Self {
        let data = json["data"] as? [String: Any] ?? json
        func number(_ keys: [String]) -> Int {
            for source in [json, data] {
                for key in keys {
                    if let value = source[key] as? Int { return value }
                    if let value = source[key] as? String, let parsed = Int(value) { return parsed }
                }
            }
            return 0
        }
        let code = number(["error_code", "errcode"])
        switch code {
        case 20018: return signedIn ? .loginExpired : .needsLogin
        case 20028: return .verification
        default: break
        }
        let gates = (data["fail_process"] as? [Any] ?? json["fail_process"] as? [Any] ?? []).map { String(describing: $0).lowercased() }
        if gates.contains(where: { $0.contains("vip") || $0.contains("pkg") }) { return signedIn ? .needsMembership : .needsLogin }
        if gates.contains(where: { $0.contains("buy") }) { return .needsPurchase }
        switch number(["status"]) {
        case 2: return signedIn ? .needsMembership : .needsLogin
        case 3: return .noRights
        default: return .refused(code)
        }
    }

     public var errorDescription: String? {
        switch self {
        case .missingHash: return String(localized: "歌曲缺少文件标识，请重新搜索后播放")
        case .needsLogin: return String(localized: "需要登录会员账号")
        case .needsMembership: return String(localized: "当前账号没有播放权限，需要会员")
        case .needsPurchase: return String(localized: "需要购买单曲或专辑")
        case .loginExpired: return String(localized: "登录已失效，请重新登录")
        case .verification: return String(localized: "账号触发了平台安全验证，请稍后再试")
        case .noRights: return String(localized: "暂无版权")
        case .refused(0): return String(localized: "没有返回播放地址")
        case .refused(let code): return String(localized: "播放请求被拒绝（\(code)）")
        }
    }
}
