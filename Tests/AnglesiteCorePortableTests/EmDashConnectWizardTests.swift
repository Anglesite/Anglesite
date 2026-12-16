// Portable target: the New Site wizard's "connect an EmDash site I already have" path (#2106)
// is model and scaffolder logic over injected seams, and this target runs on the Linux CI leg.
import AnglesiteSiteModel
import Foundation
import Synchronization
import Testing
@testable import AnglesiteCore

@MainActor
@Suite("New Site: connecting an existing EmDash install (#2106)")
struct EmDashConnectWizardTests {
    nonisolated private static func install(_ name: String, problem: EmDashInstall.Problem? = nil, codePlugins: [String] = []) -> EmDashInstall {
        EmDashInstall(
            workerName: name, databaseName: "\(name)-db", databaseID: "db-\(name)", mediaBucketName: "\(name)-media",
            sessionKVNamespaceID: nil, hasWorkerLoader: false, marketplacePlugins: ["seo"], codePlugins: codePlugins,
            problem: problem)
    }

    private static func search(
        token: String? = "tok", account: String? = "acct",
        installs: @escaping @Sendable () throws -> [EmDashInstall] = { [] }
    ) -> EmDashInstallSearch {
        EmDashInstallSearch(
            tokenSource: { token }, accountIDSource: { _ in account }, installsSource: { _, _ in try installs() })
    }

    @Test("without a Cloudflare sign-in the owner is asked to sign in")
    func needsSignIn() async {
        let search = Self.search(token: nil)
        await search.search()
        #expect(search.state == .needsSignIn)
    }

    @Test("the only connectable install is picked; a pick that's still there is kept")
    func picksSoleConnectable() async {
        let news = Self.install("news")
        let broken = Self.install("old", problem: .mediaBucketUnclear)
        let search = Self.search(installs: { [broken, news] })
        await search.search()
        #expect(search.state == .found([broken, news]))
        #expect(search.selectedWorkerName == "news")
        #expect(search.connectableSelection == news)

        let both = Self.search(installs: { [news, Self.install("zine")] })
        both.selectedWorkerName = "zine"
        await both.search()
        #expect(both.selectedWorkerName == "zine")

        // An install that can't be connected can be picked to read why, but never connected.
        both.selectedWorkerName = nil
        let onlyBroken = Self.search(installs: { [broken] })
        await onlyBroken.search()
        #expect(onlyBroken.selectedWorkerName == nil)
        onlyBroken.selectedWorkerName = "old"
        #expect(onlyBroken.selectedInstall == broken)
        #expect(onlyBroken.connectableSelection == nil)
    }

    @Test("each way the search can fail is reported as its own state")
    func failures() async {
        let noAccount = Self.search(account: nil)
        await noAccount.search()
        #expect(noAccount.state == .failed(.noAccount))

        let cases: [(any Error, EmDashInstallSearch.State)] = [
            (EmDashInstallFinder.FindError.cannotReadDatabases, .failed(.cannotReadDatabases)),
            (CloudflareError.unauthorized, .failed(.signInRefused)),
            (CloudflareError.http(status: 500), .failed(.unavailable)),
            (CancellationError(), .idle),
        ]
        for (error, expected) in cases {
            let search = Self.search(installs: { throw error })
            await search.search()
            #expect(search.state == expected, "\(error)")
        }

        let signIn = Self.search()
        signIn.signInFailed()
        #expect(signIn.state == .failed(.signInFailed))
    }

    @Test("an account lookup that fails is not 'no account': it is refused or unavailable, with detail (#2481 review)")
    func accountLookupFailures() async {
        let cases: [(any Error, EmDashInstallSearch.State)] = [
            (CloudflareError.unauthorized, .failed(.signInRefused)),
            (CloudflareError.http(status: 503), .failed(.unavailable)),
            (URLError(.notConnectedToInternet), .failed(.unavailable)),
            (CancellationError(), .idle),
        ]
        for (error, expected) in cases {
            let search = EmDashInstallSearch(
                tokenSource: { "tok" }, accountIDSource: { _ in throw error }, installsSource: { _, _ in [] })
            await search.search()
            #expect(search.state == expected, "\(error)")
            if case .failed = expected {
                #expect(search.failureDetail == OwnerPhrasing.technicalDetail(for: error), "\(error)")
            } else {
                #expect(search.failureDetail == nil, "\(error)")
            }
        }
    }

