import Foundation
import Observation

/// Generation-fenced `@MainActor @Observable` ViewModel for Content Hub (Marketplace, Mini App
/// Store, Books, Music, Games) and personal cloud Creations (`creations.*`).
@MainActor
@Observable
public final class FabushiContentHubViewModel {
    @ObservationIgnored public let coordinator: FabushiCoordinator
    @ObservationIgnored public let router: ShellNavigationRouter
    @ObservationIgnored private let purgerId: String

    public var selectedCategory: FabushiContentHubCategory = .marketplace
    public var searchQuery: String = ""
    public var isShowingMyCreations: Bool = false

    public private(set) var featuredItems: [FabushiPublicCatalogItemDto] = []
    public private(set) var catalogItems: [FabushiPublicCatalogItemDto] = []
    public private(set) var miniApps: [FabushiAppStoreMiniAppEntryDto] = []
    public private(set) var marketplaceApps: [FabushiMarketplaceAppDto] = []
    public private(set) var marketplaceConnections: [FabushiMarketplaceConnectionDto] = []
    public private(set) var userStatesById: [String: FabushiUserCreationStateDto] = [:]

    public private(set) var activeDetailItem: FabushiPublicCatalogItemDto? = nil
    public private(set) var activeReviews: [FabushiCreationReviewEntryDto] = []
    public private(set) var activeRatingAvg: Double = 0
    public private(set) var activeRatingCount: Int = 0
    public private(set) var activeLeaderboard: [FabushiGameLeaderboardEntryDto] = []

    public private(set) var myCreations: [FabushiUserCreationDto] = []
    public private(set) var latestSyncRevision: Int64 = 0
    public private(set) var activeAuditTrail: [FabushiCreationAuditEntryDto] = []
    public var creationsStatusFilter: FabushiCreationReviewStatus? = nil

    public private(set) var isLoading: Bool = false
    public private(set) var isSubmitting: Bool = false
    public private(set) var isServingCachedData: Bool = false
    public var errorMessage: String? = nil

    public init(
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        initialCategory: String? = nil
    ) {
        self.coordinator = coordinator
        self.router = router
        self.purgerId = "fabushi.v271.contenthub.\(UUID().uuidString)"
        if let raw = initialCategory?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           raw == "creations" || raw == "my_creations" || raw == "my-creations" {
            self.isShowingMyCreations = true
        } else {
            self.selectedCategory = FabushiContentHubCategory(parsing: initialCategory)
        }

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
        searchQuery = ""
        featuredItems = []
        catalogItems = []
        miniApps = []
        marketplaceApps = []
        marketplaceConnections = []
        userStatesById = [:]
        activeDetailItem = nil
        activeReviews = []
        activeRatingAvg = 0
        activeRatingCount = 0
        activeLeaderboard = []
        myCreations = []
        latestSyncRevision = 0
        activeAuditTrail = []
        creationsStatusFilter = nil
        isLoading = false
        isSubmitting = false
        isServingCachedData = false
        errorMessage = nil
    }

    public var filteredMyCreations: [FabushiUserCreationDto] {
        guard let filter = creationsStatusFilter else { return myCreations }
        return myCreations.filter { $0.reviewStatus == filter }
    }

    // MARK: - Category Loading & Search

    private struct CatalogQueryParams: Encodable, Sendable {
        let q: String?
        let sort: String?
        let limit: Int
    }

    public func bootstrap(initialCategory: String? = nil, itemId: String? = nil) async {
        if let raw = initialCategory?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty {
            if raw == "creations" || raw == "my_creations" {
                isShowingMyCreations = true
            } else {
                selectedCategory = FabushiContentHubCategory(parsing: raw)
            }
        }
        await loadMyStates()
        if isShowingMyCreations {
            await loadMyCreations()
        } else {
            await loadCategory(selectedCategory)
        }
        if let itemId, !itemId.isEmpty {
            await loadItemDetail(creationId: itemId)
        }
    }

