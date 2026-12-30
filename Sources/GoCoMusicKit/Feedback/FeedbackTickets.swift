import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum FeedbackTicketStatus: String, Codable, CaseIterable, Sendable {
    case triage
    case inProgress = "in_progress"
    case blocked
    case resolved
    case closed
    case unknown

    public var title: String {
        switch self {
        case .triage: return "已收到"
        case .inProgress: return "处理中"
        case .blocked: return "需补充信息"
        case .resolved: return "已解决"
        case .closed: return "已关闭"
        case .unknown: return "处理跟进中"
        }
    }

    public var systemImage: String {
        switch self {
        case .triage: return "tray.and.arrow.down"
        case .inProgress: return "wrench.and.screwdriver"
        case .blocked: return "questionmark.bubble"
        case .resolved: return "checkmark.seal"
        case .closed: return "xmark.circle"
        case .unknown: return "clock"
        }
    }
}

public struct FeedbackEnvironmentSnapshot: Codable, Hashable, Sendable {
    public let platform: String
    public let appVersion: String
    public let appBuild: String
    public let gitCommitHash: String
    public let distributionChannel: String
    public let osVersion: String
    public let deviceModel: String
    public let localeIdentifier: String
    public let timezoneIdentifier: String

    public init(
        platform: String,
        appVersion: String,
        appBuild: String,
        gitCommitHash: String,
        distributionChannel: String = "",
        osVersion: String,
        deviceModel: String,
        localeIdentifier: String,
        timezoneIdentifier: String
    ) {
        self.platform = platform
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.gitCommitHash = gitCommitHash
        self.distributionChannel = distributionChannel
        self.osVersion = osVersion
        self.deviceModel = deviceModel
        self.localeIdentifier = localeIdentifier
        self.timezoneIdentifier = timezoneIdentifier
    }
}

public enum FeedbackEnvironmentCollector {
    public static func collectSnapshot(
        bundle: Bundle = .main,
        platform: FeedbackPlatform = .current
    ) -> FeedbackEnvironmentSnapshot {
        let about = AppAboutInfo(bundle: bundle)
        return FeedbackEnvironmentSnapshot(
            platform: platform.rawValue,
            appVersion: about.version,
            appBuild: about.build,
            gitCommitHash: about.commit ?? "Unknown",
            distributionChannel: distributionChannel(bundle: bundle),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            deviceModel: deviceModelIdentifier(),
            localeIdentifier: Locale.current.identifier,
            timezoneIdentifier: TimeZone.current.identifier
        )
    }

    public static func collectMinimalLogs(
        bundle: Bundle = .main,
        extra: [String: String] = [:]
    ) -> [String] {
        let snapshot = collectSnapshot(bundle: bundle)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var lines = [
            "timestamp=\(formatter.string(from: Date()))",
            "platform=\(snapshot.platform)",
            "app_version=\(snapshot.appVersion)(\(snapshot.appBuild))",
            "os=\(snapshot.osVersion)",
            "device=\(snapshot.deviceModel)",
        ]
        for key in extra.keys.sorted() {
            if let value = extra[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                lines.append("\(key)=\(value)")
            }
        }
        return lines
    }

    public static func distributionChannel(bundle: Bundle = .main) -> String {
        #if DEBUG
        return "debug"
        #elseif os(macOS)
        return "unknown"
        #else
        return resolveReceiptChannel(receiptURL: bundle.appStoreReceiptURL)
        #endif
    }

