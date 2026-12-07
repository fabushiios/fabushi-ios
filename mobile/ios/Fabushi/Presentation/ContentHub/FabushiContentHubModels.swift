import Foundation

// MARK: - Content Hub Categories & Creation Enums

public enum FabushiContentHubCategory: String, CaseIterable, Sendable, Identifiable, Hashable {
    case marketplace
    case miniAppStore = "apps"
    case books
    case music
    case games

    public var id: String { rawValue }

    public init(parsing raw: String?) {
        let normalized = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "marketplace", "connectors", "plugins":
            self = .marketplace
        case "apps", "app", "appstore", "miniapps", "mini_apps", "fapp":
            self = .miniAppStore
        case "books", "book":
            self = .books
        case "music", "audio":
            self = .music
        case "games", "game":
            self = .games
        default:
            self = .marketplace
        }
    }

    public func displayTitle(isZhHans: Bool) -> String {
        switch self {
        case .marketplace: return isZhHans ? "应用市场" : "Marketplace"
        case .miniAppStore: return isZhHans ? "小程序商店" : "Mini App Store"
        case .books: return isZhHans ? "图书" : "Books"
        case .music: return isZhHans ? "音乐" : "Music"
        case .games: return isZhHans ? "游戏" : "Games"
        }
    }

    public var systemImage: String {
        switch self {
        case .marketplace: return "bag.fill"
        case .miniAppStore: return "app.badge.fill"
        case .books: return "book.fill"
        case .music: return "music.note"
        case .games: return "gamecontroller.fill"
        }
    }

    public var rpcAction: String {
        switch self {
        case .marketplace: return "marketplace"
        case .miniAppStore: return "appstore"
        case .books: return "books"
        case .music: return "music"
        case .games: return "games"
        }
    }
}

public enum FabushiCreationKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case book
    case music
    case game
    case app

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "book"
        self = Self(rawValue: raw.lowercased()) ?? .book
    }

    public func displayTitle(isZhHans: Bool) -> String {
        switch self {
        case .book: return isZhHans ? "图书" : "Book"
        case .music: return isZhHans ? "音乐" : "Music"
        case .game: return isZhHans ? "游戏" : "Game"
        case .app: return isZhHans ? "小程序" : "Mini App"
        }
    }

    public var systemImage: String {
        switch self {
        case .book: return "book.closed.fill"
        case .music: return "music.note"
        case .game: return "gamecontroller.fill"
        case .app: return "app.dashed"
        }
    }
}

public enum FabushiCreationReviewStatus: String, CaseIterable, Codable, Sendable, Identifiable {
    case draft
    case pendingReview = "pending_review"
    case published
    case rejected
    case unpublished

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "draft"
        self = Self(rawValue: raw.lowercased()) ?? .draft
    }

    public func displayTitle(isZhHans: Bool) -> String {
        switch self {
        case .draft: return isZhHans ? "草稿" : "Draft"
        case .pendingReview: return isZhHans ? "审核中" : "In Review"
        case .published: return isZhHans ? "已发布" : "Published"
        case .rejected: return isZhHans ? "已驳回" : "Rejected"
        case .unpublished: return isZhHans ? "已下架" : "Unpublished"
        }
    }
}

public enum FabushiCreationVisibility: String, CaseIterable, Codable, Sendable, Identifiable {
    case `private`
    case unlisted
    case `public`

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "private"
        self = Self(rawValue: raw.lowercased()) ?? .private
    }

    public func displayTitle(isZhHans: Bool) -> String {
        switch self {
        case .private: return isZhHans ? "私密" : "Private"
        case .unlisted: return isZhHans ? "仅链接可见" : "Unlisted"
        case .public: return isZhHans ? "公开" : "Public"
        }
    }
}

// MARK: - Artwork & Public Catalog DTOs

public struct FabushiCoverArtworkDto: Codable, Sendable, Equatable {
    public let gradientStartHex: String
    public let gradientEndHex: String
    public let accentHex: String
    public let iconEmoji: String

