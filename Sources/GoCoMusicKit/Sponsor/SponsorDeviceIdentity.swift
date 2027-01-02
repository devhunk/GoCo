import CryptoKit
import Foundation

/// Persists:
/// - A random 32-byte device secret in non-synchronizable local Keychain
///   (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) so uninstall/reinstall keeps
///   the same 64-hex `device_id`.
/// - Sponsor session (`subscriber_id` + `session_token`) and `trial_claimed` flag in
///   synchronizable iCloud Keychain (`kSecAttrSynchronizable = true`).
public final class SponsorDeviceIdentity: @unchecked Sendable {
    public static let shared = SponsorDeviceIdentity()

    private let storage: any SponsorKeychainStoring
    private let lock = NSLock()
    private var cachedDeviceID: String?
    private var cachedSession: SponsorSession?
    private var hasLoadedSession = false
    private var cachedTrialClaimed: Bool?

    public init(storage: any SponsorKeychainStoring = SponsorSystemKeychainStorage()) {
        self.storage = storage
    }

    public func deviceID() -> String {
        lock.withLock {
            if let cachedDeviceID { return cachedDeviceID }
            if let existing = storage.readLocal(account: SponsorConfig.keychainLocalDeviceAccount),
               existing.count == 32 {
                let derived = Self.deriveDeviceID(from: existing)
                cachedDeviceID = derived
                return derived
            }
            let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            // Ignore errSecMissingEntitlement (-34018) on unsigned CLI tests; cache keeps ID stable per run.
            _ = storage.writeLocal(secret, account: SponsorConfig.keychainLocalDeviceAccount)
            let derived = Self.deriveDeviceID(from: secret)
            cachedDeviceID = derived
            return derived
        }
    }

    public func loadSession() -> SponsorSession? {
        lock.withLock {
            if let data = storage.readSynchronizable(account: SponsorConfig.keychainSessionAccount),
               let session = try? JSONDecoder().decode(SponsorSession.self, from: data),
               !session.subscriberID.isEmpty,
               !session.sessionToken.isEmpty {
                cachedSession = session
                hasLoadedSession = true
                return session
            }
            if hasLoadedSession { return cachedSession }
            return nil
        }
    }

    public func saveSession(_ session: SponsorSession) {
        lock.withLock {
            cachedSession = session
            hasLoadedSession = true
            if let data = try? JSONEncoder().encode(session) {
                _ = storage.writeSynchronizable(data, account: SponsorConfig.keychainSessionAccount)
            }
        }
    }

    public func clearSession() {
        lock.withLock {
            cachedSession = nil
            hasLoadedSession = true
            storage.deleteSynchronizable(account: SponsorConfig.keychainSessionAccount)
        }
    }

    public func hasClaimedTrial() -> Bool {
        lock.withLock {
            if let data = storage.readSynchronizable(account: SponsorConfig.keychainTrialClaimedAccount),
               data == Data([1]) || String(data: data, encoding: .utf8) == "1" {
                cachedTrialClaimed = true
                return true
            }
            return cachedTrialClaimed ?? false
        }
    }

    public func markTrialClaimed() {
        lock.withLock {
            cachedTrialClaimed = true
            _ = storage.writeSynchronizable(Data("1".utf8), account: SponsorConfig.keychainTrialClaimedAccount)
        }
    }

    private static func deriveDeviceID(from secret: Data) -> String {
        SponsorHex.encode(Data(SHA256.hash(data: secret)))
    }
}
