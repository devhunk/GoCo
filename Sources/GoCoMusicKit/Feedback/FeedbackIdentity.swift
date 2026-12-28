import CryptoKit
import Foundation

public struct FeedbackDeviceIdentity: Sendable, Equatable {
    public let deviceID: String
    public let token: String

    init(secret: Data) {
        deviceID = SHA256.hash(data: secret).map { String(format: "%02x", $0) }.joined()
        token = secret.map { String(format: "%02x", $0) }.joined()
    }

    public init?(token: String) {
        guard token.count == 64 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(32)
        var index = token.startIndex
        while index < token.endIndex {
            let next = token.index(index, offsetBy: 2)
            guard let byte = UInt8(token[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(secret: Data(bytes))
    }
}

public enum FeedbackIdentityError: LocalizedError, Sendable {
    case unavailable

    public var errorDescription: String? {
        "无法读取或保存本机反馈凭据，请重试"
    }
}

public actor FeedbackDeviceIdentityStore {
    public static let shared = FeedbackDeviceIdentityStore()

    private let directory: URL
    private var cached: FeedbackDeviceIdentity?

    public init(directory: URL? = nil) {
        self.directory = directory ?? GoCoDirectories.applicationSupport("FeedbackDevice")
    }

    public func identity() throws -> FeedbackDeviceIdentity {
        if let cached { return cached }

        let file = directory.appendingPathComponent("credential")
        let secret: Data
        do {
            secret = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            try createDirectoryIfNeeded()
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var backupURL = directory
            try? backupURL.setResourceValues(values)

            secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            do {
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
                throw FeedbackIdentityError.unavailable
            }
        } catch {
            throw FeedbackIdentityError.unavailable
        }

        guard secret.count == 32 else {
            throw FeedbackIdentityError.unavailable
        }
        let identity = FeedbackDeviceIdentity(secret: secret)
        cached = identity
        return identity
    }

    public func existingIdentity() -> FeedbackDeviceIdentity? {
        if let cached { return cached }
        let file = directory.appendingPathComponent("credential")
        guard let secret = try? Data(contentsOf: file), secret.count == 32 else {
            return nil
        }
        let identity = FeedbackDeviceIdentity(secret: secret)
        cached = identity
        return identity
    }

    public func adopt(token: String, deviceID expectedDeviceID: String) throws {
        guard let identity = FeedbackDeviceIdentity(token: token),
              identity.deviceID == expectedDeviceID else {
            throw FeedbackIdentityError.unavailable
        }
        try createDirectoryIfNeeded()
        let file = directory.appendingPathComponent("credential")
        let secret = Data(hexString: token)
        do {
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
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = directory
            try? folder.setResourceValues(values)
            cached = identity
        } catch {
            throw FeedbackIdentityError.unavailable
        }
    }

    private func createDirectoryIfNeeded() throws {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        } catch {
            throw FeedbackIdentityError.unavailable
        }
    }
}

private extension Data {
    init(hexString: String) {
        var data = Data()
        data.reserveCapacity(hexString.count / 2)
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            if let byte = UInt8(hexString[index..<next], radix: 16) {
                data.append(byte)
            }
            index = next
        }
        self = data
    }
}