    public enum CodingKeys: String, CodingKey {
        case gradientStartHex = "gradient_start_hex"
        case gradientEndHex = "gradient_end_hex"
        case accentHex = "accent_hex"
        case iconEmoji = "icon_emoji"
    }

    public init(
        gradientStartHex: String = "#1D4ED8",
        gradientEndHex: String = "#0F172A",
        accentHex: String = "#60A5FA",
        iconEmoji: String = "✨"
    ) {
        self.gradientStartHex = gradientStartHex
        self.gradientEndHex = gradientEndHex
        self.accentHex = accentHex
        self.iconEmoji = iconEmoji
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.gradientStartHex = try c.decodeIfPresent(String.self, forKey: .gradientStartHex) ?? "#1D4ED8"
        self.gradientEndHex = try c.decodeIfPresent(String.self, forKey: .gradientEndHex) ?? "#0F172A"
        self.accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? "#60A5FA"
        self.iconEmoji = try c.decodeIfPresent(String.self, forKey: .iconEmoji) ?? "✨"
    }
}

public struct FabushiPublicCatalogItemDto: Codable, Sendable, Equatable, Identifiable {
    public let creationId: String
    public let ownerUserId: Int64
    public let kind: FabushiCreationKind
    public let title: String
    public let subtitle: String
    public let summary: String
    public let authorDisplayName: String
    public let genres: [String]
    public let tags: [String]
    public let cover: FabushiCoverArtworkDto
    public let ageRating: String
    public let publishedVersion: Int
    public var ratingAvg: Double
    public var ratingCount: Int
    public let saveOrInstallCount: Int
    public let deepLink: String

    public var id: String { creationId }

    public enum CodingKeys: String, CodingKey {
        case creationId = "creation_id"
        case ownerUserId = "owner_user_id"
        case kind
        case title
        case subtitle
        case summary
        case authorDisplayName = "author_display_name"
        case genres
        case tags
        case cover
        case ageRating = "age_rating"
        case publishedVersion = "published_version"
        case ratingAvg = "rating_avg"
        case ratingCount = "rating_count"
        case saveOrInstallCount = "save_or_install_count"
        case deepLink = "deep_link"
    }

    public init(
        creationId: String,
        ownerUserId: Int64 = 0,
        kind: FabushiCreationKind,
        title: String,
        subtitle: String = "",
        summary: String = "",
        authorDisplayName: String = "",
        genres: [String] = [],
        tags: [String] = [],
        cover: FabushiCoverArtworkDto = FabushiCoverArtworkDto(),
        ageRating: String = "4+",
        publishedVersion: Int = 1,
        ratingAvg: Double = 0,
        ratingCount: Int = 0,
        saveOrInstallCount: Int = 0,
        deepLink: String = ""
    ) {
        self.creationId = creationId
        self.ownerUserId = ownerUserId
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.summary = summary
        self.authorDisplayName = authorDisplayName
        self.genres = genres
        self.tags = tags
        self.cover = cover
        self.ageRating = ageRating
        self.publishedVersion = publishedVersion
        self.ratingAvg = ratingAvg
        self.ratingCount = ratingCount
        self.saveOrInstallCount = saveOrInstallCount
        self.deepLink = deepLink
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.creationId = try c.decodeIfPresent(String.self, forKey: .creationId) ?? ""
        self.ownerUserId = try c.decodeIfPresent(Int64.self, forKey: .ownerUserId) ?? 0
        self.kind = try c.decodeIfPresent(FabushiCreationKind.self, forKey: .kind) ?? .book
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.authorDisplayName = try c.decodeIfPresent(String.self, forKey: .authorDisplayName) ?? ""
        self.genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.cover = try c.decodeIfPresent(FabushiCoverArtworkDto.self, forKey: .cover) ?? FabushiCoverArtworkDto()
        self.ageRating = try c.decodeIfPresent(String.self, forKey: .ageRating) ?? "4+"
        self.publishedVersion = try c.decodeIfPresent(Int.self, forKey: .publishedVersion) ?? 1
        self.ratingAvg = try c.decodeIfPresent(Double.self, forKey: .ratingAvg) ?? 0
        self.ratingCount = try c.decodeIfPresent(Int.self, forKey: .ratingCount) ?? 0
        self.saveOrInstallCount = try c.decodeIfPresent(Int.self, forKey: .saveOrInstallCount) ?? 0
        self.deepLink = try c.decodeIfPresent(String.self, forKey: .deepLink) ?? ""
    }
}

