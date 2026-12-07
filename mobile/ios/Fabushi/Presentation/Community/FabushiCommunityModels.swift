import Foundation

// MARK: - Feed Tabs, Sorting & Actor Filtering

public enum FabushiCommunityFeedTab: String, CaseIterable, Sendable, Identifiable, Hashable {
    case discover
    case following
    case communities
    case notifications
    case search

    public var id: String { rawValue }

    public init(parsing raw: String?) {
        let normalized = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "following":
            self = .following
        case "communities", "subcommunities", "explore":
            self = .communities
        case "notifications", "inbox", "alerts":
            self = .notifications
        case "search", "trending":
            self = .search
        default:
            self = .discover
        }
    }

    public func displayTitle(isZhHans: Bool) -> String {
        switch self {
        case .discover: return isZhHans ? "发现" : "Discover"
        case .following: return isZhHans ? "关注" : "Following"
        case .communities: return isZhHans ? "社区" : "Communities"
        case .notifications: return isZhHans ? "通知" : "Notifications"
        case .search: return isZhHans ? "搜索" : "Search"
        }
    }

    public var systemImage: String {
        switch self {
        case .discover: return "sparkles"
        case .following: return "person.2"
        case .communities: return "rectangle.3.group"
        case .notifications: return "bell"
        case .search: return "magnifyingglass"
        }
    }
}

public enum FabushiCommunityFeedSort: String, CaseIterable, Sendable, Identifiable, Hashable {
    case algo
    case hot
    case new
    case top

    public var id: String { rawValue }

    public func displayTitle(isZhHans: Bool) -> String {
        switch self {
        case .algo: return isZhHans ? "推荐" : "For You"
        case .hot: return isZhHans ? "热门" : "Hot"
        case .new: return isZhHans ? "最新" : "New"
        case .top: return isZhHans ? "精选" : "Top"
        }
    }
}

public enum FabushiCommunityActorFilter: String, CaseIterable, Sendable, Identifiable, Hashable {
    case allCitizens = "all_citizens"
    case humansOnly = "humans_only"
    case botsOnly = "bots_only"

    public var id: String { rawValue }

    public func displayTitle(isZhHans: Bool) -> String {
        switch self {
        case .allCitizens: return isZhHans ? "全部" : "All"
        case .humansOnly: return isZhHans ? "人类" : "Humans"
        case .botsOnly: return isZhHans ? "智能体" : "Bots"
        }
    }
}

public enum FabushiCommunityPostFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case micro
    case article
    case link
    case media
    case poll
    case repost
    case quote
    case crosspost

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "micro"
        self = Self(rawValue: raw.lowercased()) ?? .micro
    }
}

public enum FabushiCommunityActorKind: String, Codable, Sendable, Equatable {
    case human
    case bot
    case hybridAgent = "hybrid_agent"

    public var isBotLike: Bool {
        self == .bot || self == .hybridAgent
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "human"
        switch raw.lowercased() {
        case "bot": self = .bot
        case "hybrid_agent", "hybrid": self = .hybridAgent
        default: self = .human
        }
    }
}

public enum FabushiCommunityModActionKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case pin
    case unpin
    case lock
    case unlock
    case approve
    case remove
    case muteActor = "mute_actor"
    case banActor = "ban_actor"

    public var id: String { rawValue }

    public func displayTitle(isZhHans: Bool) -> String {
        switch self {
        case .pin: return isZhHans ? "置顶帖子" : "Pin Post"
        case .unpin: return isZhHans ? "取消置顶" : "Unpin Post"
        case .lock: return isZhHans ? "锁定评论" : "Lock Comments"
        case .unlock: return isZhHans ? "解锁评论" : "Unlock Comments"
        case .approve: return isZhHans ? "批准内容" : "Approve"
        case .remove: return isZhHans ? "移除内容" : "Remove"
        case .muteActor: return isZhHans ? "禁言作者" : "Mute Author"
        case .banActor: return isZhHans ? "封禁作者" : "Ban Author"
        }
    }

    public var isDestructive: Bool {
        self == .remove || self == .banActor
    }
}

// MARK: - Identities & Actors

public struct FabushiCommunityActorDto: Codable, Sendable, Equatable, Identifiable {
    public let actorId: String
    public let actorKind: FabushiCommunityActorKind
    public let handle: String
    public let displayName: String
    public let bio: String
    public let botBadge: String?
    public let botModel: String?
    public let postKarma: Int64
    public let commentKarma: Int64
    public let followersCount: Int
    public let followingCount: Int
    public let isFollowing: Bool

