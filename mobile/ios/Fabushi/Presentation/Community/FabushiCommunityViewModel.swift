import Foundation
import Observation

/// Generation-fenced `@MainActor @Observable` ViewModel for the Fabushi ATProto/Bluesky Community.
@MainActor
@Observable
public final class FabushiCommunityViewModel {
    @ObservationIgnored public let coordinator: FabushiCoordinator
    @ObservationIgnored public let router: ShellNavigationRouter
    @ObservationIgnored private let purgerId: String

    public var selectedTab: FabushiCommunityFeedTab = .discover
    public var selectedSort: FabushiCommunityFeedSort = .algo
    public var actorFilter: FabushiCommunityActorFilter = .allCitizens
    public var activeCommunitySlug: String? = nil

    public private(set) var identities: FabushiCommunityIdentitiesResponse? = nil
    public var selectedActAsActorId: String? = nil

    public private(set) var feedItems: [FabushiCommunityFeedItemDto] = []
    public private(set) var nextCursor: String? = nil
    public private(set) var isServingCachedFeed: Bool = false

    public private(set) var communities: [FabushiSubCommunityDto] = []
    public private(set) var notifications: [FabushiCommunityNotificationDto] = []
    public private(set) var unreadNotificationsCount: Int = 0
    public private(set) var trendingTopics: [FabushiCommunityTrendingTopicDto] = []

    public var searchQuery: String = ""
    public private(set) var searchResult: FabushiCommunitySearchResultDto? = nil

    public private(set) var activePost: FabushiCommunityPostDto? = nil
    public private(set) var activeComments: [FabushiCommunityCommentDto] = []

    public private(set) var isLoading: Bool = false
    public private(set) var isLoadingDetail: Bool = false
    public private(set) var isSubmitting: Bool = false
    public var errorMessage: String? = nil
    public var statusBannerMessage: String? = nil

    public init(
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        initialTab: String? = nil
    ) {
        self.coordinator = coordinator
        self.router = router
        self.purgerId = "fabushi.v271.community.\(UUID().uuidString)"
        self.selectedTab = FabushiCommunityFeedTab(parsing: initialTab)

        coordinator.registerAccountSecretsPurger(id: purgerId) { [weak self] _ in
            self?.resetForAccountOrServerChange()
        }
        coordinator.registerServerSwitchSecretsPurger(id: purgerId) { [weak self] in
            self?.resetForAccountOrServerChange()
        }
    }

    public func detachLifecycleHooks() {
        coordinator.unregisterAccountSecretsPurger(id: purgerId)
        coordinator.unregisterServerSwitchSecretsPurger(id: purgerId)
    }

    public func resetForAccountOrServerChange() {
        identities = nil
        selectedActAsActorId = nil
        activeCommunitySlug = nil
        feedItems = []
        nextCursor = nil
        isServingCachedFeed = false
        communities = []
        notifications = []
        unreadNotificationsCount = 0
        trendingTopics = []
        searchQuery = ""
        searchResult = nil
        activePost = nil
        activeComments = []
        isLoading = false
        isLoadingDetail = false
        isSubmitting = false
        errorMessage = nil
        statusBannerMessage = nil
    }

    public var availableOwnedBots: [FabushiCommunityActorDto] {
        identities?.botActors ?? []
    }

    // MARK: - Initial Load & Tab Refresh

    public func bootstrap(initialTab: String? = nil, postId: String? = nil) async {
        if let initialTab, !initialTab.isEmpty {
            selectedTab = FabushiCommunityFeedTab(parsing: initialTab)
        }
        await loadIdentities()
        await refreshCurrentTab()
        if let postId, !postId.isEmpty {
            await loadPostDetail(postId: postId)
        }
    }