public struct FabushiCatalogQueryResponse: Codable, Sendable, Equatable {
    public let items: [FabushiPublicCatalogItemDto]
    public let total: Int
    public let isCached: Bool

    public enum CodingKeys: String, CodingKey {
        case items
        case total
        case isCached = "_cached"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = try c.decodeIfPresent([FabushiPublicCatalogItemDto].self, forKey: .items) ?? []
        self.total = try c.decodeIfPresent(Int.self, forKey: .total) ?? items.count
        self.isCached = try c.decodeIfPresent(Bool.self, forKey: .isCached) ?? false
    }
}

public struct FabushiAppStoreMiniAppEntryDto: Codable, Sendable, Equatable, Identifiable {
    public let botUserId: Int64
    public let botUsername: String
    public let shortName: String
    public let title: String
    public let description: String
    public let webUrl: String
    public let deepLink: String

    public var id: String { "\(botUsername):\(shortName)" }

    public var launchIdentifier: String {
        if !shortName.isEmpty && !botUsername.isEmpty {
            return "\(botUsername)/\(shortName)"
        }
        return shortName.isEmpty ? botUsername : shortName
    }

    public enum CodingKeys: String, CodingKey {
        case botUserId = "bot_user_id"
        case botUsername = "bot_username"
        case shortName = "short_name"
        case title
        case description
        case webUrl = "web_url"
        case deepLink = "deep_link"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.botUserId = try c.decodeIfPresent(Int64.self, forKey: .botUserId) ?? 0
        self.botUsername = try c.decodeIfPresent(String.self, forKey: .botUsername) ?? ""
        self.shortName = try c.decodeIfPresent(String.self, forKey: .shortName) ?? ""
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? shortName
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.webUrl = try c.decodeIfPresent(String.self, forKey: .webUrl) ?? ""
        self.deepLink = try c.decodeIfPresent(String.self, forKey: .deepLink) ?? ""
    }
}

public struct FabushiAppStoreCatalogResponse: Codable, Sendable, Equatable {
    public let featured: [FabushiPublicCatalogItemDto]
    public let apps: [FabushiPublicCatalogItemDto]
    public let miniApps: [FabushiAppStoreMiniAppEntryDto]
    public let crossVertical: [FabushiPublicCatalogItemDto]
    public let isCached: Bool

    public enum CodingKeys: String, CodingKey {
        case featured
        case apps
        case miniApps = "mini_apps"
        case crossVertical = "cross_vertical"
        case isCached = "_cached"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.featured = try c.decodeIfPresent([FabushiPublicCatalogItemDto].self, forKey: .featured) ?? []
        self.apps = try c.decodeIfPresent([FabushiPublicCatalogItemDto].self, forKey: .apps) ?? []
        self.miniApps = try c.decodeIfPresent([FabushiAppStoreMiniAppEntryDto].self, forKey: .miniApps) ?? []
        self.crossVertical = try c.decodeIfPresent([FabushiPublicCatalogItemDto].self, forKey: .crossVertical) ?? []
        self.isCached = try c.decodeIfPresent(Bool.self, forKey: .isCached) ?? false
    }
}

// MARK: - Marketplace DTOs

public struct FabushiMarketplaceAppDto: Codable, Sendable, Equatable, Identifiable {
    public let appId: String
    public let slug: String
    public let kind: String
    public let name: String
    public let tagline: String
    public let zhTagline: String?
    public let description: String
    public let category: String
    public let creatorName: String
    public let version: String
    public let brandHex: String
    public let transport: String
    public let verified: Bool
    public let installCount: Int