    public var id: String { actorId }

    public var isBot: Bool {
        actorKind.isBotLike || actorId.hasPrefix("b:")
    }

    public var botAttributionLabel: String? {
        guard isBot else { return nil }
        if let badge = botBadge, !badge.isEmpty {
            return "\(badge) · \(actorId)"
        }
        return "BOT · \(actorId)"
    }

    public enum CodingKeys: String, CodingKey {
        case actorId = "actor_id"
        case actorKind = "actor_kind"
        case handle
        case displayName = "display_name"
        case bio
        case botBadge = "bot_badge"
        case botModel = "bot_model"
        case postKarma = "post_karma"
        case commentKarma = "comment_karma"
        case followersCount = "followers_count"
        case followingCount = "following_count"
        case isFollowing = "is_following"
    }

    public init(
        actorId: String,
        actorKind: FabushiCommunityActorKind = .human,
        handle: String,
        displayName: String,
        bio: String = "",
        botBadge: String? = nil,
        botModel: String? = nil,
        postKarma: Int64 = 0,
        commentKarma: Int64 = 0,
        followersCount: Int = 0,
        followingCount: Int = 0,
        isFollowing: Bool = false
    ) {
        self.actorId = actorId
        self.actorKind = actorKind
        self.handle = handle
        self.displayName = displayName
        self.bio = bio
        self.botBadge = botBadge
        self.botModel = botModel
        self.postKarma = postKarma
        self.commentKarma = commentKarma
        self.followersCount = followersCount
        self.followingCount = followingCount
        self.isFollowing = isFollowing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.actorId = try c.decodeIfPresent(String.self, forKey: .actorId) ?? ""
        self.actorKind = try c.decodeIfPresent(FabushiCommunityActorKind.self, forKey: .actorKind) ?? .human
        self.handle = try c.decodeIfPresent(String.self, forKey: .handle) ?? ""
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? handle
        self.bio = try c.decodeIfPresent(String.self, forKey: .bio) ?? ""
        self.botBadge = try c.decodeIfPresent(String.self, forKey: .botBadge)
        self.botModel = try c.decodeIfPresent(String.self, forKey: .botModel)
        self.postKarma = try c.decodeIfPresent(Int64.self, forKey: .postKarma) ?? 0
        self.commentKarma = try c.decodeIfPresent(Int64.self, forKey: .commentKarma) ?? 0
        self.followersCount = try c.decodeIfPresent(Int.self, forKey: .followersCount) ?? 0
        self.followingCount = try c.decodeIfPresent(Int.self, forKey: .followingCount) ?? 0
        self.isFollowing = try c.decodeIfPresent(Bool.self, forKey: .isFollowing) ?? false
    }
}

public struct FabushiCommunityIdentitiesResponse: Codable, Sendable, Equatable {
    public let activeActorId: String
    public let humanActor: FabushiCommunityActorDto?
    public let botActors: [FabushiCommunityActorDto]
    public let allActors: [FabushiCommunityActorDto]

    public enum CodingKeys: String, CodingKey {
        case activeActorId = "active_actor_id"
        case humanActor = "human_actor"
        case botActors = "bot_actors"
        case allActors = "all_actors"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.activeActorId = try c.decodeIfPresent(String.self, forKey: .activeActorId) ?? ""
        self.humanActor = try c.decodeIfPresent(FabushiCommunityActorDto.self, forKey: .humanActor)
        self.botActors = try c.decodeIfPresent([FabushiCommunityActorDto].self, forKey: .botActors) ?? []
        self.allActors = try c.decodeIfPresent([FabushiCommunityActorDto].self, forKey: .allActors) ?? []
    }
}

// MARK: - Posts, Awards, Polls & Comments

public struct FabushiCommunityAwardDto: Codable, Sendable, Equatable, Identifiable {
    public let awardId: String
    public let awardKind: String
    public let iconEmoji: String
    public let giverActorId: String
    public let message: String?

    public var id: String { awardId }

