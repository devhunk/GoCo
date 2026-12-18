#if canImport(JavaScriptCore)
import Foundation

extension PluginPlatformAdapter {
    /// Reserved by format 1. The SDK does not yet define a native form layout.
    func submitLoginForm(_ fields: [String: String]) async throws -> (credentials: [String: String], nickname: String?) {
        let value = try await call("auth@1", "submitLoginForm", [.object(fields.mapValues(JSONValue.string))])
        return (value["credentials"]?.object?.compactMapValues(\.string) ?? [:], value["nickname"]?.string)
    }

    func membership(_ credentials: [String: String], userID: String) async throws
        -> (membership: MusicMembership, nickname: String?, avatar: String?) {
        guard has("auth@1", "getMembership") else { return (.unknown, nil, nil) }
        let value = try await call("auth@1", "getMembership", [.object(credentials.mapValues(JSONValue.string))])
        let profile = value["profile"]
        if let id = profile?["userId"]?.string, id != userID {
            throw PluginError(code: "invalid-profile", message: "插件返回的会员资料与当前查询的账号不符")
        }
        let name = value.string ?? value["name"]?.string ?? ""
        let status = MusicMembership(rawValue: name) ?? (value["isMember"]?.bool == false ? .none : .unknown)
        guard profile?["userId"]?.string == userID else { return (status, nil, nil) }
        return (status, profile?["nickname"]?.string, PluginModels.url(profile?["avatarUrl"])?.absoluteString)
    }

    func refreshSession(_ credentials: [String: String]) async throws
        -> (credentials: [String: String]?, nextCheckSeconds: Double?) {
        let value = try await call("auth@1", "refreshSession", [.object(credentials.mapValues(JSONValue.string))])
        let fields = value["credentials"]?.object ?? [:]
        let updated = fields.compactMapValues(\.string)
        guard fields.count == updated.count else {
            throw PluginError(code: "invalid-session", message: "插件返回的登录凭证格式无效")
        }
        let delay = value["nextCheckSeconds"]?.double.flatMap { seconds -> Double? in
            guard seconds.isFinite && seconds > 0 else { return nil }
            return min(max(seconds, 60), 3600)
        }
        return (updated.isEmpty || updated == credentials ? nil : updated, delay)
    }

    public func revokeSession(_ credentials: [String: String]) async throws {
        guard has("auth@1", "revoke") else { return }
        _ = try await call("auth@1", "revoke", [.object(credentials.mapValues(JSONValue.string))])
    }
}
#endif