    static func resolveReceiptChannel(
        receiptURL: URL?,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> String {
        guard let receiptURL, fileExists(receiptURL.path) else {
            return "unknown"
        }
        let receipt = receiptURL.lastPathComponent.lowercased()
        if receipt == "sandboxreceipt" { return "testflight" }
        if receipt == "receipt" { return "appstore" }
        return "unknown"
    }

    private static func deviceModelIdentifier() -> String {
        #if canImport(Darwin)
        var size: size_t = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else {
            return "unknown"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &buffer, &size, nil, 0) == 0 else {
            return "unknown"
        }
        let machine = String(cString: buffer)
        if machine == "x86_64" || machine == "arm64",
           let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"],
           !simulated.isEmpty {
            return "\(simulated) (Simulator)"
        }
        return machine.isEmpty ? "unknown" : machine
        #else
        return "unknown"
        #endif
    }
}

public struct FeedbackDraft: Codable, Hashable, Sendable {
    public var category: FeedbackCategory
    public var title: String
    public var detail: String
    public var reproductionSteps: String?
    public var expectedBehavior: String?
    public var actualBehavior: String?
    public var extraContext: String?

    public init(
        category: FeedbackCategory,
        title: String = "",
        detail: String,
        reproductionSteps: String? = nil,
        expectedBehavior: String? = nil,
        actualBehavior: String? = nil,
        extraContext: String? = nil
    ) {
        self.category = category
        self.title = title
        self.detail = detail
        self.reproductionSteps = reproductionSteps
        self.expectedBehavior = expectedBehavior
        self.actualBehavior = actualBehavior
        self.extraContext = extraContext
    }

    public var submissionType: String {
        category == .suggestion ? "suggestion" : "bug"
    }

    public var sanitizedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var sanitizedDetail: String {
        detail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isValid: Bool {
        !sanitizedDetail.isEmpty
    }

    public func withResolvedTitle() -> FeedbackDraft {
        guard sanitizedTitle.isEmpty, !sanitizedDetail.isEmpty else { return self }
        var resolved = self
        let firstLine = sanitizedDetail
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        resolved.title = firstLine.isEmpty ? category.title : String(firstLine.prefix(48))
        return resolved
    }
}

public struct FeedbackComment: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let author: String
    public let body: String
    public let createdAt: Date
    public let isDeveloper: Bool

    public init(
        id: String,
        author: String,
        body: String,
        createdAt: Date,
        isDeveloper: Bool
    ) {
        self.id = id
        self.author = author
        self.body = body
        self.createdAt = createdAt
        self.isDeveloper = isDeveloper
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case author
        case body
        case createdAt = "created_at"
        case isDeveloper = "is_developer"
    }
}

public struct FeedbackReferencedCommit: Codable, Hashable, Sendable {
    public let sha: String
    public let shortSHA: String
    public let messageHeadline: String
    public let message: String
    public let htmlURL: URL?
    public let committedAt: Date?
    public let verified: Bool

    public init(
        sha: String,
        shortSHA: String,
        messageHeadline: String,
        message: String,
        htmlURL: URL?,
        committedAt: Date?,
        verified: Bool
    ) {
        self.sha = sha
        self.shortSHA = shortSHA
        self.messageHeadline = messageHeadline
        self.message = message
        self.htmlURL = htmlURL
        self.committedAt = committedAt
        self.verified = verified
    }

    private enum CodingKeys: String, CodingKey {
        case sha
        case shortSHA = "short_sha"
        case messageHeadline = "message_headline"
        case message
        case htmlURL = "html_url"
        case committedAt = "committed_at"
        case verified
    }

    public var displaySHA: String {
        shortSHA.isEmpty ? String(sha.prefix(7)) : shortSHA
    }
}

public enum FeedbackTimelineEventKind: String, Codable, Sendable {
    case comment
    case referencedCommit = "referenced_commit"
}

public enum FeedbackTimelineEvent: Codable, Hashable, Identifiable, Sendable {
    case comment(FeedbackComment)
    case referencedCommit(id: String, actor: String, createdAt: Date, commit: FeedbackReferencedCommit)

    public var id: String {
        switch self {
        case .comment(let comment): return "comment-\(comment.id)"
        case .referencedCommit(let id, _, _, _): return "referenced-\(id)"
        }
    }