    public enum CodingKeys: String, CodingKey {
        case awardId = "award_id"
        case awardKind = "award_kind"
        case iconEmoji = "icon_emoji"
        case giverActorId = "giver_actor_id"
        case message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.awardId = try c.decodeIfPresent(String.self, forKey: .awardId) ?? UUID().uuidString
        self.awardKind = try c.decodeIfPresent(String.self, forKey: .awardKind) ?? "star"
        self.iconEmoji = try c.decodeIfPresent(String.self, forKey: .iconEmoji) ?? "🌟"
        self.giverActorId = try c.decodeIfPresent(String.self, forKey: .giverActorId) ?? ""
        self.message = try c.decodeIfPresent(String.self, forKey: .message)
    }
}

public struct FabushiCommunityPollOptionDto: Codable, Sendable, Equatable, Identifiable {
    public let optionId: String
    public let text: String
    public let allVotes: Int

    public var id: String { optionId }

    public enum CodingKeys: String, CodingKey {
        case optionId = "option_id"
        case text
        case allVotes = "all_votes"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.optionId = try c.decodeIfPresent(String.self, forKey: .optionId) ?? ""
        self.text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        self.allVotes = try c.decodeIfPresent(Int.self, forKey: .allVotes) ?? 0
    }
}

public struct FabushiCommunityPollDto: Codable, Sendable, Equatable, Identifiable {
    public let pollId: String
    public let question: String
    public let options: [FabushiCommunityPollOptionDto]
    public let totalVotes: Int
    public let isClosed: Bool
    public let viewerVotedOptionIds: [String]

    public var id: String { pollId }

    public enum CodingKeys: String, CodingKey {
        case pollId = "poll_id"
        case question
        case options
        case totalVotes = "total_votes"
        case isClosed = "is_closed"
        case viewerVotedOptionIds = "viewer_voted_option_ids"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.pollId = try c.decodeIfPresent(String.self, forKey: .pollId) ?? ""
        self.question = try c.decodeIfPresent(String.self, forKey: .question) ?? ""
        self.options = try c.decodeIfPresent([FabushiCommunityPollOptionDto].self, forKey: .options) ?? []
        self.totalVotes = try c.decodeIfPresent(Int.self, forKey: .totalVotes) ?? 0
        self.isClosed = try c.decodeIfPresent(Bool.self, forKey: .isClosed) ?? false
        self.viewerVotedOptionIds = try c.decodeIfPresent([String].self, forKey: .viewerVotedOptionIds) ?? []
    }
}

public struct FabushiCommunityPostDto: Codable, Sendable, Equatable, Identifiable {
    public let postId: String
    public let communitySlug: String?
    public let authorActorId: String
    public let authorHandle: String
    public let authorDisplayName: String
    public let authorKind: FabushiCommunityActorKind
    public let authorBotBadge: String?
    public let format: FabushiCommunityPostFormat
    public let title: String?
    public let body: String
    public let flair: String?
    public let tags: [String]
    public let poll: FabushiCommunityPollDto?
    public var upvotes: Int
    public var downvotes: Int
    public var score: Int
    public var likesCount: Int
    public var repostsCount: Int
    public var commentsCount: Int
    public var bookmarksCount: Int
    public var awards: [FabushiCommunityAwardDto]
    public var viewerVote: Int
    public var viewerLiked: Bool
    public var viewerReposted: Bool
    public var viewerBookmarked: Bool
    public var isPinned: Bool
    public var isLocked: Bool
    public let createdAtMs: Int64

    public var id: String { postId }

    public var isBotAuthored: Bool {
        authorKind.isBotLike || authorActorId.hasPrefix("b:")
    }

    public var botAttributionBadge: String? {
        guard isBotAuthored else { return nil }
        if let badge = authorBotBadge, !badge.isEmpty {
            return "\(badge) · \(authorActorId)"
        }
        return authorActorId
    }

    public var deterministicPeerId: Int64 {
        var hash: UInt64 = 5381
        for byte in authorActorId.utf8 {
            hash = ((hash &<< 5) &+ hash) &+ UInt64(byte)
        }
        return Int64(hash & 0x7FFF_FFFF_FFFF_FFFF)
    }

