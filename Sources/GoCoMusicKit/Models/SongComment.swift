import Foundation

 public enum SongCommentSort: String, CaseIterable {
    case hot, latest
}

 public struct SongComment: Decodable, Identifiable, Equatable {
     public struct Author: Decodable, Equatable {
         public let userId: Int
         public let nickname: String
         public let avatarUrl: String?
    }

     public struct Reply: Decodable, Equatable {
         public let user: Author?
         public let content: String?
    }

     public let commentId: Int
     public let user: Author
     public let content: String
     public let time: Double
     public var likedCount: Int
     public var liked: Bool
     public let beReplied: [Reply]
     public var id: Int { commentId }
     public var date: Date { Date(timeIntervalSince1970: time / 1000) }

    private enum CodingKeys: String, CodingKey {
        case commentId, user, content, time, likedCount, liked, beReplied
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        commentId = try c.decode(Int.self, forKey: .commentId)
        user = (try? c.decode(Author.self, forKey: .user))
            ?? Author(userId: 0, nickname: String(localized: "网易云音乐用户"), avatarUrl: nil)
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        time = try c.decodeIfPresent(Double.self, forKey: .time) ?? 0
        likedCount = try c.decodeIfPresent(Int.self, forKey: .likedCount) ?? 0
        liked = try c.decodeIfPresent(Bool.self, forKey: .liked) ?? false
        beReplied = try c.decodeIfPresent([Reply].self, forKey: .beReplied) ?? []
    }
}

 public struct SongCommentsPage: Decodable {
     public let comments: [SongComment]
     public let hotComments: [SongComment]
     public let total: Int?
     public let more: Bool?
     public let hasMore: Bool?

    private enum CodingKeys: String, CodingKey { case comments, hotComments, total, more, hasMore }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        comments = try c.decodeIfPresent([SongComment].self, forKey: .comments) ?? []
        hotComments = try c.decodeIfPresent([SongComment].self, forKey: .hotComments) ?? []
        total = try c.decodeIfPresent(Int.self, forKey: .total)
        more = try c.decodeIfPresent(Bool.self, forKey: .more)
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore)
    }

     public func items(for sort: SongCommentSort) -> [SongComment] {
        sort == .hot ? hotComments : comments
    }
}