    public var id: String { appId.isEmpty ? slug : appId }

    public enum CodingKeys: String, CodingKey {
        case appId
        case slug
        case kind
        case name
        case tagline
        case zhTagline
        case description
        case category
        case creatorName
        case version
        case brandHex
        case transport
        case verified
        case installCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.appId = try c.decodeIfPresent(String.self, forKey: .appId) ?? ""
        self.slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "connector"
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? slug
        self.tagline = try c.decodeIfPresent(String.self, forKey: .tagline) ?? ""
        self.zhTagline = try c.decodeIfPresent(String.self, forKey: .zhTagline)
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        self.creatorName = try c.decodeIfPresent(String.self, forKey: .creatorName) ?? ""
        self.version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        self.brandHex = try c.decodeIfPresent(String.self, forKey: .brandHex) ?? "#0A84FF"
        self.transport = try c.decodeIfPresent(String.self, forKey: .transport) ?? "http"
        self.verified = try c.decodeIfPresent(Bool.self, forKey: .verified) ?? false
        self.installCount = try c.decodeIfPresent(Int.self, forKey: .installCount) ?? 0
    }
}

public struct FabushiMarketplaceConnectionDto: Codable, Sendable, Equatable, Identifiable {
    public let appId: String
    public let name: String
    public let status: String
    public let accountLabel: String?

    public var id: String { appId }

    public enum CodingKeys: String, CodingKey {
        case appId
        case name
        case status
        case accountLabel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.appId = try c.decodeIfPresent(String.self, forKey: .appId) ?? ""
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? appId
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? "connected"
        self.accountLabel = try c.decodeIfPresent(String.self, forKey: .accountLabel)
    }
}

public struct FabushiMarketplaceCatalogResponse: Codable, Sendable, Equatable {
    public let apps: [FabushiMarketplaceAppDto]
    public let connections: [FabushiMarketplaceConnectionDto]
    public let totalApps: Int
    public let isCached: Bool

    public enum CodingKeys: String, CodingKey {
        case apps
        case connections
        case totalApps
        case isCached = "_cached"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.apps = try c.decodeIfPresent([FabushiMarketplaceAppDto].self, forKey: .apps) ?? []
        self.connections = try c.decodeIfPresent([FabushiMarketplaceConnectionDto].self, forKey: .connections) ?? []
        self.totalApps = try c.decodeIfPresent(Int.self, forKey: .totalApps) ?? apps.count
        self.isCached = try c.decodeIfPresent(Bool.self, forKey: .isCached) ?? false
    }
}

// MARK: - User States, Reviews, Leaderboards & My Creations DTOs

public struct FabushiUserCreationStateDto: Codable, Sendable, Equatable, Identifiable {
    public let creationId: String
    public let kind: FabushiCreationKind
    public var inLibrary: Bool
    public var favorite: Bool
    public var progressPercent: Double
    public var stateJson: FabushiJSONValue?

    public var id: String { creationId }

    public enum CodingKeys: String, CodingKey {
        case creationId = "creation_id"
        case kind
        case inLibrary = "in_library"
        case favorite
        case progressPercent = "progress_percent"
        case stateJson = "state_json"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.creationId = try c.decodeIfPresent(String.self, forKey: .creationId) ?? ""
        self.kind = try c.decodeIfPresent(FabushiCreationKind.self, forKey: .kind) ?? .book
        self.inLibrary = try c.decodeIfPresent(Bool.self, forKey: .inLibrary) ?? false
        self.favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        self.progressPercent = try c.decodeIfPresent(Double.self, forKey: .progressPercent) ?? 0
        self.stateJson = try c.decodeIfPresent(FabushiJSONValue.self, forKey: .stateJson)
    }
}

public struct FabushiUserCreationStatesResponse: Codable, Sendable, Equatable {
    public let items: [FabushiUserCreationStateDto]

    public enum CodingKeys: String, CodingKey {
        case items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = try c.decodeIfPresent([FabushiUserCreationStateDto].self, forKey: .items) ?? []
    }
}