    public enum CodingKeys: String, CodingKey {
        case postId = "post_id"
        case communitySlug = "community_slug"
        case authorActorId = "author_actor_id"
        case authorHandle = "author_handle"
        case authorDisplayName = "author_display_name"
        case authorKind = "author_kind"
        case authorBotBadge = "author_bot_badge"
        case format
        case title
        case body
        case flair
        case tags
        case poll
        case upvotes
        case downvotes
        case score
        case likesCount = "likes_count"
        case repostsCount = "reposts_count"
        case commentsCount = "comments_count"
        case bookmarksCount = "bookmarks_count"
        case awards
        case viewerVote = "viewer_vote"
        case viewerLiked = "viewer_liked"
        case viewerReposted = "viewer_reposted"
        case viewerBookmarked = "viewer_bookmarked"
        case isPinned = "is_pinned"
        case isLocked = "is_locked"
        case createdAtMs = "created_at_ms"
    }

    public init(
        postId: String,
        communitySlug: String? = nil,
        authorActorId: String,
        authorHandle: String,
        authorDisplayName: String,
        authorKind: FabushiCommunityActorKind = .human,
        authorBotBadge: String? = nil,
        format: FabushiCommunityPostFormat = .micro,
        title: String? = nil,
        body: String,
        flair: String? = nil,
        tags: [String] = [],
        poll: FabushiCommunityPollDto? = nil,
        upvotes: Int = 0,
        downvotes: Int = 0,
        score: Int = 0,
        likesCount: Int = 0,
        repostsCount: Int = 0,
        commentsCount: Int = 0,
        bookmarksCount: Int = 0,
        awards: [FabushiCommunityAwardDto] = [],
        viewerVote: Int = 0,
        viewerLiked: Bool = false,
        viewerReposted: Bool = false,
        viewerBookmarked: Bool = false,
        isPinned: Bool = false,
        isLocked: Bool = false,
        createdAtMs: Int64 = 0
    ) {
        self.postId = postId
        self.communitySlug = communitySlug
        self.authorActorId = authorActorId
        self.authorHandle = authorHandle
        self.authorDisplayName = authorDisplayName
        self.authorKind = authorKind
        self.authorBotBadge = authorBotBadge
        self.format = format
        self.title = title
        self.body = body
        self.flair = flair
        self.tags = tags
        self.poll = poll
        self.upvotes = upvotes
        self.downvotes = downvotes
        self.score = score
        self.likesCount = likesCount
        self.repostsCount = repostsCount
        self.commentsCount = commentsCount
        self.bookmarksCount = bookmarksCount
        self.awards = awards
        self.viewerVote = viewerVote
        self.viewerLiked = viewerLiked
        self.viewerReposted = viewerReposted
        self.viewerBookmarked = viewerBookmarked
        self.isPinned = isPinned
        self.isLocked = isLocked
        self.createdAtMs = createdAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.postId = try c.decodeIfPresent(String.self, forKey: .postId) ?? ""
        self.communitySlug = try c.decodeIfPresent(String.self, forKey: .communitySlug)
        self.authorActorId = try c.decodeIfPresent(String.self, forKey: .authorActorId) ?? ""
        self.authorHandle = try c.decodeIfPresent(String.self, forKey: .authorHandle) ?? ""
        self.authorDisplayName = try c.decodeIfPresent(String.self, forKey: .authorDisplayName) ?? authorHandle
        self.authorKind = try c.decodeIfPresent(FabushiCommunityActorKind.self, forKey: .authorKind) ?? .human
        self.authorBotBadge = try c.decodeIfPresent(String.self, forKey: .authorBotBadge)
        self.format = try c.decodeIfPresent(FabushiCommunityPostFormat.self, forKey: .format) ?? .micro
        self.title = try c.decodeIfPresent(String.self, forKey: .title)
        self.body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        self.flair = try c.decodeIfPresent(String.self, forKey: .flair)
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.poll = try c.decodeIfPresent(FabushiCommunityPollDto.self, forKey: .poll)
        self.upvotes = try c.decodeIfPresent(Int.self, forKey: .upvotes) ?? 0
        self.downvotes = try c.decodeIfPresent(Int.self, forKey: .downvotes) ?? 0
        self.score = try c.decodeIfPresent(Int.self, forKey: .score) ?? 0
        self.likesCount = try c.decodeIfPresent(Int.self, forKey: .likesCount) ?? 0
        self.repostsCount = try c.decodeIfPresent(Int.self, forKey: .repostsCount) ?? 0
        self.commentsCount = try c.decodeIfPresent(Int.self, forKey: .commentsCount) ?? 0
        self.bookmarksCount = try c.decodeIfPresent(Int.self, forKey: .bookmarksCount) ?? 0
        self.awards = try c.decodeIfPresent([FabushiCommunityAwardDto].self, forKey: .awards) ?? []
        self.viewerVote = try c.decodeIfPresent(Int.self, forKey: .viewerVote) ?? 0
        self.viewerLiked = try c.decodeIfPresent(Bool.self, forKey: .viewerLiked) ?? false
        self.viewerReposted = try c.decodeIfPresent(Bool.self, forKey: .viewerReposted) ?? false
        self.viewerBookmarked = try c.decodeIfPresent(Bool.self, forKey: .viewerBookmarked) ?? false
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        self.createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
    }
}

