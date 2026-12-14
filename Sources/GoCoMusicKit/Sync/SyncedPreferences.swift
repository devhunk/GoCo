import Foundation

 public enum PreferenceValue: Codable, Equatable, Sendable {
    case string(String), boolean(Bool), number(Double), strings([String])
}

 public struct PreferenceEdit: Codable, Equatable, Sendable {
    public let value: PreferenceValue
    public let revision: SyncRevision

    public init(value: PreferenceValue, revision: SyncRevision) {
        self.value = value
        self.revision = revision
    }
}

 public struct SyncedPreferences: Codable, Equatable, Sendable {
    public var fields: [String: PreferenceEdit] = [:]

    public init(fields: [String: PreferenceEdit] = [:]) {
        self.fields = fields
    }

    public mutating func merge(_ other: Self) {
        fields.merge(other.fields) { local, remote in
            local.revision < remote.revision ? remote : local
        }
    }
}