public struct FabushiCreationReviewEntryDto: Codable, Sendable, Equatable, Identifiable {
    public let reviewId: Int64
    public let creationId: String
    public let authorDisplayName: String
    public let rating: Int
    public let title: String?
    public let body: String
    public let createdAtMs: Int64

    public var id: Int64 { reviewId }

    public enum CodingKeys: String, CodingKey {
        case reviewId = "review_id"
        case creationId = "creation_id"
        case authorDisplayName = "author_display_name"
        case rating
        case title
        case body
        case createdAtMs = "created_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.reviewId = try c.decodeIfPresent(Int64.self, forKey: .reviewId) ?? 0
        self.creationId = try c.decodeIfPresent(String.self, forKey: .creationId) ?? ""
        self.authorDisplayName = try c.decodeIfPresent(String.self, forKey: .authorDisplayName) ?? ""
        self.rating = try c.decodeIfPresent(Int.self, forKey: .rating) ?? 5
        self.title = try c.decodeIfPresent(String.self, forKey: .title)
        self.body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        self.createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
    }
}

public struct FabushiCreationReviewsResponse: Codable, Sendable, Equatable {
    public let items: [FabushiCreationReviewEntryDto]
    public let ratingAvg: Double
    public let ratingCount: Int

    public enum CodingKeys: String, CodingKey {
        case items
        case ratingAvg = "rating_avg"
        case ratingCount = "rating_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = try c.decodeIfPresent([FabushiCreationReviewEntryDto].self, forKey: .items) ?? []
        self.ratingAvg = try c.decodeIfPresent(Double.self, forKey: .ratingAvg) ?? 0
        self.ratingCount = try c.decodeIfPresent(Int.self, forKey: .ratingCount) ?? items.count
    }
}

public struct FabushiGameLeaderboardEntryDto: Codable, Sendable, Equatable, Identifiable {
    public let rank: Int
    public let creationId: String
    public let userId: Int64
    public let displayName: String
    public let score: Int64
    public let achievedAtMs: Int64

    public var id: String { "\(rank)-\(userId)-\(score)" }

    public enum CodingKeys: String, CodingKey {
        case rank
        case creationId = "creation_id"
        case userId = "user_id"
        case displayName = "display_name"
        case score
        case achievedAtMs = "achieved_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.rank = try c.decodeIfPresent(Int.self, forKey: .rank) ?? 0
        self.creationId = try c.decodeIfPresent(String.self, forKey: .creationId) ?? ""
        self.userId = try c.decodeIfPresent(Int64.self, forKey: .userId) ?? 0
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        self.score = try c.decodeIfPresent(Int64.self, forKey: .score) ?? 0
        self.achievedAtMs = try c.decodeIfPresent(Int64.self, forKey: .achievedAtMs) ?? 0
    }
}

public struct FabushiGameLeaderboardResponse: Codable, Sendable, Equatable {
    public let items: [FabushiGameLeaderboardEntryDto]

    public enum CodingKeys: String, CodingKey {
        case items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = try c.decodeIfPresent([FabushiGameLeaderboardEntryDto].self, forKey: .items) ?? []
    }
}

public struct FabushiUserCreationDto: Codable, Sendable, Equatable, Identifiable {
    public let creationId: String
    public let ownerUserId: Int64
    public let kind: FabushiCreationKind
    public var title: String
    public var subtitle: String
    public var summary: String
    public let authorDisplayName: String
    public let cover: FabushiCoverArtworkDto
    public var version: Int
    public var cloudRevision: Int64
    public var reviewStatus: FabushiCreationReviewStatus
    public var visibility: FabushiCreationVisibility
    public let rejectionReason: String?
    public let updatedAtMs: Int64

    public var id: String { creationId }