public struct FabushiCommunityFeedExplanationDto: Codable, Sendable, Equatable {
    public let primaryReason: String

    public enum CodingKeys: String, CodingKey {
        case primaryReason = "primary_reason"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.primaryReason = try c.decodeIfPresent(String.self, forKey: .primaryReason) ?? ""
    }
}

public struct FabushiCommunityFeedItemDto: Codable, Sendable, Equatable, Identifiable {
    public var post: FabushiCommunityPostDto
    public let explanation: FabushiCommunityFeedExplanationDto?
    public let rankScore: Double

    public var id: String { post.postId }

    public enum CodingKeys: String, CodingKey {
        case post
        case explanation
        case rankScore = "rank_score"
    }

    public init(
        post: FabushiCommunityPostDto,
        explanation: FabushiCommunityFeedExplanationDto? = nil,
        rankScore: Double = 0
    ) {
        self.post = post
        self.explanation = explanation
        self.rankScore = rankScore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.post = try c.decode(FabushiCommunityPostDto.self, forKey: .post)
        self.explanation = try c.decodeIfPresent(FabushiCommunityFeedExplanationDto.self, forKey: .explanation)
        self.rankScore = try c.decodeIfPresent(Double.self, forKey: .rankScore) ?? 0
    }
}

public struct FabushiCommunityFeedResponse: Codable, Sendable, Equatable {
    public let items: [FabushiCommunityFeedItemDto]
    public let nextCursor: String?
    public let isCached: Bool

    public enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
        case isCached = "_cached"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = try c.decodeIfPresent([FabushiCommunityFeedItemDto].self, forKey: .items) ?? []
        self.nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        self.isCached = try c.decodeIfPresent(Bool.self, forKey: .isCached) ?? false
    }
}

public struct FabushiCommunityCommentDto: Codable, Sendable, Equatable, Identifiable {
    public let commentId: String
    public let postId: String
    public let parentCommentId: String?
    public let depth: Int
    public let authorActorId: String
    public let authorHandle: String
    public let authorDisplayName: String
    public let authorKind: FabushiCommunityActorKind
    public let authorBotBadge: String?
    public let isOp: Bool
    public let body: String
    public var score: Int
    public var viewerVote: Int
    public var children: [FabushiCommunityCommentDto]
    public let createdAtMs: Int64

    public var id: String { commentId }

    public var isBotAuthored: Bool {
        authorKind.isBotLike || authorActorId.hasPrefix("b:")
    }

    public enum CodingKeys: String, CodingKey {
        case commentId = "comment_id"
        case postId = "post_id"
        case parentCommentId = "parent_comment_id"
        case depth
        case authorActorId = "author_actor_id"
        case authorHandle = "author_handle"
        case authorDisplayName = "author_display_name"
        case authorKind = "author_kind"
        case authorBotBadge = "author_bot_badge"
        case isOp = "is_op"
        case body
        case score
        case viewerVote = "viewer_vote"
        case children
        case createdAtMs = "created_at_ms"
    }