    public var createdAt: Date {
        switch self {
        case .comment(let comment): return comment.createdAt
        case .referencedCommit(_, _, let createdAt, _): return createdAt
        }
    }
}

public struct FeedbackStatusSnapshot: Codable, Hashable, Sendable {
    public let issueNumber: Int
    public let title: String
    public let status: FeedbackTicketStatus
    public let labels: [String]
    public let updatedAt: Date
    public let publicURL: URL?
    public let isClosed: Bool
    public let comments: [FeedbackComment]
    public let timelineEvents: [FeedbackTimelineEvent]

    public init(
        issueNumber: Int,
        title: String,
        status: FeedbackTicketStatus,
        labels: [String],
        updatedAt: Date,
        publicURL: URL?,
        isClosed: Bool,
        comments: [FeedbackComment],
        timelineEvents: [FeedbackTimelineEvent] = []
    ) {
        self.issueNumber = issueNumber
        self.title = title
        self.status = status
        self.labels = labels
        self.updatedAt = updatedAt
        self.publicURL = publicURL
        self.isClosed = isClosed
        self.comments = comments
        self.timelineEvents = timelineEvents.isEmpty
            ? comments.map(FeedbackTimelineEvent.comment)
            : timelineEvents
    }
}

public struct FeedbackTicket: Codable, Hashable, Identifiable, Sendable {
    public var id: String { String(issueNumber) }
    public var issueNumber: Int
    public var ticketToken: String
    public var category: FeedbackCategory
    public var title: String
    public var createdAt: Date
    public var lastKnownStatus: FeedbackTicketStatus
    public var lastCheckedAt: Date?
    public var lastKnownUpdatedAt: Date?
    public var publicURL: URL?
    public var submittedTitle: String?
    public var submittedDetail: String?
    public var submittedReproductionSteps: String?
    public var submittedExpectedBehavior: String?
    public var submittedActualBehavior: String?
    public var submittedExtraContext: String?
    public var lastKnownCommentCount: Int?
    public var lastKnownDeveloperCommentID: String?
    public var lastKnownDeveloperCommentAt: Date?
    public var lastKnownReferencedCommitIDs: [String]?

    public init(
        issueNumber: Int,
        ticketToken: String,
        category: FeedbackCategory,
        title: String,
        createdAt: Date,
        lastKnownStatus: FeedbackTicketStatus,
        lastCheckedAt: Date? = nil,
        lastKnownUpdatedAt: Date? = nil,
        publicURL: URL? = nil,
        submittedTitle: String? = nil,
        submittedDetail: String? = nil,
        submittedReproductionSteps: String? = nil,
        submittedExpectedBehavior: String? = nil,
        submittedActualBehavior: String? = nil,
        submittedExtraContext: String? = nil,
        lastKnownCommentCount: Int? = nil,
        lastKnownDeveloperCommentID: String? = nil,
        lastKnownDeveloperCommentAt: Date? = nil,
        lastKnownReferencedCommitIDs: [String]? = nil
    ) {
        self.issueNumber = issueNumber
        self.ticketToken = ticketToken
        self.category = category
        self.title = title
        self.createdAt = createdAt
        self.lastKnownStatus = lastKnownStatus
        self.lastCheckedAt = lastCheckedAt
        self.lastKnownUpdatedAt = lastKnownUpdatedAt
        self.publicURL = publicURL
        self.submittedTitle = submittedTitle
        self.submittedDetail = submittedDetail
        self.submittedReproductionSteps = submittedReproductionSteps
        self.submittedExpectedBehavior = submittedExpectedBehavior
        self.submittedActualBehavior = submittedActualBehavior
        self.submittedExtraContext = submittedExtraContext
        self.lastKnownCommentCount = lastKnownCommentCount
        self.lastKnownDeveloperCommentID = lastKnownDeveloperCommentID
        self.lastKnownDeveloperCommentAt = lastKnownDeveloperCommentAt
        self.lastKnownReferencedCommitIDs = lastKnownReferencedCommitIDs
    }

