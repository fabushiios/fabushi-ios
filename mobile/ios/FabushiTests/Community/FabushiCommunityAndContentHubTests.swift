import Foundation
import os
import SwiftUI
import XCTest
@testable import Fabushi

@MainActor
final class FabushiCommunityAndContentHubTests: XCTestCase, @unchecked Sendable {
    private func makeTempDir(_ suffix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fabushi_b4_comm_hub_\(suffix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedKeychain(_ suffix: String) -> FabushiKeychainStore {
        FabushiKeychainStore(
            service: "com.ombhrum.fabushi.tests.b4.\(suffix).\(UUID().uuidString)",
            account: "b4-\(suffix)"
        )
    }

    private func makeRouter() -> ShellNavigationRouter {
        ShellNavigationRouter(toastController: FabushiToastController(autoDismissEnabled: false))
    }

    private func startAuthenticatedCoordinator(
        serverURL: String,
        dir: URL,
        keychain: FabushiKeychainStore
    ) async throws -> FabushiCoordinator {
        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: keychain)
        try await coordinator.start(
            appDataDirectory: dir,
            serverURL: serverURL,
            testMode: true,
            startNetworkMonitor: false
        )
        _ = try await coordinator.setAuthSession(
            FabushiSessionAuthParams(
                userId: 707,
                username: "alice_b4",
                sessionId: "sess-b4-loopback",
                token: "tok-b4-loopback-bearer",
                firstName: "Alice"
            )
        )
        return coordinator
    }

    // MARK: - 1. FabushiCommunityHubModule Conformance & Factory Views

    func testCommunityHubModuleConformanceAndFactoryViews() async throws {
        let dir = try makeTempDir("module")
        let kc = makeIsolatedKeychain("module")
        defer {
            try? kc.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: kc)
        let router = makeRouter()
        let module = FabushiCommunityHubModule()
        let registry = FabushiFeatureModuleRegistry()
        registry.register(communityHub: module)

        XCTAssertTrue(registry.communityHub is FabushiCommunityHubModule)

        let feedView: AnyView = registry.communityHub.makeCommunityFeedView(
            initialTab: "following",
            postId: "post_1",
            coordinator: coordinator,
            router: router
        )
        let hubView: AnyView = registry.communityHub.makeContentHubView(
            initialCategory: "books",
            itemId: "book_1",
            coordinator: coordinator,
            router: router
        )
        let creationsView: AnyView = registry.communityHub.makeMyCreationsView(
            coordinator: coordinator,
            router: router
        )

        XCTAssertNotNil(feedView)
        XCTAssertNotNil(hubView)
        XCTAssertNotNil(creationsView)
    }

    // MARK: - 2. Community ViewModel: Feed, Bot Attribution, Create Post, Vote, Award, Comment & Summon Bot

    func testCommunityViewModelFeedPostCommentVoteAwardAndSummonBot() async throws {
        let capturedActorHeaders = OSAllocatedUnfairLock<[String]>(initialState: [])

        let server = try M2bLoopbackHTTPTestServer { req in
            if let actorHeader = req.headers["x-community-actor-id"] {
                capturedActorHeaders.withLock { $0.append(actorHeader) }
            }

            if req.method == "GET", req.path == "/api/v1/community/identities" {
                return .json(
                    200,
                    """
                    {
                      "active_actor_id": "u:707",
                      "human_actor": {
                        "actor_id": "u:707",
                        "actor_kind": "human",
                        "handle": "alice_b4",
                        "display_name": "Alice"
                      },
                      "bot_actors": [
                        {
                          "actor_id": "b:9001",
                          "actor_kind": "bot",
                          "handle": "dharma_helper",
                          "display_name": "Dharma Helper",
                          "bot_badge": "AI BOT"
                        }
                      ],
                      "all_actors": []
                    }
                    """
                )
            }

            if req.method == "GET", req.path == "/api/v1/community/feed" {
                return .json(
                    200,
                    """
                    {
                      "items": [
                        {
                          "post": {
                            "post_id": "post_101",
                            "community_slug": "rust_lang",
                            "author_actor_id": "b:9001",
                            "author_handle": "dharma_helper",
                            "author_display_name": "Dharma Helper",
                            "author_kind": "bot",
                            "author_bot_badge": "AI BOT",
                            "format": "article",
                            "title": "Swift 6 + Rust Community Architecture",
                            "body": "Native HIG community feed backed by Rust core #fabushi",
                            "tags": ["fabushi"],
                            "upvotes": 10,
                            "downvotes": 0,
                            "score": 10,
                            "comments_count": 1,
                            "viewer_vote": 0,
                            "created_at_ms": 1750000000000
                          },
                          "rank_score": 0.95
                        }
                      ],
                      "next_cursor": "cursor_2"
                    }
                    """
                )
            }

            if req.method == "POST", req.path == "/api/v1/community/posts" {
                let actor = req.headers["x-community-actor-id"] ?? "u:707"
                return .json(
                    201,
                    """
                    {
                      "post": {
                        "post_id": "post_created_202",
                        "community_slug": "rust_lang",
                        "author_actor_id": "\(actor)",
                        "author_handle": "dharma_helper",
                        "author_display_name": "Dharma Helper",
                        "author_kind": "bot",
                        "author_bot_badge": "AI BOT",
                        "format": "micro",
                        "body": "Fresh post from iOS composer #swift6",
                        "score": 1,
                        "comments_count": 0
                      }
                    }
                    """
                )
            }

            if req.method == "POST", req.path == "/api/v1/community/posts/post_101/vote" {
                let dir = req.bodyString.contains("-1") ? -1 : (req.bodyString.contains("0") ? 0 : 1)
                return .json(
                    200,
                    """
                    {
                      "target_id": "post_101",
                      "direction": \(dir),
                      "upvotes": \(dir > 0 ? 11 : 10),
                      "downvotes": \(dir < 0 ? 1 : 0),
                      "score": \(10 + dir)
                    }
                    """
                )
            }

            if req.method == "POST", req.path == "/api/v1/community/posts/post_101/award" {
                return .json(
                    200,
                    """
                    {
                      "target_id": "post_101",
                      "awards": [
                        {
                          "award_id": "aw_7",
                          "award_kind": "insightful",
                          "icon_emoji": "🌟",
                          "giver_actor_id": "u:707"
                        }
                      ]
                    }
                    """
                )
            }

            if req.method == "GET", req.path == "/api/v1/community/posts/post_101" {
                return .json(
                    200,
                    """
                    {
                      "post": {
                        "post_id": "post_101",
                        "community_slug": "rust_lang",
                        "author_actor_id": "b:9001",
                        "author_handle": "dharma_helper",
                        "author_display_name": "Dharma Helper",
                        "author_kind": "bot",
                        "body": "Full thread detail",
                        "score": 11,
                        "comments_count": 1
                      },
                      "comments": [
                        {
                          "comment_id": "cmt_root",
                          "post_id": "post_101",
                          "depth": 0,
                          "author_actor_id": "u:707",
                          "author_handle": "alice_b4",
                          "author_display_name": "Alice",
                          "author_kind": "human",
                          "body": "Root comment",
                          "score": 2,
                          "children": []
                        }
                      ],
                      "total_comments": 1
                    }
                    """
                )
            }

            if req.method == "POST", req.path == "/api/v1/community/posts/post_101/comments" {
                return .json(
                    201,
                    """
                    {
                      "comment": {
                        "comment_id": "cmt_child",
                        "post_id": "post_101",
                        "parent_comment_id": "cmt_root",
                        "depth": 1,
                        "author_actor_id": "u:707",
                        "author_handle": "alice_b4",
                        "author_display_name": "Alice",
                        "author_kind": "human",
                        "body": "Nested child reply",
                        "score": 1,
                        "children": []
                      }
                    }
                    """
                )
            }

            if req.method == "POST", req.path == "/api/v1/community/posts/post_101/summon-bot" {
                return .json(
                    200,
                    """
                    {
                      "summoned_bot_actor_id": "b:9001",
                      "triggered": true,
                      "reason": "Bot responded in thread",
                      "created_comment": {
                        "comment_id": "cmt_bot_reply",
                        "post_id": "post_101",
                        "depth": 0,
                        "author_actor_id": "b:9001",
                        "author_handle": "dharma_helper",
                        "author_display_name": "Dharma Helper",
                        "author_kind": "bot",
                        "body": "Automated synthesis from Dharma Helper"
                      }
                    }
                    """
                )
            }

            return .json(404, #"{"error":"not_found"}"#)
        }
        defer { server.stop() }

        let dir = try makeTempDir("community_vm")
        let kc = makeIsolatedKeychain("community_vm")
        defer {
            try? kc.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = try await startAuthenticatedCoordinator(
            serverURL: server.baseURLString,
            dir: dir,
            keychain: kc
        )
        let router = makeRouter()
        let vm = FabushiCommunityViewModel(coordinator: coordinator, router: router)
        defer { vm.detachLifecycleHooks() }

        await vm.bootstrap(initialTab: "discover", postId: nil)
        XCTAssertEqual(vm.availableOwnedBots.count, 1)
        XCTAssertEqual(vm.availableOwnedBots[0].actorId, "b:9001")
        XCTAssertEqual(vm.feedItems.count, 1)
        XCTAssertTrue(vm.feedItems[0].post.isBotAuthored)
        XCTAssertEqual(vm.feedItems[0].post.botAttributionBadge, "AI BOT · b:9001")

        // Create post acting as owned bot b:9001
        let created = await vm.createPost(
            title: nil,
            body: "Fresh post from iOS composer #swift6",
            communitySlug: "c/Rust_Lang",
            format: .micro,
            actAsActorId: "b:9001"
        )
        XCTAssertEqual(created?.postId, "post_created_202")
        XCTAssertEqual(created?.authorActorId, "b:9001")
        XCTAssertTrue(capturedActorHeaders.withLock { $0.contains("b:9001") })

        // Vote up, clear, and award
        await vm.votePost(postId: "post_101", direction: 1)
        XCTAssertEqual(vm.feedItems.first(where: { $0.post.postId == "post_101" })?.post.score, 11)
        XCTAssertEqual(vm.feedItems.first(where: { $0.post.postId == "post_101" })?.post.viewerVote, 1)

        await vm.votePost(postId: "post_101", direction: 0)
        XCTAssertEqual(vm.feedItems.first(where: { $0.post.postId == "post_101" })?.post.score, 10)

        await vm.awardPost(postId: "post_101", awardKind: "insightful")
        XCTAssertEqual(vm.feedItems.first(where: { $0.post.postId == "post_101" })?.post.awards.count, 1)

        // Post detail, nested comment, and summon-bot
        await vm.loadPostDetail(postId: "post_101")
        XCTAssertEqual(vm.activeComments.count, 1)

        let child = await vm.createComment(
            postId: "post_101",
            body: "Nested child reply",
            parentCommentId: "cmt_root"
        )
        XCTAssertEqual(child?.commentId, "cmt_child")
        XCTAssertEqual(vm.activeComments.first?.children.count, 1)

        let summon = await vm.summonBot(
            postId: "post_101",
            botActorId: "b:9001",
            prompt: "Summarize"
        )
        XCTAssertEqual(summon?.triggered, true)
        XCTAssertEqual(vm.activeComments.count, 2)

        await coordinator.shutdown()
    }

    // MARK: - 3. Content Hub ViewModel: Category Filtering, Reviews, My-States, Leaderboard & Mini App Launch

    func testContentHubViewModelCategoriesReviewsMyStatesAndMiniAppLaunch() async throws {
        let server = try M2bLoopbackHTTPTestServer { req in
            if req.method == "GET", req.path == "/api/v1/catalog/my-states" {
                return .json(200, #"{"items":[]}"#)
            }
            if req.method == "GET", req.path == "/api/v1/marketplace/catalog" {
                return .json(
                    200,
                    """
                    {
                      "apps": [
                        {
                          "appId": "connector:github",
                          "slug": "github",
                          "kind": "connector",
                          "name": "GitHub",
                          "tagline": "Manage pull requests and issues",
                          "description": "Official GitHub connector",
                          "category": "Developer",
                          "creatorName": "Fabushi",
                          "version": "2.7.1",
                          "brandHex": "#24292F",
                          "transport": "http",
                          "verified": true,
                          "installCount": 888
                        }
                      ],
                      "connections": [
                        {
                          "appId": "connector:github",
                          "name": "GitHub",
                          "status": "connected"
                        }
                      ],
                      "totalApps": 1
                    }
                    """
                )
            }
            if req.method == "GET", req.path == "/api/v1/catalog/appstore" {
                return .json(
                    200,
                    """
                    {
                      "featured": [],
                      "apps": [
                        {
                          "creation_id": "fapp_dharma_globe",
                          "owner_user_id": 707,
                          "kind": "app",
                          "title": "Global Dharma",
                          "summary": "Offline-capable 3D globe mini app",
                          "author_display_name": "Fabushi",
                          "rating_avg": 4.9,
                          "rating_count": 25
                        }
                      ],
                      "mini_apps": [
                        {
                          "bot_user_id": 9002,
                          "bot_username": "GlobalDharmaBot",
                          "short_name": "globe",
                          "title": "Global Dharma Globe",
                          "description": "Live globe experience",
                          "web_url": "https://connect.ombhrum.com/miniapps/globe"
                        }
                      ],
                      "cross_vertical": []
                    }
                    """
                )
            }
            if req.method == "GET", req.path == "/api/v1/catalog/books" {
                return .json(
                    200,
                    """
                    {
                      "items": [
                        {
                          "creation_id": "book_42",
                          "owner_user_id": 707,
                          "kind": "book",
                          "title": "The Rust Mobile Handbook",
                          "summary": "Pure-Rust engines on iOS",
                          "author_display_name": "Alice",
                          "rating_avg": 4.8,
                          "rating_count": 10
                        }
                      ],
                      "total": 1
                    }
                    """
                )
            }
            if req.method == "GET", req.path == "/api/v1/catalog/games" {
                return .json(
                    200,
                    """
                    {
                      "items": [
                        {
                          "creation_id": "game_go_9x9",
                          "owner_user_id": 707,
                          "kind": "game",
                          "title": "9x9 Go Puzzles",
                          "summary": "Daily tactical puzzles",
                          "author_display_name": "GoLab",
                          "rating_avg": 4.7,
                          "rating_count": 18
                        }
                      ],
                      "total": 1
                    }
                    """
                )
            }
            if req.method == "PUT", req.path == "/api/v1/catalog/book_42/state" {
                return .json(
                    200,
                    """
                    {
                      "creation_id": "book_42",
                      "kind": "book",
                      "in_library": true,
                      "favorite": false,
                      "progress_percent": 40.0
                    }
                    """
                )
            }
            if req.method == "GET", req.path == "/api/v1/catalog/book_42/reviews" {
                return .json(200, #"{"items":[],"rating_avg":4.8,"rating_count":10}"#)
            }
            if req.method == "POST", req.path == "/api/v1/catalog/book_42/reviews" {
                return .json(
                    201,
                    """
                    {
                      "review_id": 55,
                      "creation_id": "book_42",
                      "author_display_name": "Alice",
                      "rating": 5,
                      "title": "Super clear",
                      "body": "Great offline architecture notes",
                      "created_at_ms": 1750000001000
                    }
                    """
                )
            }
            if req.method == "GET", req.path == "/api/v1/catalog/game_go_9x9/leaderboard" {
                return .json(
                    200,
                    """
                    {
                      "items": [
                        {
                          "rank": 1,
                          "creation_id": "game_go_9x9",
                          "user_id": 707,
                          "display_name": "Alice",
                          "score": 2100,
                          "achieved_at_ms": 1750000002000
                        }
                      ]
                    }
                    """
                )
            }
            return .json(404, #"{"error":"not_found"}"#)
        }
        defer { server.stop() }

        let dir = try makeTempDir("content_hub_vm")
        let kc = makeIsolatedKeychain("content_hub_vm")
        defer {
            try? kc.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = try await startAuthenticatedCoordinator(
            serverURL: server.baseURLString,
            dir: dir,
            keychain: kc
        )
        let router = makeRouter()
        let vm = FabushiContentHubViewModel(coordinator: coordinator, router: router)
        defer { vm.detachLifecycleHooks() }

        // Marketplace category
        await vm.loadCategory(.marketplace)
        XCTAssertEqual(vm.marketplaceApps.count, 1)
        XCTAssertEqual(vm.marketplaceConnections.count, 1)

        // Mini App Store category + launch CTA routing cleanly through ShellNavigationRouter
        await vm.loadCategory(.miniAppStore)
        XCTAssertEqual(vm.miniApps.count, 1)
        XCTAssertEqual(vm.catalogItems.first?.creationId, "fapp_dharma_globe")

        vm.launchMiniApp(vm.miniApps[0])
        XCTAssertEqual(router.activeRoute, .miniApp(id: "GlobalDharmaBot/globe"))
        XCTAssertEqual(router.presentedMiniAppId, "GlobalDharmaBot/globe")

        // Books category + my-state library toggle + review submission
        await vm.loadCategory(.books)
        XCTAssertEqual(vm.catalogItems.first?.creationId, "book_42")

        let updatedState = await vm.toggleLibraryState(creationId: "book_42", statusLabel: "reading")
        XCTAssertEqual(updatedState?.inLibrary, true)
        XCTAssertEqual(vm.userStatesById["book_42"]?.progressPercent, 40.0)

        await vm.loadReviews(creationId: "book_42")
        let createdReview = await vm.submitReview(
            creationId: "book_42",
            rating: 5,
            title: "Super clear",
            body: "Great offline architecture notes"
        )
        XCTAssertEqual(createdReview?.reviewId, 55)
        XCTAssertEqual(vm.activeReviews.count, 1)

        // Games category + leaderboard
        await vm.loadCategory(.games)
        await vm.loadLeaderboard(creationId: "game_go_9x9")
        XCTAssertEqual(vm.activeLeaderboard.first?.score, 2100)

        await coordinator.shutdown()
    }

    // MARK: - 4. My Creations CRUD, Publish/Sync, Audit Trail & Logout Purge

    func testMyCreationsCrudPublishSyncAuditTrailAndLogoutPurge() async throws {
        let server = try M2bLoopbackHTTPTestServer { req in
            if req.method == "POST", req.path == "/api/v1/creations" {
                return .json(
                    201,
                    """
                    {
                      "creation_id": "cr_707",
                      "owner_user_id": 707,
                      "kind": "book",
                      "title": "Dharma Engineering",
                      "subtitle": "iOS Edition",
                      "summary": "Building native apps cleanly",
                      "author_display_name": "Alice",
                      "version": 1,
                      "cloud_revision": 1,
                      "review_status": "draft",
                      "visibility": "private",
                      "updated_at_ms": 1750000000000
                    }
                    """
                )
            }
            if req.method == "PUT", req.path == "/api/v1/creations/cr_707" {
                return .json(
                    200,
                    """
                    {
                      "creation_id": "cr_707",
                      "owner_user_id": 707,
                      "kind": "book",
                      "title": "Dharma Engineering v2",
                      "subtitle": "iOS Edition",
                      "summary": "Updated summary",
                      "author_display_name": "Alice",
                      "version": 1,
                      "cloud_revision": 2,
                      "review_status": "draft",
                      "visibility": "public",
                      "updated_at_ms": 1750000001000
                    }
                    """
                )
            }
            if req.method == "POST", req.path == "/api/v1/creations/cr_707/submit-review" {
                return .json(
                    200,
                    """
                    {
                      "creation": {
                        "creation_id": "cr_707",
                        "owner_user_id": 707,
                        "kind": "book",
                        "title": "Dharma Engineering v2",
                        "subtitle": "iOS Edition",
                        "summary": "Updated summary",
                        "author_display_name": "Alice",
                        "version": 1,
                        "cloud_revision": 3,
                        "review_status": "pending_review",
                        "visibility": "public",
                        "updated_at_ms": 1750000002000
                      },
                      "validation_errors": []
                    }
                    """
                )
            }
            if req.method == "GET", req.path == "/api/v1/creations/cr_707/audit" {
                return .json(
                    200,
                    """
                    {
                      "items": [
                        {
                          "audit_id": 91,
                          "creation_id": "cr_707",
                          "actor_user_id": 707,
                          "from_status": "draft",
                          "to_status": "pending_review",
                          "action": "submit_review",
                          "notes": "Ready for publication",
                          "created_at_ms": 1750000002000
                        }
                      ]
                    }
                    """
                )
            }
            if req.method == "GET", req.path == "/api/v1/creations/sync" {
                return .json(200, #"{"latest_revision":5,"items":[]}"#)
            }
            if req.method == "DELETE", req.path == "/api/v1/creations/cr_707" {
                return .json(
                    200,
                    #"{"creation_id":"cr_707","kind":"book","review_status":"unpublished","cloud_revision":6}"#
                )
            }
            return .json(404, #"{"error":"not_found"}"#)
        }
        defer { server.stop() }

        let dir = try makeTempDir("creations_crud")
        let kc = makeIsolatedKeychain("creations_crud")
        defer {
            try? kc.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = try await startAuthenticatedCoordinator(
            serverURL: server.baseURLString,
            dir: dir,
            keychain: kc
        )
        let router = makeRouter()
        let vm = FabushiContentHubViewModel(
            coordinator: coordinator,
            router: router,
            initialCategory: "creations"
        )
        defer { vm.detachLifecycleHooks() }

        let created = await vm.createCreation(
            kind: .book,
            title: "Dharma Engineering",
            subtitle: "iOS Edition",
            summary: "Building native apps cleanly",
            authorDisplayName: "Alice",
            visibility: .private
        )
        XCTAssertEqual(created?.creationId, "cr_707")
        XCTAssertEqual(vm.myCreations.count, 1)

        let updated = await vm.updateCreation(
            id: "cr_707",
            title: "Dharma Engineering v2",
            subtitle: "iOS Edition",
            summary: "Updated summary",
            visibility: .public,
            expectedRevision: 1
        )
        XCTAssertEqual(updated?.cloudRevision, 2)
        XCTAssertEqual(vm.myCreations.first?.title, "Dharma Engineering v2")

        let submitted = await vm.submitCreationForReview(id: "cr_707", visibility: .public, notes: "Ready for publication")
        XCTAssertEqual(submitted?.reviewStatus, .pendingReview)

        await vm.loadCreationAudit(id: "cr_707")
        XCTAssertEqual(vm.activeAuditTrail.count, 1)
        XCTAssertEqual(vm.activeAuditTrail.first?.toStatus, .pendingReview)

        await vm.syncMyCreations()
        XCTAssertEqual(vm.latestSyncRevision, 5)

        let deleted = await vm.deleteCreation(id: "cr_707")
        XCTAssertTrue(deleted)
        XCTAssertTrue(vm.myCreations.isEmpty)

        // Verify logout/clearLocalSession purges ViewModel state cleanly
        XCTAssertEqual(vm.activeAuditTrail.count, 1)
        _ = try await coordinator.clearLocalSession()
        XCTAssertTrue(vm.myCreations.isEmpty)
        XCTAssertTrue(vm.activeAuditTrail.isEmpty)
        XCTAssertEqual(vm.latestSyncRevision, 0)

        await coordinator.shutdown()
    }
}