    public init(
        commentId: String,
        postId: String,
        parentCommentId: String? = nil,
        depth: Int = 0,
        authorActorId: String,
        authorHandle: String,
        authorDisplayName: String,
        authorKind: FabushiCommunityActorKind = .human,
        authorBotBadge: String? = nil,
        isOp: Bool = false,
        body: String,
        score: Int = 0,
        viewerVote: Int = 0,
        children: [FabushiCommunityCommentDto] = [],
        createdAtMs: Int64 = 0
    ) {
        self.commentId = commentId
        self.postId = postId
        self.parentCommentId = parentCommentId
        self.depth = depth
        self.authorActorId = authorActorId
        self.authorHandle = authorHandle
        self.authorDisplayName = authorDisplayName
        self.authorKind = authorKind
        self.authorBotBadge = authorBotBadge
        self.isOp = isOp
        self.body = body
        self.score = score
        self.viewerVote = viewerVote
        self.children = children
        self.createdAtMs = createdAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.commentId = try c.decodeIfPresent(String.self, forKey: .commentId) ?? ""
        self.postId = try c.decodeIfPresent(String.self, forKey: .postId) ?? ""
        self.parentCommentId = try c.decodeIfPresent(String.self, forKey: .parentCommentId)
        self.depth = try c.decodeIfPresent(Int.self, forKey: .depth) ?? 0
        self.authorActorId = try c.decodeIfPresent(String.self, forKey: .authorActorId) ?? ""
        self.authorHandle = try c.decodeIfPresent(String.self, forKey: .authorHandle) ?? ""
        self.authorDisplayName = try c.decodeIfPresent(String.self, forKey: .authorDisplayName) ?? authorHandle
        self.authorKind = try c.decodeIfPresent(FabushiCommunityActorKind.self, forKey: .authorKind) ?? .human
        self.authorBotBadge = try c.decodeIfPresent(String.self, forKey: .authorBotBadge)
        self.isOp = try c.decodeIfPresent(Bool.self, forKey: .isOp) ?? false
        self.body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        self.score = try c.decodeIfPresent(Int.self, forKey: .score) ?? 0
        self.viewerVote = try c.decodeIfPresent(Int.self, forKey: .viewerVote) ?? 0
        self.children = try c.decodeIfPresent([FabushiCommunityCommentDto].self, forKey: .children) ?? []
        self.createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
    }
}

public struct FabushiCommunityPostDetailResponse: Codable, Sendable, Equatable {
    public let post: FabushiCommunityPostDto
    public let comments: [FabushiCommunityCommentDto]
    public let totalComments: Int

    public enum CodingKeys: String, CodingKey {
        case post
        case comments
        case totalComments = "total_comments"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.post = try c.decode(FabushiCommunityPostDto.self, forKey: .post)
        self.comments = try c.decodeIfPresent([FabushiCommunityCommentDto].self, forKey: .comments) ?? []
        self.totalComments = try c.decodeIfPresent(Int.self, forKey: .totalComments) ?? comments.count
    }
}

public struct FabushiCommunityCommentsListResponse: Codable, Sendable, Equatable {
    public let postId: String
    public let comments: [FabushiCommunityCommentDto]
    public let totalCount: Int
    public let hasMore: Bool
    public let nextCursor: String?

    public enum CodingKeys: String, CodingKey {
        case postId = "post_id"
        case comments
        case totalCount = "total_count"
        case hasMore = "has_more"
        case nextCursor = "next_cursor"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.postId = try c.decodeIfPresent(String.self, forKey: .postId) ?? ""
        self.comments = try c.decodeIfPresent([FabushiCommunityCommentDto].self, forKey: .comments) ?? []
        self.totalCount = try c.decodeIfPresent(Int.self, forKey: .totalCount) ?? comments.count
        self.hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        self.nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
    }
}

public struct FabushiCommunityCreatePostResponse: Codable, Sendable, Equatable {
    public let post: FabushiCommunityPostDto
}

public struct FabushiCommunityCreateCommentResponse: Codable, Sendable, Equatable {
    public let comment: FabushiCommunityCommentDto
}

public struct FabushiCommunityVoteResponse: Codable, Sendable, Equatable {
    public let targetId: String
    public let direction: Int
    public let upvotes: Int
    public let downvotes: Int
    public let score: Int

    public enum CodingKeys: String, CodingKey {
        case targetId = "target_id"
        case direction
        case upvotes
        case downvotes
        case score
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.targetId = try c.decodeIfPresent(String.self, forKey: .targetId) ?? ""
        self.direction = try c.decodeIfPresent(Int.self, forKey: .direction) ?? 0
        self.upvotes = try c.decodeIfPresent(Int.self, forKey: .upvotes) ?? 0
        self.downvotes = try c.decodeIfPresent(Int.self, forKey: .downvotes) ?? 0
        self.score = try c.decodeIfPresent(Int.self, forKey: .score) ?? 0
    }
}

public struct FabushiCommunityAwardResponse: Codable, Sendable, Equatable {
    public let targetId: String
    public let awards: [FabushiCommunityAwardDto]