    public func loadCategory(_ category: FabushiContentHubCategory? = nil, query: String? = nil) async {
        guard coordinator.isStarted else { return }
        if let category {
            selectedCategory = category
        }
        let effectiveQuery = (query ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        let qOpt = effectiveQuery.isEmpty ? nil : effectiveQuery

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            switch selectedCategory {
            case .marketplace:
                let response: FabushiMarketplaceCatalogResponse = try await coordinator.dispatchFenced(
                    method: FabushiRPCNamespace.catalog.method("marketplace"),
                    params: CatalogQueryParams(q: qOpt, sort: nil, limit: 60)
                )
                marketplaceApps = response.apps
                marketplaceConnections = response.connections
                isServingCachedData = response.isCached

            case .miniAppStore:
                let response: FabushiAppStoreCatalogResponse = try await coordinator.dispatchFenced(
                    method: FabushiRPCNamespace.catalog.method("appstore"),
                    params: CatalogQueryParams(q: qOpt, sort: "featured", limit: 40)
                )
                featuredItems = response.featured.isEmpty ? Array(response.apps.prefix(5)) : response.featured
                catalogItems = response.apps
                miniApps = response.miniApps
                isServingCachedData = response.isCached

            case .books, .music, .games:
                let response: FabushiCatalogQueryResponse = try await coordinator.dispatchFenced(
                    method: FabushiRPCNamespace.catalog.method(selectedCategory.rpcAction),
                    params: CatalogQueryParams(q: qOpt, sort: "featured", limit: 40)
                )
                catalogItems = response.items
                featuredItems = Array(response.items.prefix(5))
                isServingCachedData = response.isCached
            }
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Item Detail, My States (Bookmark / Reading / Playing / Installed), Reviews & Leaderboard

    private struct IdParams: Encodable, Sendable {
        let id: String
    }

    private struct UpsertStateParams: Encodable, Sendable {
        let id: String
        let inLibrary: Bool?
        let favorite: Bool?
        let progressPercent: Double?
        let stateJson: FabushiJSONValue?

        enum CodingKeys: String, CodingKey {
            case id
            case inLibrary = "in_library"
            case favorite
            case progressPercent = "progress_percent"
            case stateJson = "state_json"
        }
    }

    private struct CreateReviewParams: Encodable, Sendable {
        let id: String
        let rating: Int
        let title: String?
        let body: String
    }

    private struct SubmitScoreParams: Encodable, Sendable {
        let id: String
        let score: Int64
    }

    public func loadMyStates() async {
        guard coordinator.isStarted else { return }
        do {
            let response: FabushiUserCreationStatesResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.catalog.method("myStates"),
                params: FabushiEmptyParams()
            )
            var mapped: [String: FabushiUserCreationStateDto] = [:]
            for item in response.items {
                mapped[item.creationId] = item
            }
            userStatesById = mapped
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func loadItemDetail(creationId: String) async {
        guard coordinator.isStarted else { return }
        if let existing = catalogItems.first(where: { $0.creationId == creationId })
            ?? featuredItems.first(where: { $0.creationId == creationId }) {
            activeDetailItem = existing
        } else {
            do {
                let fetched: FabushiPublicCatalogItemDto = try await coordinator.dispatchFenced(
                    method: FabushiRPCNamespace.catalog.method("detail"),
                    params: IdParams(id: creationId)
                )
                activeDetailItem = fetched
            } catch {
                if !isCancellationOrStale(error) {
                    errorMessage = error.localizedDescription
                }
            }
        }
        await loadReviews(creationId: creationId)
        if activeDetailItem?.kind == .game || selectedCategory == .games {
            await loadLeaderboard(creationId: creationId)
        } else {
            activeLeaderboard = []
        }
    }

    @discardableResult
    public func toggleLibraryState(
        creationId: String,
        statusLabel: String? = nil
    ) async -> FabushiUserCreationStateDto? {
        guard coordinator.isStarted else { return nil }
        let existing = userStatesById[creationId]
        let nextInLibrary = !(existing?.inLibrary ?? false)
        let statePayload: FabushiJSONValue? = statusLabel.map { .object(["status": .string($0)]) }

        do {
            let updated: FabushiUserCreationStateDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.catalog.method("upsertState"),
                params: UpsertStateParams(
                    id: creationId,
                    inLibrary: nextInLibrary,
                    favorite: existing?.favorite,
                    progressPercent: existing?.progressPercent,
                    stateJson: statePayload
                )
            )
            userStatesById[creationId] = updated
            return updated
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    @discardableResult
    public func updateProgress(
        creationId: String,
        progressPercent: Double,
        statusLabel: String? = nil
    ) async -> FabushiUserCreationStateDto? {
        guard coordinator.isStarted else { return nil }
        let existing = userStatesById[creationId]
        let statePayload: FabushiJSONValue? = statusLabel.map { .object(["status": .string($0)]) }
        do {
            let updated: FabushiUserCreationStateDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.catalog.method("upsertState"),
                params: UpsertStateParams(
                    id: creationId,
                    inLibrary: true,
                    favorite: existing?.favorite,
                    progressPercent: min(max(progressPercent, 0), 100),
                    stateJson: statePayload
                )
            )
            userStatesById[creationId] = updated
            return updated
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    public func loadReviews(creationId: String) async {
        guard coordinator.isStarted else { return }
        do {
            let response: FabushiCreationReviewsResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.catalog.method("listReviews"),
                params: IdParams(id: creationId)
            )
            activeReviews = response.items
            activeRatingAvg = response.ratingAvg
            activeRatingCount = response.ratingCount
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    public func submitReview(
        creationId: String,
        rating: Int,
        title: String?,
        body: String
    ) async -> FabushiCreationReviewEntryDto? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let created: FabushiCreationReviewEntryDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.catalog.method("createReview"),
                params: CreateReviewParams(
                    id: creationId,
                    rating: min(max(rating, 1), 5),
                    title: (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil,
                    body: body
                )
            )
            activeReviews.insert(created, at: 0)
            activeRatingCount += 1
            return created
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    public func loadLeaderboard(creationId: String) async {
        guard coordinator.isStarted else { return }
        do {
            let response: FabushiGameLeaderboardResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.catalog.method("leaderboard"),
                params: IdParams(id: creationId)
            )
            activeLeaderboard = response.items
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    public func submitGameScore(creationId: String, score: Int64) async -> FabushiGameLeaderboardEntryDto? {
        guard coordinator.isStarted else { return nil }
        do {
            let entry: FabushiGameLeaderboardEntryDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.catalog.method("submitScore"),
                params: SubmitScoreParams(id: creationId, score: score)
            )
            activeLeaderboard.removeAll { $0.userId == entry.userId }
            activeLeaderboard.append(entry)
            activeLeaderboard.sort { $0.score > $1.score }
            return entry
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    // MARK: - Launch `.fapp` / Mini App Routing via `ShellNavigationRouter`

    public func launchMiniApp(_ miniApp: FabushiAppStoreMiniAppEntryDto) {
        router.navigate(to: .miniApp(id: miniApp.launchIdentifier), coordinator: coordinator)
    }

    public func launchCatalogApp(_ item: FabushiPublicCatalogItemDto) {
        router.navigate(to: .miniApp(id: item.creationId), coordinator: coordinator)
    }

    // MARK: - My Creations CRUD, Sync, Publish & Audit Trail

    private struct SyncParams: Encodable, Sendable {
        let sinceRevision: Int64

        enum CodingKeys: String, CodingKey {
            case sinceRevision = "since_revision"
        }
    }

    private struct CreateCreationParams: Encodable, Sendable {
        let kind: String
        let title: String
        let subtitle: String
        let summary: String
        let authorDisplayName: String
        let visibility: String

        enum CodingKeys: String, CodingKey {
            case kind
            case title
            case subtitle
            case summary
            case authorDisplayName = "author_display_name"
            case visibility
        }
    }

    private struct UpdateCreationParams: Encodable, Sendable {
        let id: String
        let title: String?
        let subtitle: String?
        let summary: String?
        let visibility: String?
        let expectedRevision: Int64?

        enum CodingKeys: String, CodingKey {
            case id
            case title
            case subtitle
            case summary
            case visibility
            case expectedRevision = "expected_revision"
        }
    }

    private struct SubmitReviewParams: Encodable, Sendable {
        let id: String
        let visibility: String
        let notes: String?
    }

    public func loadMyCreations() async {
        guard coordinator.isStarted else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let response: FabushiCreationListResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.creations.method("listMy"),
                params: FabushiEmptyParams()
            )
            myCreations = response.items
            latestSyncRevision = max(latestSyncRevision, response.latestRevision)
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func syncMyCreations() async {
        guard coordinator.isStarted else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let response: FabushiCreationListResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.creations.method("sync"),
                params: SyncParams(sinceRevision: latestSyncRevision)
            )
            latestSyncRevision = max(latestSyncRevision, response.latestRevision)
            for item in response.items {
                if let idx = myCreations.firstIndex(where: { $0.creationId == item.creationId }) {
                    myCreations[idx] = item
                } else {
                    myCreations.insert(item, at: 0)
                }
            }
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    public func createCreation(
        kind: FabushiCreationKind,
        title: String,
        subtitle: String = "",
        summary: String,
        authorDisplayName: String,
        visibility: FabushiCreationVisibility = .private
    ) async -> FabushiUserCreationDto? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        do {
            let created: FabushiUserCreationDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.creations.method("create"),
                params: CreateCreationParams(
                    kind: kind.rawValue,
                    title: title,
                    subtitle: subtitle,
                    summary: summary,
                    authorDisplayName: authorDisplayName,
                    visibility: visibility.rawValue
                )
            )
            myCreations.insert(created, at: 0)
            latestSyncRevision = max(latestSyncRevision, created.cloudRevision)
            return created
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    @discardableResult
    public func updateCreation(
        id: String,
        title: String?,
        subtitle: String?,
        summary: String?,
        visibility: FabushiCreationVisibility?,
        expectedRevision: Int64?
    ) async -> FabushiUserCreationDto? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        do {
            let updated: FabushiUserCreationDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.creations.method("update"),
                params: UpdateCreationParams(
                    id: id,
                    title: title,
                    subtitle: subtitle,
                    summary: summary,
                    visibility: visibility?.rawValue,
                    expectedRevision: expectedRevision
                )
            )
            replaceCreationInMemory(updated)
            return updated
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    @discardableResult
    public func deleteCreation(id: String) async -> Bool {
        guard coordinator.isStarted else { return false }
        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.creations.method("delete"),
                params: IdParams(id: id)
            )
            myCreations.removeAll { $0.creationId == id }
            return true
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    @discardableResult
    public func submitCreationForReview(
        id: String,
        visibility: FabushiCreationVisibility = .public,
        notes: String? = nil
    ) async -> FabushiUserCreationDto? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        do {
            let response: FabushiSubmitReviewResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.creations.method("submitReview"),
                params: SubmitReviewParams(id: id, visibility: visibility.rawValue, notes: notes)
            )
            replaceCreationInMemory(response.creation)
            return response.creation
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    @discardableResult
    public func withdrawCreationReview(id: String) async -> FabushiUserCreationDto? {
        guard coordinator.isStarted else { return nil }
        do {
            let updated: FabushiUserCreationDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.creations.method("withdrawReview"),
                params: IdParams(id: id)
            )
            replaceCreationInMemory(updated)
            return updated
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    @discardableResult
    public func unpublishCreation(id: String) async -> FabushiUserCreationDto? {
        guard coordinator.isStarted else { return nil }
        do {
            let updated: FabushiUserCreationDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.creations.method("unpublish"),
                params: IdParams(id: id)
            )
            replaceCreationInMemory(updated)
            return updated
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    public func loadCreationAudit(id: String) async {
        guard coordinator.isStarted else { return }
        do {
            let response: FabushiCreationAuditListResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.creations.method("audit"),
                params: IdParams(id: id)
            )
            activeAuditTrail = response.items
        } catch {
            if !isCancellationOrStale(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Helpers

    private func replaceCreationInMemory(_ creation: FabushiUserCreationDto) {
        latestSyncRevision = max(latestSyncRevision, creation.cloudRevision)
        if let idx = myCreations.firstIndex(where: { $0.creationId == creation.creationId }) {
            myCreations[idx] = creation
        } else {
            myCreations.insert(creation, at: 0)
        }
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
