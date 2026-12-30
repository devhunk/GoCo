import CryptoKit
import Foundation

public enum TelemetryIdentityError: LocalizedError, Sendable {
    case unavailable

    public var errorDescription: String? {
        "无法读取或保存本机匿名统计标识"
    }
}

/// Generates and stores the isolated telemetry install identifier under
/// `Application Support/<namespace>/Telemetry/install-id`.
/// Deliberately separate from `FeedbackDeviceIdentityStore`.
public actor TelemetryIdentityStore {
    public static let shared = TelemetryIdentityStore()
    public static let directoryName = "Telemetry"
    public static let fileName = "install-id"

    private let directory: URL
    private var cachedInstallID: String?

    public init(directory: URL? = nil) {
        self.directory = directory ?? GoCoDirectories.applicationSupport(Self.directoryName)
    }

    public func installID() throws -> String {
        if let cachedInstallID {
            return cachedInstallID
        }

        let file = directory.appendingPathComponent(Self.fileName)
        let secret: Data
        do {
            secret = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let generated = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try persist(secret: generated, to: file)
            secret = generated
        } catch {
            throw TelemetryIdentityError.unavailable
        }

        guard secret.count == 32 else {
            let generated = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try persist(secret: generated, to: file)
            let derived = Self.deriveInstallID(from: generated)
            cachedInstallID = derived
            return derived
        }

        let derived = Self.deriveInstallID(from: secret)
        cachedInstallID = derived
        return derived
    }

    public func existingInstallID() -> String? {
        if let cachedInstallID {
            return cachedInstallID
        }
        let file = directory.appendingPathComponent(Self.fileName)
        guard let secret = try? Data(contentsOf: file), secret.count == 32 else {
            return nil
        }
        let derived = Self.deriveInstallID(from: secret)
        cachedInstallID = derived
        return derived
    }

    public func reset() throws {
        cachedInstallID = nil
        let file = directory.appendingPathComponent(Self.fileName)
        do {
            try FileManager.default.removeItem(at: file)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            throw TelemetryIdentityError.unavailable
        }
    }

    private func persist(secret: Data, to file: URL) throws {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var backupURL = directory
            try? backupURL.setResourceValues(values)

            #if os(iOS) || os(watchOS)
            try secret.write(
                to: file,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
            #else
            try secret.write(to: file, options: .atomic)
            #endif
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: file.path
            )
        } catch {
            throw TelemetryIdentityError.unavailable
        }
    }

    private static func deriveInstallID(from secret: Data) -> String {
        SHA256.hash(data: secret).map { String(format: "%02x", $0) }.joined()
    }
}