    public func merged(with snapshot: FeedbackStatusSnapshot, checkedAt: Date = Date()) -> FeedbackTicket {
        var updated = self
        updated.title = snapshot.title
        updated.lastKnownStatus = snapshot.status
        updated.lastCheckedAt = checkedAt
        updated.lastKnownUpdatedAt = snapshot.updatedAt
        updated.publicURL = snapshot.publicURL
        updated.lastKnownCommentCount = snapshot.comments.count
        let referencedIDs = snapshot.timelineEvents.compactMap { event -> String? in
            guard case .referencedCommit = event else { return nil }
            return event.id
        }
        updated.lastKnownReferencedCommitIDs = Array(
            Set((lastKnownReferencedCommitIDs ?? []) + referencedIDs)
        ).sorted()
        if let latest = snapshot.comments
            .filter(\.isDeveloper)
            .max(by: { lhs, rhs in
                lhs.createdAt == rhs.createdAt ? lhs.id < rhs.id : lhs.createdAt < rhs.createdAt
            }) {
            updated.lastKnownDeveloperCommentID = latest.id
            updated.lastKnownDeveloperCommentAt = latest.createdAt
        } else {
            updated.lastKnownDeveloperCommentID = nil
            updated.lastKnownDeveloperCommentAt = nil
        }
        return updated
    }
}

public enum FeedbackStatusMapper {
    public static func map(serverStatus: String?, labels: [String], isClosed: Bool) -> FeedbackTicketStatus {
        let normalized = serverStatus?
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if isClosed || normalized == "closed" { return .closed }

        let lowered = labels.map { $0.lowercased() }
        if lowered.contains("status/triage") { return .triage }
        if lowered.contains("status/in-progress") { return .inProgress }
        if lowered.contains("status/blocked") { return .blocked }
        if lowered.contains("status/resolved") { return .resolved }

        switch normalized {
        case "triage": return .triage
        case "in_progress", "in-progress", "processing", "open": return .inProgress
        case "blocked": return .blocked
        case "resolved", "done": return .resolved
        default: return .unknown
        }
    }
}

public enum FeedbackLabelFilter {
    private static let hiddenPrefixes = ["internal/", "security/", "meta/", "source/"]

    public static func visibleLabels(from labels: [String]) -> [String] {
        labels.filter { label in
            let normalized = label.lowercased()
            return !hiddenPrefixes.contains { normalized.hasPrefix($0) }
        }
    }
}

public enum FeedbackTextSanitizer {
    private static let rules: [(String, String)] = [
        (#"(?i)(authorization\s*:\s*bearer\s+)[^\s]+"#, "$1***"),
        (#"(?i)(api[_-]?key\s*[=:]\s*)[^\s\",]+"#, "$1***"),
        (#"(?i)sk-[A-Za-z0-9]{12,}"#, "***"),
        (#"(?i)(x-api-key\s*:\s*)[^\s\",]+"#, "$1***"),
        (#"(?i)(token\s*[=:]\s*)[^\s\",]+"#, "$1***"),
    ]

    public static func redact(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        var output = raw
        for (pattern, template) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: template)
        }
        return output
    }
}

public enum FeedbackDateCodec {
    private static let lock = NSLock()
    private static let withFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let withoutFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public static func decode(_ string: String) -> Date? {
        lock.withLock {
            withFractional.date(from: string) ?? withoutFractional.date(from: string)
        }
    }

    public static func encode(_ date: Date) -> String {
        lock.withLock {
            withFractional.string(from: date)
        }
    }

    public static func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            guard let date = decode(value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date: \(value)")
            }
            return date
        }
        return decoder
    }

    public static func makeJSONEncoder(prettyPrinted: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(encode(date))
        }
        return encoder
    }
}

public enum FeedbackSignature {
    public static func bodyHashHex(_ body: Data) -> String {
        SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
    }