    public enum CodingKeys: String, CodingKey {
        case creationId = "creation_id"
        case ownerUserId = "owner_user_id"
        case kind
        case title
        case subtitle
        case summary
        case authorDisplayName = "author_display_name"
        case cover
        case version
        case cloudRevision = "cloud_revision"
        case reviewStatus = "review_status"
        case visibility
        case rejectionReason = "rejection_reason"
        case updatedAtMs = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.creationId = try c.decodeIfPresent(String.self, forKey: .creationId) ?? ""
        self.ownerUserId = try c.decodeIfPresent(Int64.self, forKey: .ownerUserId) ?? 0
        self.kind = try c.decodeIfPresent(FabushiCreationKind.self, forKey: .kind) ?? .book
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.authorDisplayName = try c.decodeIfPresent(String.self, forKey: .authorDisplayName) ?? ""
        self.cover = try c.decodeIfPresent(FabushiCoverArtworkDto.self, forKey: .cover) ?? FabushiCoverArtworkDto()
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.cloudRevision = try c.decodeIfPresent(Int64.self, forKey: .cloudRevision) ?? 0
        self.reviewStatus = try c.decodeIfPresent(FabushiCreationReviewStatus.self, forKey: .reviewStatus) ?? .draft
        self.visibility = try c.decodeIfPresent(FabushiCreationVisibility.self, forKey: .visibility) ?? .private
        self.rejectionReason = try c.decodeIfPresent(String.self, forKey: .rejectionReason)
        self.updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0
    }
}

public struct FabushiCreationListResponse: Codable, Sendable, Equatable {
    public let items: [FabushiUserCreationDto]
    public let latestRevision: Int64

    public enum CodingKeys: String, CodingKey {
        case items
        case latestRevision = "latest_revision"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = try c.decodeIfPresent([FabushiUserCreationDto].self, forKey: .items) ?? []
        self.latestRevision = try c.decodeIfPresent(Int64.self, forKey: .latestRevision) ?? 0
    }
}

public struct FabushiSubmitReviewResponse: Codable, Sendable, Equatable {
    public let creation: FabushiUserCreationDto
    public let validationErrors: [String]

    public enum CodingKeys: String, CodingKey {
        case creation
        case validationErrors = "validation_errors"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.creation = try c.decode(FabushiUserCreationDto.self, forKey: .creation)
        self.validationErrors = try c.decodeIfPresent([String].self, forKey: .validationErrors) ?? []
    }
}

public struct FabushiCreationAuditEntryDto: Codable, Sendable, Equatable, Identifiable {
    public let auditId: Int64
    public let creationId: String
    public let actorUserId: Int64
    public let fromStatus: FabushiCreationReviewStatus
    public let toStatus: FabushiCreationReviewStatus
    public let action: String
    public let reason: String?
    public let notes: String?
    public let createdAtMs: Int64

    public var id: Int64 { auditId }

    public enum CodingKeys: String, CodingKey {
        case auditId = "audit_id"
        case creationId = "creation_id"
        case actorUserId = "actor_user_id"
        case fromStatus = "from_status"
        case toStatus = "to_status"
        case action
        case reason
        case notes
        case createdAtMs = "created_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.auditId = try c.decodeIfPresent(Int64.self, forKey: .auditId) ?? 0
        self.creationId = try c.decodeIfPresent(String.self, forKey: .creationId) ?? ""
        self.actorUserId = try c.decodeIfPresent(Int64.self, forKey: .actorUserId) ?? 0
        self.fromStatus = try c.decodeIfPresent(FabushiCreationReviewStatus.self, forKey: .fromStatus) ?? .draft
        self.toStatus = try c.decodeIfPresent(FabushiCreationReviewStatus.self, forKey: .toStatus) ?? .draft
        self.action = try c.decodeIfPresent(String.self, forKey: .action) ?? ""
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes)
        self.createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
    }
}

public struct FabushiCreationAuditListResponse: Codable, Sendable, Equatable {
    public let items: [FabushiCreationAuditEntryDto]

    public enum CodingKeys: String, CodingKey {
        case items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.items = try c.decodeIfPresent([FabushiCreationAuditEntryDto].self, forKey: .items) ?? []
    }
}
