import SwiftUI

/// Concrete Milestone B Pillar 4 module provider implementing ALL 3 sealed factories of
/// `CommunityHubModuleProviding` (`FabushiFeatureModuleProtocols.swift`).
///
/// Designed for 1-line Wave 2 registration in `FabushiSceneRoot.swift`:
/// ```swift
/// FabushiFeatureModuleRegistry.shared.register(communityHub: FabushiCommunityHubModule())
/// ```
@MainActor
public final class FabushiCommunityHubModule: CommunityHubModuleProviding {
    public init() {}

    public func makeCommunityFeedView(
        initialTab: String?,
        postId: String?,
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter
    ) -> AnyView {
        AnyView(
            FabushiCommunityFeedView(
                initialTab: initialTab,
                postId: postId,
                coordinator: coordinator,
                router: router
            )
        )
    }

    public func makeContentHubView(
        initialCategory: String?,
        itemId: String?,
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter
    ) -> AnyView {
        AnyView(
            FabushiContentHubView(
                initialCategory: initialCategory,
                itemId: itemId,
                coordinator: coordinator,
                router: router
            )
        )
    }

    public func makeMyCreationsView(
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter
    ) -> AnyView {
        AnyView(
            FabushiMyCreationsView(
                coordinator: coordinator,
                router: router
            )
        )
    }
}