    @Test("a failed search keeps the error's technical text for Show Details, and a new search clears it (#2292)")
    func failureDetail() async {
        // One instance, three searches: it fails with an error, then succeeds, then fails again
        // with no underlying error (no account). Each later search must clear the earlier detail.
        let error = CloudflareError.http(status: 500)
        let attempt = Mutex(0)
        let search = EmDashInstallSearch(
            tokenSource: { "tok" },
            accountIDSource: { _ in attempt.withLock { $0 } == 3 ? nil : "acct" },
            installsSource: { _, _ in
                if attempt.withLock({ $0 }) == 1 { throw error }
                return []
            })

        attempt.withLock { $0 = 1 }
        await search.search()
        #expect(search.state == .failed(.unavailable))
        #expect(search.failureDetail == OwnerPhrasing.technicalDetail(for: error))
        #expect(search.failureDetail?.contains("500") == true)

        attempt.withLock { $0 = 2 }
        await search.search()
        #expect(search.state == .found([]))
        #expect(search.failureDetail == nil)

        attempt.withLock { $0 = 1 }
        await search.search()
        #expect(search.failureDetail != nil)
        attempt.withLock { $0 = 3 }
        await search.search()
        #expect(search.state == .failed(.noAccount))
        #expect(search.failureDetail == nil)

        // The app's sign-in hands its own detail over; a reset drops it.
        let signIn = Self.search()
        signIn.signInFailed(detail: "callback denied")
        #expect(signIn.failureDetail == "callback denied")
        signIn.reset()
        #expect(signIn.failureDetail == nil)
    }

    /// Runs `search` until it's waiting on a source, cancels it, and returns the state it leaves.
    private static func cancelMidSearch(_ search: EmDashInstallSearch) async -> EmDashInstallSearch.State {
        let task = Task { await search.search() }
        for _ in 0..<1_000 where search.state != .searching { await Task.yield() }
        task.cancel()
        await task.value
        return search.state
    }

    @Test("cancelling a search, at any step, leaves it idle rather than failed")
    func cancellationIsIdle() async {
        let neverEnding: @Sendable () async throws -> Void = {
            try await Task.sleep(for: .seconds(3_600)) // sleep-is-subject: a source that only ever ends by cancellation
        }
        let duringToken = EmDashInstallSearch(
            tokenSource: { try await neverEnding(); return "tok" },
            accountIDSource: { _ in "acct" }, installsSource: { _, _ in [] })
        #expect(await Self.cancelMidSearch(duringToken) == .idle)

        let duringAccount = EmDashInstallSearch(
            tokenSource: { "tok" },
            accountIDSource: { _ in try? await neverEnding(); return nil },
            installsSource: { _, _ in [] })
        #expect(await Self.cancelMidSearch(duringAccount) == .idle)

        let duringInstalls = EmDashInstallSearch(
            tokenSource: { "tok" }, accountIDSource: { _ in "acct" },
            installsSource: { _, _ in try await neverEnding(); return [] })
        #expect(await Self.cancelMidSearch(duringInstalls) == .idle)
    }

    @Test("a later search supersedes an earlier one, and switching away resets it")
    func supersedingAndReset() async throws {
        final class Gate: @unchecked Sendable {
            var calls = 0
        }
        let gate = Gate()
        let news = Self.install("news")
        // The first search's results arrive after the second search has finished.
        let search = EmDashInstallSearch(
            tokenSource: { "tok" }, accountIDSource: { _ in "acct" },
            installsSource: { _, _ in
                gate.calls += 1
                if gate.calls == 1 {
                    try? await Task.sleep(for: .milliseconds(200)) // sleep-is-subject: the slower, superseded search
                    return []
                }
                return [news]
            })
        let first = Task { await search.search() }
        // Until the first search is inside its (slow) installs call.
        for _ in 0..<100_000 where gate.calls == 0 { await Task.yield() }
        await search.search()
        await first.value
        #expect(search.state == .found([news]), "the superseded search's empty result is dropped")

        let catalog = ThemeCatalog(themes: [Theme(id: "classic", name: "Classic", blurb: "", swatch: [], cssVars: [:])])
        let model = NewSiteWizardModel(catalog: catalog, isNameTaken: { _ in false }, emdashSearch: Self.search(token: nil))
        model.draft.siteKind = .emdash
        model.connectsExistingEmDash = true
        await model.emdashSearch.search()
        #expect(model.emdashSearch.state == .needsSignIn)
        model.connectsExistingEmDash = false
        #expect(model.emdashSearch.state == .idle)
    }

    @Test("a pick whose install is gone on a later search is dropped")
    func stalePickDropped() async {
        final class Installs: @unchecked Sendable { var list: [EmDashInstall] = [] }
        let installs = Installs()
        installs.list = [Self.install("news"), Self.install("zine")]
        let search = Self.search(installs: { installs.list })
        await search.search()
        search.selectedWorkerName = "zine"
        installs.list = [Self.install("news"), Self.install("blog")]
        await search.search()
        #expect(search.selectedWorkerName == nil)
        #expect(search.connectableSelection == nil)
    }

