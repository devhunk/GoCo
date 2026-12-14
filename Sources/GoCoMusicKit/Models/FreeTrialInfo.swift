import Foundation

 public struct FreeTrialInfo: Codable, Hashable {
     public let start: Int?
     public let end: Int?
}

// MARK: - Cloud disk

/// A cloud-disk entry. The real payload nests metadata under `privateCloud`
/// and the playable track under `simpleSong`; older docs show flat fields,
/// so both shapes are tolerated.
