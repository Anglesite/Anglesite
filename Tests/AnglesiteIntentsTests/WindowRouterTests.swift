import Testing
@testable import AnglesiteIntents

/// `.serialized` because every test mutates the `WindowRouter.shared` singleton (`requested` +
/// `pendingNavigation`); without it Swift Testing may run them concurrently and one test's writes
/// can clobber another's assertions. Matches the `ContentPipelineE2E` suite's serialization.
@MainActor
@Suite(.serialized)
struct WindowRouterTests {
    /// Reset the shared singleton's state for the site ids a test touches.
    private func freshRouter() -> WindowRouter {
        let router = WindowRouter.shared
        router.requested = nil
        for id in ["siteA", "siteB", "siteC"] {
            _ = router.consumeNavigation(for: id)
            _ = router.consumeDesignInterviewRequest(for: id)
            _ = router.consumeBlockedPublishDetailsRequest(for: id)
        }
        return router
    }

    @Test("requestOpen with a route sets the open trigger and stores the route once")
    func requestOpenWithRoute() {
        let router = freshRouter()
        router.requestOpen(siteID: "siteA", route: "/about")
        #expect(router.requested == "siteA")
        #expect(router.consumeNavigation(for: "siteA") == "/about")   // navigate to the route
        #expect(router.consumeNavigation(for: "siteA") == nil)        // consumed once → absent
    }

    @Test("requestOpen without a route records a reset-to-root request")
    func requestOpenNoRouteResetsToRoot() {
        let router = freshRouter()
        router.requestOpen(siteID: "siteB")
        #expect(router.requested == "siteB")
        // Present-but-nil ("reset the preview to the site root"), distinct from "nothing pending".
        guard case .some(let route) = router.consumeNavigation(for: "siteB") else {
            Issue.record("expected a pending reset entry for siteB")
            return
        }
        #expect(route == nil)
        #expect(router.consumeNavigation(for: "siteB") == nil)        // consumed once → absent
    }

    @Test("a navigation requested for one site is not consumed by another")
    func navigationIsPerSite() {
        let router = freshRouter()
        router.requestOpen(siteID: "siteA", route: "/contact")
        #expect(router.consumeNavigation(for: "siteB") == nil)
        #expect(router.consumeNavigation(for: "siteA") == "/contact")
    }

    @Test("re-requesting a site overwrites the still-pending navigation (last wins)")
    func reRequestOverwrites() {
        let router = freshRouter()
        router.requestOpen(siteID: "siteA", route: "/about")
        router.requestOpen(siteID: "siteA", route: "/contact")
        #expect(router.consumeNavigation(for: "siteA") == "/contact")
        #expect(router.consumeNavigation(for: "siteA") == nil)
    }

    @Test("with a window to open from, requestOpen opens the site at once and keeps its page (#2758)")
    func requestOpenOpensFromAnyWindow() {
        let router = freshRouter()
        defer { router.openSiteWindow = nil }
        var opened: [String] = []
        router.requestOpen(siteID: "siteA", route: "/about")
        router.openSiteWindow = { opened.append($0) }
        router.openRequestedSite()   // the first window appears while a request waits
        router.requestOpen(siteID: "siteB", route: "/contact")
        #expect(opened == ["siteA", "siteB"])
        #expect(router.requested == nil)
        #expect(router.consumeNavigation(for: "siteB") == "/contact")
        router.openRequestedSite()
        #expect(opened.count == 2, "a request opens one window")
    }

    @Test("each kind of request opens the window, and none is left for a later window (#2758)")
    func everyRequestIsTaken() {
        let router = freshRouter()
        defer { router.openSiteWindow = nil }
        var opened: [String] = []
        router.openSiteWindow = { opened.append($0) }

        router.requestDesignInterview(siteID: "siteA")
        router.requestBlockedPublishDetails(siteID: "siteB")
        router.requestFocus(siteID: "siteC")
        #expect(opened == ["siteA", "siteB", "siteC"])
        #expect(router.requested == nil)
        #expect(router.consumeDesignInterviewRequest(for: "siteA"))
        #expect(router.consumeBlockedPublishDetailsRequest(for: "siteB"))
        #expect(router.pendingNavigation["siteC"] == nil, "a focus leaves the preview's page alone")
    }

    @Test("requestDesignInterview sets the open trigger and records a pending request once")
    func requestDesignInterviewSetsPendingRequest() {
        let router = freshRouter()
        router.requestDesignInterview(siteID: "siteA")
        #expect(router.requested == "siteA")
        #expect(router.consumeDesignInterviewRequest(for: "siteA"))
        #expect(!router.consumeDesignInterviewRequest(for: "siteA"))   // consumed once → false
    }

    @Test("a design-interview request for one site is not consumed by another")
    func designInterviewRequestIsPerSite() {
        let router = freshRouter()
        router.requestDesignInterview(siteID: "siteA")
        #expect(!router.consumeDesignInterviewRequest(for: "siteB"))
        #expect(router.consumeDesignInterviewRequest(for: "siteA"))
    }

    @Test("requestBlockedPublishDetails sets the open trigger and records a per-site request once (#2288)")
    func requestBlockedPublishDetailsSetsPendingRequest() {
        let router = freshRouter()
        router.requestBlockedPublishDetails(siteID: "siteA")
        #expect(router.requested == "siteA")
        #expect(!router.consumeBlockedPublishDetailsRequest(for: "siteB"))
        #expect(router.consumeBlockedPublishDetailsRequest(for: "siteA"))
        #expect(!router.consumeBlockedPublishDetailsRequest(for: "siteA"))   // consumed once → false
        #expect(router.consumeNavigation(for: "siteA") == nil)               // the preview route is untouched
    }

    @Test("a new site request carries the owner's words once, and a plain one has none")
    func newSiteRequestCarriesThePurpose() {
        let router = freshRouter()
        router.requestNewSite(purpose: "I tune pianos")
        #expect(router.newSiteRequested)
        #expect(router.consumeNewSiteRequest() == "I tune pianos")
        #expect(!router.newSiteRequested && router.consumeNewSiteRequest().isEmpty)

        router.requestNewSite(purpose: "I tune pianos")
        router.requestNewSite()   // File ▸ New Site, before the launcher took the first request
        #expect(router.consumeNewSiteRequest().isEmpty)
    }

    #if os(macOS)
    @Test("Start a New Site asks for the window with the owner's words, and makes nothing")
    func newSiteIntentRequestsTheWindow() async throws {
        let router = freshRouter()
        var intent = NewSiteIntent()
        intent.purpose = "I tune pianos"
        _ = try await intent.perform()
        #expect(router.newSiteRequested)
        #expect(router.consumeNewSiteRequest() == "I tune pianos")
    }
    #endif
}