    @Test("the pre-connect notice names code plugins and marketplace plugins with nowhere to run")
    func pluginsThatStop() {
        let install = Self.install("news", codePlugins: ["audit-log"])
        #expect(install.pluginsThatStop == ["audit-log", "seo"])
    }

    @Test("Create waits for a connectable pick, only when connecting an EmDash site")
    func createGate() async {
        let catalog = ThemeCatalog(themes: [Theme(id: "classic", name: "Classic", blurb: "", swatch: [], cssVars: [:])])
        let news = Self.install("news")
        let model = NewSiteWizardModel(catalog: catalog, isNameTaken: { _ in false }, emdashSearch: Self.search(installs: { [news] }))
        #expect(model.canCreate)

        model.connectsExistingEmDash = true
        #expect(model.canCreate, "an Anglesite site ignores the EmDash choice")
        #expect(model.emdashInstallToConnect == nil)

        model.draft.siteKind = .emdash
        #expect(!model.canCreate)
        await model.emdashSearch.search()
        #expect(model.canCreate)
        #expect(model.emdashInstallToConnect == news)

        model.connectsExistingEmDash = false
        #expect(model.emdashInstallToConnect == nil)
    }

    @Test("scaffolding a connected EmDash draft records the install before the first commit")
    func scaffoldsConnection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("connect-wizard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let template = root.appendingPathComponent("Template", isDirectory: true)
        try FileManager.default.createDirectory(at: template.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: template.appendingPathComponent("emdash"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: template.appendingPathComponent("package.json"))
        try Data("// overlay config\n".utf8).write(to: template.appendingPathComponent("emdash/astro.config.ts"))

        // What `.site-config` said when the initial commit was made.
        final class Commits: @unchecked Sendable { var siteConfig: String? }
        let commits = Commits()
        let scaffolder = SiteScaffolder(
            sitesRoot: root,
            templateURL: template,
            catalog: ThemeCatalog(themes: []),
            run: { _, args, _ in
                let source = URL(fileURLWithPath: args.last ?? "")
                try Data("// template config\n".utf8).write(to: source.appendingPathComponent("astro.config.ts"))
                return .init(stdout: "", stderr: "", exitCode: 0)
            },
            gitInit: { _ in },
            gitCommit: { source in
                commits.siteConfig = try? String(contentsOf: source.appendingPathComponent(".site-config"), encoding: .utf8)
            },
            register: { try SiteStore.Site.make(package: $0) },
            attributionsLoader: { _ in [] },
            appVersion: { "1.0.0" },
            hostLanguage: { "en" }
        )

        let install = Self.install("news_room")
        var failure: String?
        for await step in scaffolder.scaffold(NewSiteDraft(siteType: .blog, name: "News", siteKind: .emdash, emdashInstall: install)) {
            if case .failed(_, _, let detail) = step { failure = detail }
        }
        #expect(failure == nil)

        let package = AnglesitePackage(url: root.appendingPathComponent("news.anglesite", isDirectory: true))
        #expect(commits.siteConfig?.contains("CF_PROJECT_NAME=news_room") == true)
        let settings = try await SiteConfigStore(configDirectory: package.configURL).load()
        #expect(settings.emdashResources == install.resources)
        #expect(settings.workerProvisioned == true)
        // No Worker Loader, so the plan is still the owner's to answer at Publish Site.
        #expect(settings.emdashWorkersPaidPlan == nil)

        // An install that can't be connected fails the build and leaves no half-built site.
        let other = root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        var failed = false
        let unclear = Self.install("old", problem: .mediaBucketUnclear)
        let otherScaffolder = SiteScaffolder(
            sitesRoot: other, templateURL: template, catalog: ThemeCatalog(themes: []),
            run: { _, _, _ in .init(stdout: "", stderr: "", exitCode: 0) },
            gitInit: { _ in }, gitCommit: { _ in },
            register: { try SiteStore.Site.make(package: $0) },
            attributionsLoader: { _ in [] }, appVersion: { "1.0.0" }, hostLanguage: { "en" })
        for await step in otherScaffolder.scaffold(NewSiteDraft(siteType: .blog, name: "Zine", siteKind: .emdash, emdashInstall: unclear)) {
            if case .failed = step { failed = true }
        }
        #expect(failed)
        #expect(!FileManager.default.fileExists(atPath: other.appendingPathComponent("zine.anglesite").path))
    }
}