    public func refreshCurrentTab() async {
        switch selectedTab {
        case .discover, .following:
            await loadFeed(reset: true)
        case .communities:
            await loadCommunities()
        case .notifications:
            await loadNotifications()
        case .search:
            await loadTrending()
            let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                await performSearch(query: trimmed)
            }
        }
    }

    // MARK: - Identities

    public func loadIdentities() async {
        guard coordinator.isStarted else { return }
        do {
            let response: FabushiCommunityIdentitiesResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("identities"),
                params: FabushiEmptyParams()
            )
            identities = response
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Feed & Pagination

    private struct FeedParams: Encodable, Sendable {
        let tab: String
        let sort: String
        let actorFilter: String
        let communitySlug: String?
        let cursor: String?
        let limit: Int
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case tab
            case sort
            case actorFilter = "actor_filter"
            case communitySlug = "community_slug"
            case cursor
            case limit
            case actAsActorId = "act_as_actor_id"
        }
    }

    public func loadFeed(reset: Bool = true) async {
        guard coordinator.isStarted else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let tabParam: String
        if activeCommunitySlug != nil {
            tabParam = "community"
        } else {
            tabParam = selectedTab == .following ? "following" : "discover"
        }

        let params = FeedParams(
            tab: tabParam,
            sort: selectedSort.rawValue,
            actorFilter: actorFilter.rawValue,
            communitySlug: activeCommunitySlug,
            cursor: reset ? nil : nextCursor,
            limit: 25,
            actAsActorId: selectedActAsActorId
        )

        do {
            let response: FabushiCommunityFeedResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("feed"),
                params: params
            )
            if reset {
                feedItems = response.items
            } else {
                let existingIds = Set(feedItems.map(\.id))
                let fresh = response.items.filter { !existingIds.contains($0.id) }
                feedItems.append(contentsOf: fresh)
            }
            nextCursor = response.nextCursor
            isServingCachedFeed = response.isCached
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Communities

    private struct CommunitiesParams: Encodable, Sendable {
        let limit: Int
    }

    private struct SlugParams: Encodable, Sendable {
        let slug: String
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case slug
            case actAsActorId = "act_as_actor_id"
        }
    }

    public func loadCommunities() async {
        guard coordinator.isStarted else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let response: FabushiListCommunitiesResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("listCommunities"),
                params: CommunitiesParams(limit: 50)
            )
            communities = response.communities
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func toggleJoinCommunity(slug: String) async {
        guard coordinator.isStarted else { return }
        let currentlyJoined = communities.first(where: { $0.slug == slug })?.isJoined ?? false
        let action = currentlyJoined ? "leaveCommunity" : "joinCommunity"
        do {
            let res: FabushiJoinCommunityResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method(action),
                params: SlugParams(slug: slug, actAsActorId: selectedActAsActorId)
            )
            if let idx = communities.firstIndex(where: { $0.slug == slug }) {
                communities[idx].isJoined = res.isJoined
                communities[idx].memberCount = res.memberCount
            }
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Posts CRUD, Vote, Award, Bookmark & Summon Bot

    private struct PostIdParams: Encodable, Sendable {
        let postId: String
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case postId = "post_id"
            case actAsActorId = "act_as_actor_id"
        }
    }

    private struct CreatePostParams: Encodable, Sendable {
        let communitySlug: String?
        let format: String
        let title: String?
        let body: String
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case communitySlug = "community_slug"
            case format
            case title
            case body
            case actAsActorId = "act_as_actor_id"
        }
    }

    private struct VotePostParams: Encodable, Sendable {
        let postId: String
        let direction: Int
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case postId = "post_id"
            case direction
            case actAsActorId = "act_as_actor_id"
        }
    }

    private struct AwardPostParams: Encodable, Sendable {
        let postId: String
        let awardKind: String
        let message: String?
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case postId = "post_id"
            case awardKind = "award_kind"
            case message
            case actAsActorId = "act_as_actor_id"
        }
    }

    private struct BookmarkPostParams: Encodable, Sendable {
        let postId: String
        let action: String
        let remove: Bool
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case postId = "post_id"
            case action
            case remove
            case actAsActorId = "act_as_actor_id"
        }
    }

    private struct SummonBotParams: Encodable, Sendable {
        let postId: String
        let botActorId: String?
        let botHandle: String?
        let prompt: String?
        let parentCommentId: String?
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case postId = "post_id"
            case botActorId = "bot_actor_id"
            case botHandle = "bot_handle"
            case prompt
            case parentCommentId = "parent_comment_id"
            case actAsActorId = "act_as_actor_id"
        }
    }

    @discardableResult
    public func createPost(
        title: String?,
        body: String,
        communitySlug: String?,
        format: FabushiCommunityPostFormat = .micro,
        actAsActorId: String? = nil
    ) async -> FabushiCommunityPostDto? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        let trimmedSlug = communitySlug?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSlug = (trimmedSlug?.isEmpty == false) ? trimmedSlug : nil

        do {
            let response: FabushiCommunityCreatePostResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("createPost"),
                params: CreatePostParams(
                    communitySlug: resolvedSlug,
                    format: format.rawValue,
                    title: resolvedTitle,
                    body: body,
                    actAsActorId: actAsActorId ?? selectedActAsActorId
                )
            )
            feedItems.insert(FabushiCommunityFeedItemDto(post: response.post), at: 0)
            return response.post
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    public func deletePost(postId: String) async -> Bool {
        guard coordinator.isStarted else { return false }
        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("deletePost"),
                params: PostIdParams(postId: postId, actAsActorId: selectedActAsActorId)
            )
            feedItems.removeAll { $0.post.postId == postId }
            if activePost?.postId == postId {
                activePost = nil
                activeComments = []
            }
            return true
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    public func votePost(postId: String, direction: Int) async {
        guard coordinator.isStarted else { return }
        let clamped = max(-1, min(1, direction))
        do {
            let response: FabushiCommunityVoteResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("votePost"),
                params: VotePostParams(
                    postId: postId,
                    direction: clamped,
                    actAsActorId: selectedActAsActorId
                )
            )
            updatePostInMemory(postId: postId) { post in
                post.viewerVote = response.direction
                post.upvotes = response.upvotes
                post.downvotes = response.downvotes
                post.score = response.score
            }
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func toggleBookmark(postId: String) async {
        guard coordinator.isStarted else { return }
        let currentlyBookmarked = activePost?.postId == postId
            ? (activePost?.viewerBookmarked ?? false)
            : (feedItems.first(where: { $0.post.postId == postId })?.post.viewerBookmarked ?? false)
        do {
            let response: FabushiCommunityBookmarkResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("postAction"),
                params: BookmarkPostParams(
                    postId: postId,
                    action: "bookmark",
                    remove: currentlyBookmarked,
                    actAsActorId: selectedActAsActorId
                )
            )
            updatePostInMemory(postId: postId) { post in
                post.viewerBookmarked = response.bookmarked
                post.bookmarksCount = response.bookmarksCount
            }
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func awardPost(postId: String, awardKind: String, message: String? = nil) async {
        guard coordinator.isStarted else { return }
        do {
            let response: FabushiCommunityAwardResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("awardPost"),
                params: AwardPostParams(
                    postId: postId,
                    awardKind: awardKind,
                    message: message,
                    actAsActorId: selectedActAsActorId
                )
            )
            updatePostInMemory(postId: postId) { post in
                post.awards = response.awards
            }
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    public func summonBot(
        postId: String,
        botActorId: String? = nil,
        botHandle: String? = nil,
        prompt: String? = nil,
        parentCommentId: String? = nil
    ) async -> FabushiCommunitySummonBotResponse? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let response: FabushiCommunitySummonBotResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("summonBot"),
                params: SummonBotParams(
                    postId: postId,
                    botActorId: botActorId,
                    botHandle: botHandle,
                    prompt: prompt,
                    parentCommentId: parentCommentId,
                    actAsActorId: selectedActAsActorId
                )
            )
            if let botComment = response.createdComment {
                insertCommentIntoTree(botComment)
                updatePostInMemory(postId: postId) { post in
                    post.commentsCount += 1
                }
            }
            statusBannerMessage = response.reason
            return response
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    // MARK: - Post Detail & Comments

    private struct CreateCommentParams: Encodable, Sendable {
        let postId: String
        let parentCommentId: String?
        let body: String
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case postId = "post_id"
            case parentCommentId = "parent_comment_id"
            case body
            case actAsActorId = "act_as_actor_id"
        }
    }

    private struct CommentVoteParams: Encodable, Sendable {
        let commentId: String
        let action: String
        let direction: Int
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case commentId = "comment_id"
            case action
            case direction
            case actAsActorId = "act_as_actor_id"
        }
    }

    private struct ModActionParams: Encodable, Sendable {
        let slug: String
        let action: String
        let targetKind: String
        let targetId: String
        let reason: String?
        let actAsActorId: String?

        enum CodingKeys: String, CodingKey {
            case slug
            case action
            case targetKind = "target_kind"
            case targetId = "target_id"
            case reason
            case actAsActorId = "act_as_actor_id"
        }
    }

    public func loadPostDetail(postId: String) async {
        guard coordinator.isStarted else { return }
        isLoadingDetail = true
        errorMessage = nil
        defer { isLoadingDetail = false }

        do {
            let detail: FabushiCommunityPostDetailResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("getPost"),
                params: PostIdParams(postId: postId, actAsActorId: selectedActAsActorId)
            )
            activePost = detail.post
            if !detail.comments.isEmpty {
                activeComments = detail.comments
            } else {
                let list: FabushiCommunityCommentsListResponse = try await coordinator.dispatchFenced(
                    method: FabushiRPCNamespace.community.method("listComments"),
                    params: PostIdParams(postId: postId, actAsActorId: selectedActAsActorId)
                )
                activeComments = list.comments
            }
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    public func createComment(
        postId: String,
        body: String,
        parentCommentId: String? = nil,
        actAsActorId: String? = nil
    ) async -> FabushiCommunityCommentDto? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        do {
            let response: FabushiCommunityCreateCommentResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("createComment"),
                params: CreateCommentParams(
                    postId: postId,
                    parentCommentId: parentCommentId,
                    body: body,
                    actAsActorId: actAsActorId ?? selectedActAsActorId
                )
            )
            insertCommentIntoTree(response.comment)
            updatePostInMemory(postId: postId) { post in
                post.commentsCount += 1
            }
            return response.comment
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    public func voteComment(commentId: String, direction: Int) async {
        guard coordinator.isStarted else { return }
        let clamped = max(-1, min(1, direction))
        do {
            let response: FabushiCommunityVoteResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("commentAction"),
                params: CommentVoteParams(
                    commentId: commentId,
                    action: "vote",
                    direction: clamped,
                    actAsActorId: selectedActAsActorId
                )
            )
            activeComments = updateCommentScore(
                in: activeComments,
                commentId: commentId,
                direction: response.direction,
                score: response.score
            )
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func applyModAction(
        slug: String,
        action: FabushiCommunityModActionKind,
        targetKind: String,
        targetId: String,
        reason: String? = nil
    ) async -> Bool {
        guard coordinator.isStarted else { return false }
        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("modAction"),
                params: ModActionParams(
                    slug: slug,
                    action: action.rawValue,
                    targetKind: targetKind,
                    targetId: targetId,
                    reason: reason,
                    actAsActorId: selectedActAsActorId
                )
            )
            if action == .pin || action == .unpin {
                updatePostInMemory(postId: targetId) { $0.isPinned = (action == .pin) }
            } else if action == .lock || action == .unlock {
                updatePostInMemory(postId: targetId) { $0.isLocked = (action == .lock) }
            } else if action == .remove && targetKind == "post" {
                feedItems.removeAll { $0.post.postId == targetId }
            }
            return true
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    // MARK: - Notifications, Trending & Search

    private struct NotificationsReadParams: Encodable, Sendable {
        let notifIds: [String]?

        enum CodingKeys: String, CodingKey {
            case notifIds = "notif_ids"
        }
    }

    private struct SearchParams: Encodable, Sendable {
        let q: String
        let limit: Int
    }

    public func loadNotifications() async {
        guard coordinator.isStarted else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let response: FabushiCommunityNotificationsResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("notifications"),
                params: FabushiEmptyParams()
            )
            notifications = response.notifications
            unreadNotificationsCount = response.unreadCount
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func markNotificationsRead(ids: [String]? = nil) async {
        guard coordinator.isStarted else { return }
        do {
            let res: FabushiMarkNotificationsReadResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("notificationsRead"),
                params: NotificationsReadParams(notifIds: ids)
            )
            unreadNotificationsCount = res.unreadCount
            for idx in notifications.indices {
                if ids == nil || ids?.contains(notifications[idx].notifId) == true {
                    notifications[idx].isRead = true
                }
            }
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func loadTrending() async {
        guard coordinator.isStarted else { return }
        do {
            let res: FabushiCommunityTrendingResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("trending"),
                params: CommunitiesParams(limit: 12)
            )
            trendingTopics = res.topics
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func performSearch(query: String? = nil) async {
        guard coordinator.isStarted else { return }
        let trimmed = (query ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResult = nil
            return
        }
        searchQuery = trimmed
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res: FabushiCommunitySearchResultDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.community.method("search"),
                params: SearchParams(q: trimmed, limit: 25)
            )
            searchResult = res
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Private Tree & Mutation Helpers

    private func updatePostInMemory(postId: String, mutate: (inout FabushiCommunityPostDto) -> Void) {
        if let idx = feedItems.firstIndex(where: { $0.post.postId == postId }) {
            mutate(&feedItems[idx].post)
        }
        if var current = activePost, current.postId == postId {
            mutate(&current)
            activePost = current
        }
    }

    private func insertCommentIntoTree(_ comment: FabushiCommunityCommentDto) {
        guard let parentId = comment.parentCommentId, !parentId.isEmpty else {
            activeComments.append(comment)
            return
        }
        var inserted = false
        activeComments = appendChildComment(
            in: activeComments,
            parentId: parentId,
            child: comment,
            inserted: &inserted
        )
        if !inserted {
            activeComments.append(comment)
        }
    }

    private func appendChildComment(
        in list: [FabushiCommunityCommentDto],
        parentId: String,
        child: FabushiCommunityCommentDto,
        inserted: inout Bool
    ) -> [FabushiCommunityCommentDto] {
        var result = list
        for idx in result.indices {
            if result[idx].commentId == parentId {
                result[idx].children.append(child)
                inserted = true
                return result
            }
            if !result[idx].children.isEmpty {
                result[idx].children = appendChildComment(
                    in: result[idx].children,
                    parentId: parentId,
                    child: child,
                    inserted: &inserted
                )
                if inserted { return result }
            }
        }
        return result
    }

    private func updateCommentScore(
        in list: [FabushiCommunityCommentDto],
        commentId: String,
        direction: Int,
        score: Int
    ) -> [FabushiCommunityCommentDto] {
        var result = list
        for idx in result.indices {
            if result[idx].commentId == commentId {
                result[idx].viewerVote = direction
                result[idx].score = score
                return result
            }
            if !result[idx].children.isEmpty {
                result[idx].children = updateCommentScore(
                    in: result[idx].children,
                    commentId: commentId,
                    direction: direction,
                    score: score
                )
            }
        }
        return result
    }

    private func isCancellationOrStale(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let coordErr = error as? FabushiCoordinatorError, case .staleGeneration = coordErr {
            return true
        }
        if let hostErr = error as? FabushiHostError {
            return hostErr.isCancelled || hostErr.code == "stale_generation"
        }
        return false
    }
}
