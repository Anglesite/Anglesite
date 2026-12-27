import Testing
import Foundation
@testable import AnglesiteCore
@testable import AnglesiteIntents

extension AppIntentsTests {
    @Suite("OpenSiteIntent")
    struct OpenSiteIntentTests {
        // OpenSiteIntent doesn't touch SiteOperations — no override needed. The intent's
        // only observable side effect is mutating `WindowRouter.shared.requested`.
        @Test("sets WindowRouter.shared.requested to the site id")
        @MainActor
        func setsWindowRouterRequestedToSiteID() async throws {
            WindowRouter.shared.requested = nil   // reset between runs
            let site = TestStore.site(id: "s1", name: "Portfolio")
            var intent = OpenSiteIntent()
            intent.target = SiteEntity(site)
            _ = try await intent.perform()
            #expect(WindowRouter.shared.requested == "s1")
        }

        @Test("Open Page asks for its site's window at the page's address (#2758)")
        @MainActor
        func openPageRequestsItsRoute() async throws {
            WindowRouter.shared.requested = nil
            var intent = OpenPageIntent()
            intent.target = PageEntity(AppIntentsTests.gPage(site: "open-page-site", route: "/contact"))
            _ = try await intent.perform()
            #expect(WindowRouter.shared.requested == "open-page-site")
            #expect(WindowRouter.shared.consumeNavigation(for: "open-page-site") == "/contact")
        }

        @Test("Open Post asks for the address that the site gives the post, also for a draft (#2758)")
        @MainActor
        func openPostRequestsItsRoute() async throws {
            let graph = SiteContentGraph()
            let post = SiteContentGraph.Post(
                id: "open-post-site:post:projects/bridge", siteID: "open-post-site", collection: "projects",
                slug: "bridge", title: "Bridge", draft: true, publishDate: nil, tags: [],
                filePath: "src/content/projects/bridge.md", lastModified: AppIntentsTests.t0, routeBase: "/work/")
            await graph.upsertPost(post)
            try await ContentGraphOverride.$scoped.withValue(graph) {
                var intent = OpenPostIntent()
                intent.target = PostEntity(post)
                _ = try await intent.perform()
            }
            #expect(WindowRouter.shared.consumeNavigation(for: "open-post-site") == "/work/bridge/")
        }

        @Test("a post that is gone opens its site")
        @MainActor
        func openMissingPostOpensTheSite() async throws {
            try await ContentGraphOverride.$scoped.withValue(SiteContentGraph()) {
                var intent = OpenPostIntent()
                intent.target = PostEntity(AppIntentsTests.gPost(site: "open-gone-site"))
                _ = try await intent.perform()
            }
            guard case .some(.none) = WindowRouter.shared.consumeNavigation(for: "open-gone-site") else {
                Issue.record("expected a request for the site's first page")
                return
            }
        }

        @Test("SiteEntity maps id and directory from SiteStore.Site")
        func siteEntityMapping() async throws {
            let site = TestStore.site(id: "site-uuid-123", name: "My Project", path: "/tmp/MyProject")
            let entity = SiteEntity(site)
            #expect(entity.id == site.id)
            // Compare against the production-derived value, not a reconstructed string, so this
            // stays correct if TestStore's package-URL derivation changes (#259).
            #expect(entity.directory == site.packageURL)
        }
    }
}