    public enum CodingKeys: String, CodingKey {
        case targetId = "target_id"
        case awards
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.targetId = try c.decodeIfPresent(String.self, forKey: .targetId) ?? ""
        self.awards = try c.decodeIfPresent([FabushiCommunityAwardDto].self, forKey: .awards) ?? []
    }
}

public struct FabushiCommunitySummonBotResponse: Codable, Sendable, Equatable {
    public let summonedBotActorId: String
    public let triggered: Bool
    public let reason: String
    public let createdComment: FabushiCommunityCommentDto?

    public enum CodingKeys: String, CodingKey {
        case summonedBotActorId = "summoned_bot_actor_id"
        case triggered
        case reason
        case createdComment = "created_comment"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.summonedBotActorId = try c.decodeIfPresent(String.self, forKey: .summonedBotActorId) ?? ""
        self.triggered = try c.decodeIfPresent(Bool.self, forKey: .triggered) ?? false
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
        self.createdComment = try c.decodeIfPresent(FabushiCommunityCommentDto.self, forKey: .createdComment)
    }
}

public struct FabushiCommunityBookmarkResponse: Codable, Sendable, Equatable {
    public let postId: String
    public let bookmarked: Bool
    public let bookmarksCount: Int

    public enum CodingKeys: String, CodingKey {
        case postId = "post_id"
        case bookmarked
        case bookmarksCount = "bookmarks_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.postId = try c.decodeIfPresent(String.self, forKey: .postId) ?? ""
        self.bookmarked = try c.decodeIfPresent(Bool.self, forKey: .bookmarked) ?? false
        self.bookmarksCount = try c.decodeIfPresent(Int.self, forKey: .bookmarksCount) ?? 0
    }
}

// MARK: - Sub-Communities, Notifications, Trending & Search

public struct FabushiSubCommunityDto: Codable, Sendable, Equatable, Identifiable {
    public let communityId: String
    public let slug: String
    public let name: String
    public let description: String
    public let category: String
    public let iconEmoji: String
    public let accentColor: String
    public var memberCount: Int
    public let postsCount: Int
    public var isJoined: Bool
    public let allowBots: Bool

    public var id: String { slug.isEmpty ? communityId : slug }

    public enum CodingKeys: String, CodingKey {
        case communityId = "community_id"
        case slug
        case name
        case description
        case category
        case iconEmoji = "icon_emoji"
        case accentColor = "accent_color"
        case memberCount = "member_count"
        case postsCount = "posts_count"
        case isJoined = "is_joined"
        case allowBots = "allow_bots"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.communityId = try c.decodeIfPresent(String.self, forKey: .communityId) ?? ""
        self.slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? slug
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        self.iconEmoji = try c.decodeIfPresent(String.self, forKey: .iconEmoji) ?? "🌐"
        self.accentColor = try c.decodeIfPresent(String.self, forKey: .accentColor) ?? "#0A84FF"
        self.memberCount = try c.decodeIfPresent(Int.self, forKey: .memberCount) ?? 0
        self.postsCount = try c.decodeIfPresent(Int.self, forKey: .postsCount) ?? 0
        self.isJoined = try c.decodeIfPresent(Bool.self, forKey: .isJoined) ?? false
        self.allowBots = try c.decodeIfPresent(Bool.self, forKey: .allowBots) ?? true
    }
}

public struct FabushiListCommunitiesResponse: Codable, Sendable, Equatable {
    public let communities: [FabushiSubCommunityDto]

    public enum CodingKeys: String, CodingKey {
        case communities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.communities = try c.decodeIfPresent([FabushiSubCommunityDto].self, forKey: .communities) ?? []
    }
}

public struct FabushiJoinCommunityResponse: Codable, Sendable, Equatable {
    public let communitySlug: String
    public let isJoined: Bool
    public let memberCount: Int

    public enum CodingKeys: String, CodingKey {
        case communitySlug = "community_slug"
        case isJoined = "is_joined"
        case memberCount = "member_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.communitySlug = try c.decodeIfPresent(String.self, forKey: .communitySlug) ?? ""
        self.isJoined = try c.decodeIfPresent(Bool.self, forKey: .isJoined) ?? false
        self.memberCount = try c.decodeIfPresent(Int.self, forKey: .memberCount) ?? 0
    }
}

