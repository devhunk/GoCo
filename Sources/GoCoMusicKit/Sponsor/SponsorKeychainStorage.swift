import Foundation
import Security

/// Abstraction over local device-only Keychain and synchronizable iCloud Keychain.
/// Deliberately NOT gated on `CloudSyncEngine.isEnabled` or `canUseICloudSync`,
/// because sponsor session & trial-claim records must sync independently.
public protocol SponsorKeychainStoring: Sendable {
    func readLocal(account: String) -> Data?
    @discardableResult
    func writeLocal(_ data: Data, account: String) -> OSStatus
    func deleteLocal(account: String)

    func readSynchronizable(account: String) -> Data?
    @discardableResult
    func writeSynchronizable(_ data: Data, account: String) -> OSStatus
    func deleteSynchronizable(account: String)
}

public final class SponsorSystemKeychainStorage: SponsorKeychainStoring, @unchecked Sendable {
    private let service: String

    public init(service: String = GoCoIdentity.keychainService(SponsorConfig.keychainServiceSuffix)) {
        self.service = service
    }

    public func readLocal(account: String) -> Data? {
        read(account: account, synchronizable: false)
    }

    @discardableResult
    public func writeLocal(_ data: Data, account: String) -> OSStatus {
        write(data, account: account, synchronizable: false)
    }

    public func deleteLocal(account: String) {
        delete(account: account, synchronizable: false)
    }

    public func readSynchronizable(account: String) -> Data? {
        read(account: account, synchronizable: true)
    }

    @discardableResult
    public func writeSynchronizable(_ data: Data, account: String) -> OSStatus {
        write(data, account: account, synchronizable: true)
    }

    public func deleteSynchronizable(account: String) {
        delete(account: account, synchronizable: true)
    }

    private func baseQuery(account: String, synchronizable: Bool) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: synchronizable ? kCFBooleanTrue as Any : kCFBooleanFalse as Any,
        ]
    }

    private func read(account: String, synchronizable: Bool) -> Data? {
        var query = baseQuery(account: account, synchronizable: synchronizable)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        // Unsigned CLI test runners return errSecMissingEntitlement (-34018); fail cleanly.
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    private func write(_ data: Data, account: String, synchronizable: Bool) -> OSStatus {
        var query = baseQuery(account: account, synchronizable: synchronizable)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = synchronizable
                ? kSecAttrAccessibleAfterFirstUnlock
                : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(query as CFDictionary, nil)
        }
        return status
    }

    private func delete(account: String, synchronizable: Bool) {
        let query = baseQuery(account: account, synchronizable: synchronizable)
        _ = SecItemDelete(query as CFDictionary)
    }
}

protocol SponsorStateStoring: Sendable {
    func load() -> SponsorCachedState
    func save(_ state: SponsorCachedState)
}

final class SponsorFileStateStore: SponsorStateStoring, @unchecked Sendable {
    private let directory: URL
    private let fileURL: URL
    private let lock = NSLock()

    init(directory: URL? = nil) {
        let resolved = directory ?? GoCoDirectories.applicationSupport(SponsorConfig.cacheDirectoryName)
        self.directory = resolved
        self.fileURL = resolved.appendingPathComponent(SponsorConfig.cacheFileName)
    }

    func load() -> SponsorCachedState {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL),
                  let decoded = try? JSONDecoder().decode(SponsorCachedState.self, from: data) else {
                return .empty
            }
            return decoded
        }
    }

    func save(_ state: SponsorCachedState) {
        lock.withLock {
            guard let data = try? JSONEncoder().encode(state) else { return }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var backupURL = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? backupURL.setResourceValues(values)
                #if os(iOS) || os(watchOS)
                try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                #else
                try data.write(to: fileURL, options: .atomic)
                #endif
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            } catch {
                // Non-fatal: keep in-memory state intact.
            }
        }
    }
}