    public static func hmacSHA256Hex(message: String, secret: String) -> String {
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
        return Data(mac).map { String(format: "%02x", $0) }.joined()
    }
}

public struct FeedbackPoWSolution: Sendable {
    public let nonce: String
    public let hashHex: String
    public let bits: Int
}

public enum FeedbackProofOfWork {
    public static func solve(
        method: String,
        path: String,
        timestamp: String,
        bodyHashHex: String,
        challengeID: String,
        powSalt: String,
        bits: Int,
        maxIterations: Int = 4_000_000
    ) -> FeedbackPoWSolution? {
        guard bits > 0, maxIterations > 0 else { return nil }
        let upperMethod = method.uppercased()
        for counter in 0..<maxIterations {
            let nonce = String(counter, radix: 16, uppercase: false)
            let message = [
                upperMethod,
                path,
                timestamp,
                bodyHashHex,
                challengeID,
                powSalt,
                nonce,
            ].joined(separator: "\n")
            let digest = SHA256.hash(data: Data(message.utf8))
            if hasLeadingZeroBits(digest: digest, bits: bits) {
                let hash = digest.map { String(format: "%02x", $0) }.joined()
                return FeedbackPoWSolution(nonce: nonce, hashHex: hash, bits: bits)
            }
        }
        return nil
    }

    private static func hasLeadingZeroBits(digest: SHA256.Digest, bits: Int) -> Bool {
        var remaining = bits
        for byte in digest {
            if remaining <= 0 { return true }
            if remaining >= 8 {
                if byte != 0 { return false }
                remaining -= 8
            } else {
                let mask = UInt8(0xFF) << UInt8(8 - remaining)
                return (byte & mask) == 0
            }
        }
        return remaining <= 0
    }
}

public struct FeedbackSurveyOption: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let description: String?

    public init(id: String, label: String, description: String? = nil) {
        self.id = id
        self.label = label
        self.description = description
    }
}

public struct FeedbackSurveyQuestion: Codable, Hashable, Identifiable, Sendable {
    public enum QuestionType: String, Codable, Sendable {
        case singleSelect = "single_select"
        case multiSelect = "multi_select"
        case text
    }

    public let id: String
    public let question: String
    public let type: QuestionType
    public let required: Bool
    public let allowOther: Bool
    public let options: [FeedbackSurveyOption]

    public init(
        id: String,
        question: String,
        type: QuestionType,
        required: Bool,
        allowOther: Bool = false,
        options: [FeedbackSurveyOption] = []
    ) {
        self.id = id
        self.question = question
        self.type = type
        self.required = required
        self.allowOther = allowOther
        self.options = options
    }

    private enum CodingKeys: String, CodingKey {
        case id, question, type, required
        case allowOther = "allow_other"
        case options
    }
}

public struct FeedbackDeviceMessage: Codable, Hashable, Identifiable, Sendable {
    public let key: String
    public let title: String
    public let description: String
    public let questions: [FeedbackSurveyQuestion]

    public var id: String { key }

    public init(
        key: String,
        title: String,
        description: String = "",
        questions: [FeedbackSurveyQuestion] = []
    ) {
        self.key = key
        self.title = title
        self.description = description
        self.questions = questions
    }
}

public struct FeedbackDeviceMessageAnswer: Codable, Equatable, Sendable {
    public let questionID: String
    public let selectedOptionIDs: [String]
    public let otherText: String?

    public init(questionID: String, selectedOptionIDs: [String], otherText: String?) {
        self.questionID = questionID
        self.selectedOptionIDs = selectedOptionIDs
        self.otherText = otherText
    }

    private enum CodingKeys: String, CodingKey {
        case questionID = "question_id"
        case selectedOptionIDs = "selected_option_ids"
        case otherText = "other_text"
    }
}
