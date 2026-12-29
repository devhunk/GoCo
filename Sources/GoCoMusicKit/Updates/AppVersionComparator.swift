import Foundation

/// SemVer 2.0.0 comparator for GoCo app versions (available on all Apple platforms).
public struct AppSemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        guard !text.isEmpty else { return nil }

        // Strip build metadata (+...).
        let withoutBuild = text.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
        guard !withoutBuild.isEmpty else { return nil }

        let segments = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreText = String(segments[0])
        let coreParts = coreText.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(coreParts.count) else { return nil }

        var numericParts: [Int] = []
        numericParts.reserveCapacity(3)
        for part in coreParts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int(part), number >= 0 else {
                return nil
            }
            numericParts.append(number)
        }
        if numericParts.count == 2 {
            numericParts.append(0)
        }

        var prereleaseIdentifiers: [String] = []
        if segments.count == 2 {
            let preText = String(segments[1])
            guard !preText.isEmpty else { return nil }
            let rawIdentifiers = preText.split(separator: ".", omittingEmptySubsequences: false)
            guard !rawIdentifiers.isEmpty else { return nil }
            for identifier in rawIdentifiers {
                guard !identifier.isEmpty, identifier.allSatisfy({
                    $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-")
                }) else {
                    return nil
                }
                prereleaseIdentifiers.append(String(identifier))
            }
        }

        self.major = numericParts[0]
        self.minor = numericParts[1]
        self.patch = numericParts[2]
        self.prerelease = prereleaseIdentifiers
    }

    public var description: String {
        let base = "\(major).\(minor).\(patch)"
        if prerelease.isEmpty {
            return base
        }
        return "\(base)-\(prerelease.joined(separator: "."))"
    }

    public static func < (lhs: AppSemanticVersion, rhs: AppSemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        let count = min(lhs.prerelease.count, rhs.prerelease.count)
        for index in 0..<count {
            let left = lhs.prerelease[index]
            let right = rhs.prerelease[index]
            if left == right { continue }

            let leftIsNumeric = isAllASCIIDigits(left)
            let rightIsNumeric = isAllASCIIDigits(right)
            if leftIsNumeric && rightIsNumeric {
                return compareNumericStrings(left, right)
            }
            if leftIsNumeric != rightIsNumeric {
                return leftIsNumeric
            }
            return left < right
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    public static func isRemoteNewer(_ remote: String, than local: String) -> Bool {
        guard let remoteVersion = AppSemanticVersion(remote),
              let localVersion = AppSemanticVersion(local) else {
            return false
        }
        return remoteVersion > localVersion
    }

    private static func isAllASCIIDigits(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func compareNumericStrings(_ lhs: String, _ rhs: String) -> Bool {
        let trimmedLeft = lhs.drop(while: { $0 == "0" })
        let trimmedRight = rhs.drop(while: { $0 == "0" })
        let normLeft = trimmedLeft.isEmpty ? "0" : String(trimmedLeft)
        let normRight = trimmedRight.isEmpty ? "0" : String(trimmedRight)
        if normLeft.count != normRight.count {
            return normLeft.count < normRight.count
        }
        return normLeft < normRight
    }
}