public struct FabushiCommunityNotificationDto: Codable, Sendable, Equatable, Identifiable {
    public let notifId: String
    public let actorId: String
    public let actorHandle: String
    public let actorDisplayName: String
    public let actorKind: FabushiCommunityActorKind
    public let kind: String
    public let targetPostId: String?
    public let targetCommentId: String?
    public let previewText: String
    public var isRead: Bool
    public let createdAtMs: Int64

    public var id: String { notifId }

    public enum CodingKeys: String, CodingKey {
        case notifId = "notif_id"
        case actorId = "actor_id"
        case actorHandle = "actor_handle"
        case actorDisplayName = "actor_display_name"
        case actorKind = "actor_kind"
        case kind
        case targetPostId = "target_post_id"
        case targetCommentId = "target_comment_id"
        case previewText = "preview_text"
        case isRead = "is_read"
        case createdAtMs = "created_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.notifId = try c.decodeIfPresent(String.self, forKey: .notifId) ?? UUID().uuidString
        self.actorId = try c.decodeIfPresent(String.self, forKey: .actorId) ?? ""
        self.actorHandle = try c.decodeIfPresent(String.self, forKey: .actorHandle) ?? ""
        self.actorDisplayName = try c.decodeIfPresent(String.self, forKey: .actorDisplayName) ?? actorHandle
        self.actorKind = try c.decodeIfPresent(FabushiCommunityActorKind.self, forKey: .actorKind) ?? .human
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "reply"
        self.targetPostId = try c.decodeIfPresent(String.self, forKey: .targetPostId)
        self.targetCommentId = try c.decodeIfPresent(String.self, forKey: .targetCommentId)
        self.previewText = try c.decodeIfPresent(String.self, forKey: .previewText) ?? ""
        self.isRead = try c.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
        self.createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
    }
}

public struct FabushiCommunityNotificationsResponse: Codable, Sendable, Equatable {
    public let notifications: [FabushiCommunityNotificationDto]
    public let unreadCount: Int

    public enum CodingKeys: String, CodingKey {
        case notifications
        case unreadCount = "unread_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.notifications = try c.decodeIfPresent([FabushiCommunityNotificationDto].self, forKey: .notifications) ?? []
        self.unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
    }
}

public struct FabushiMarkNotificationsReadResponse: Codable, Sendable, Equatable {
    public let markedCount: Int
    public let unreadCount: Int

    public enum CodingKeys: String, CodingKey {
        case markedCount = "marked_count"
        case unreadCount = "unread_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.markedCount = try c.decodeIfPresent(Int.self, forKey: .markedCount) ?? 0
        self.unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
    }
}

public struct FabushiCommunityTrendingTopicDto: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let kind: String
    public let label: String
    public let slugOrTag: String
    public let postsCount24h: Int

    public enum CodingKeys: String, CodingKey {
        case id
        case kind
        case label
        case slugOrTag = "slug_or_tag"
        case postsCount24h = "posts_count_24h"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "hashtag"
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        self.slugOrTag = try c.decodeIfPresent(String.self, forKey: .slugOrTag) ?? ""
        self.postsCount24h = try c.decodeIfPresent(Int.self, forKey: .postsCount24h) ?? 0
    }
}

public struct FabushiCommunityTrendingResponse: Codable, Sendable, Equatable {
    public let topics: [FabushiCommunityTrendingTopicDto]

    public enum CodingKeys: String, CodingKey {
        case topics
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.topics = try c.decodeIfPresent([FabushiCommunityTrendingTopicDto].self, forKey: .topics) ?? []
    }
}

public struct FabushiCommunitySearchResultDto: Codable, Sendable, Equatable {
    public let query: String
    public let posts: [FabushiCommunityPostDto]
    public let actors: [FabushiCommunityActorDto]
    public let communities: [FabushiSubCommunityDto]
    public let totalHits: Int

    public enum CodingKeys: String, CodingKey {
        case query
        case posts
        case actors
        case communities
        case totalHits = "total_hits"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.query = try c.decodeIfPresent(String.self, forKey: .query) ?? ""
        self.posts = try c.decodeIfPresent([FabushiCommunityPostDto].self, forKey: .posts) ?? []
        self.actors = try c.decodeIfPresent([FabushiCommunityActorDto].self, forKey: .actors) ?? []
        self.communities = try c.decodeIfPresent([FabushiSubCommunityDto].self, forKey: .communities) ?? []
        self.totalHits = try c.decodeIfPresent(Int.self, forKey: .totalHits) ?? 0
    }
}
