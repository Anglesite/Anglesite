// The published address and the other `.site-config` values a publish writes, and how they reach
// the next publish's build (#2602, #2630).
import AnglesiteTestSupport
import AnglesiteSiteModel
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The site's published address (#2602)")
struct SiteAddressTests {
    @Test("the confirmed custom domain replaces an address on any other host", arguments: [
        ("", nil),
        ("DOMAIN=example.com\n", nil),
        ("SITE_URL=https://news.workers.dev\n", "https://news.workers.dev"),
        // Chosen, but not attached yet, or a different domain is: the live address stays (#1085).
        ("SITE_URL=https://news.workers.dev\nDOMAIN=example.com\n", "https://news.workers.dev"),
        ("SITE_URL=https://old.example\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=old.example\n", "https://old.example"),
        // Attached.
        ("SITE_URL=https://news.workers.dev\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n", "https://example.com"),
        ("SITE_URL=https://old.example\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n", "https://example.com"),
        ("DOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n", "https://example.com"),
        // The owner's own spelling of the same address.
        ("SITE_URL=https://www.example.com\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n", "https://www.example.com"),
    ] as [(String, String?)])
    func published(config: String, address: String?) {
        #expect(SiteAddress.published(in: config) == address)
    }

    @Test("the home page's address always ends in a slash, as the site writes it (#2667)", arguments: [
        ("", nil),
        // What a new site has until its first publish.
        ("SITE_URL=https://example.com\n", nil),
        ("SITE_URL=not a url\n", nil),
        ("SITE_URL=https://news.workers.dev\n", "https://news.workers.dev/"),
        ("SITE_URL=https://news.workers.dev/\n", "https://news.workers.dev/"),
        ("SITE_URL=HTTPS://News.Example\n", "https://news.example/"),
        ("SITE_URL=https://www.news.example\nDOMAIN=news.example\nCF_DOMAIN_ATTACHED=news.example\n", "https://www.news.example/"),
        ("DOMAIN=news.example\nCF_DOMAIN_ATTACHED=news.example\n", "https://news.example/"),
        // A project site on GitHub Pages is below a folder.
        ("SITE_URL=https://owner.github.io/news\n", "https://owner.github.io/news/"),
    ] as [(String, String?)])
    func homePage(config: String, address: String?) {
        #expect(SiteAddress.homePage(in: config) == address)
    }

    @Test("a publish records the domain, and keeps the old one while a new one isn't attached yet", arguments: [
        ("", "https://news.workers.dev"),
        ("SITE_URL=https://old.workers.dev\nDOMAIN=example.com\n", "https://news.workers.dev"),
        ("SITE_URL=https://news.workers.dev\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n", "https://example.com"),
        // From old.example to example.com: old.example still serves the site.
        ("SITE_URL=https://old.example\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=old.example\n", "https://old.example"),
        ("SITE_URL=https://www.old.example\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=old.example\n", "https://www.old.example"),
        // The recorded address was never on the old domain.
        ("SITE_URL=https://old.workers.dev\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=old.example\n", "https://news.workers.dev"),
        // The owner went back to having no domain.
        ("SITE_URL=https://old.example\nCF_DOMAIN_ATTACHED=old.example\n", "https://news.workers.dev"),
    ])
    func recorded(config: String, address: String) throws {
        let site = try writeSiteTree(prefix: "site-address-record", [".site-config": config])
        defer { try? FileManager.default.removeItem(at: site) }
        CloudflareDeployTarget.persistSiteURL(try #require(URL(string: "https://news.workers.dev")), siteDirectory: site)
        #expect(try value("SITE_URL", site) == address)
    }

    @Test("a post syndicated before the site got its domain is still found by its page")
    func ledgerAcrossAddresses() throws {
        let posted = POSSESyndicationLog.Entry(
            sourceFile: "src/content/posts/hello.md",
            canonicalURL: try #require(URL(string: "https://news.workers.dev/posts/hello/")), platform: "bluesky",
            syndicationURL: try #require(URL(string: "https://bsky.app/profile/x/post/1")), postedAt: Date())
        let ledger = POSSESyndicationLog(entries: [posted])
        #expect(ledger.entry(path: "/posts/hello/", platform: "bluesky") == posted)
        #expect(ledger.entry(path: "/posts/hello/", platform: "mastodon") == nil)
        #expect(ledger.entry(path: "/posts/other/", platform: "bluesky") == nil)
    }

    private func value(_ key: String, _ site: URL) throws -> String? {
        SiteConfigFile.value(
            forKey: key, in: try String(contentsOf: site.appendingPathComponent(".site-config"), encoding: .utf8))
    }

    @Test("a site that gets its domain after its first publish builds with it from the next one")
    func domainAttachedLater() async throws {
        let site = try writeSiteTree(prefix: "site-address", [
            ".site-config": "CF_PROJECT_NAME=news\nSITE_URL=https://news.me.workers.dev\nDOMAIN_CHOICE=transfer\nDOMAIN=example.com\n",
        ])
        defer { try? FileManager.default.removeItem(at: site) }
        let config = try makeTempDir(prefix: "site-address-config")
        defer { try? FileManager.default.removeItem(at: config) }
        let executor = EmDashDeployTargetTests.FakeExecutor(
            ["deploy": .init(exitCode: 0, output: "Deployed news\n https://news.me.workers.dev")],
            headers: "/*\n  X-Frame-Options: DENY\n")
        let writer = StubCloudflareWriter()
        let target = CloudflareDeployTarget(
            tokenSource: { "token" }, customDomainAttachCommand: CustomDomainAttachCommand(client: writer),
            markdownForAgentsCommand: MarkdownForAgentsCommand(client: writer))
        let result = await target.publish(context: DeployTargetContext(
            siteID: "s", siteDirectory: site, configDirectory: config, currentRoutes: [], credential: "token",
            baseEnvironment: [:], executor: executor, onDomainAttach: nil, onMarkdownForAgents: nil, onProgress: nil))
        guard case .succeeded = result else { Issue.record("\(result)"); return }

        #expect(try value("SITE_URL", site) == "https://example.com")
        #expect(PublishedHeaders.load(from: config) == "/*\n  X-Frame-Options: DENY\n")

        // A later publish that couldn't read its headers doesn't leave the earlier ones behind.
        let unread = EmDashDeployTargetTests.FakeExecutor(
            ["deploy": .init(exitCode: 0, output: "Deployed news\n https://news.me.workers.dev")])
        _ = await target.publish(context: DeployTargetContext(
            siteID: "s", siteDirectory: site, configDirectory: config, currentRoutes: [], credential: "token",
            baseEnvironment: [:], executor: unread, onDomainAttach: nil, onMarkdownForAgents: nil, onProgress: nil))
        #expect(PublishedHeaders.load(from: config) == nil)
        #expect(try value("SITE_URL", site) == "https://example.com")

        // The upload finished, so the version is live, but its output has no URL. That counts as
        // published, also when it is the site's first time.
        try await SiteConfigStore(configDirectory: config).update { $0.workerDeployed = nil }
        #expect(await !PublishStatus.hasBeenPublished(configDirectory: config))
        let noURL = EmDashDeployTargetTests.FakeExecutor(
            ["deploy": .init(exitCode: 0, output: "Deployed news")], headers: "/*\n  X-Frame-Options: SAMEORIGIN\n")
        guard case .failed = await target.publish(context: DeployTargetContext(
            siteID: "s", siteDirectory: site, configDirectory: config, currentRoutes: [], credential: "token",
            baseEnvironment: [:], executor: noURL, onDomainAttach: nil, onMarkdownForAgents: nil, onProgress: nil))
        else { Issue.record("expected a failure"); return }
        #expect(PublishedHeaders.load(from: config) == "/*\n  X-Frame-Options: SAMEORIGIN\n")
        #expect(await PublishStatus.hasBeenPublished(configDirectory: config))
    }

    @Test("the values a publish wrote reach the next publish's checkout, uncommitted; the owner's edits don't")
    func stagedIntoCheckout() throws {
        let f = try PublishCheckoutTests.Fixture()
        defer { try? FileManager.default.removeItem(at: f.host.deletingLastPathComponent()) }
        try PublishCheckoutTests.Fixture.write("SITE_NAME=News\nLANG=en\nWEBSUB_ENABLED=true\n", f.host, ".site-config")
        try PublishCheckoutTests.Fixture.git(["add", "-A"], in: f.host)
        try PublishCheckoutTests.Fixture.git(["commit", "-q", "-m", "config"], in: f.host)
        try PublishCheckoutTests.Fixture.write("""
            SITE_NAME=News, edited elsewhere
            LANG=en
            WEBSUB_ENABLED=false
            WEBMENTION_RECEIVE_ENABLED=true
            SITE_URL=https://news.workers.dev
            DOMAIN=example.com
            CF_DOMAIN_ATTACHED=example.com

            """, f.host, ".site-config")

        #expect(try f.prepare().exitCode == 0)
        let argv = try #require(ContainerDeployExecutor.appWrittenValuesStagingArgv(siteDirectory: f.host))
        #expect(try PublishCheckoutTests.Fixture.run(argv, in: f.publish).exitCode == 0)
        #expect(f.text(f.publish, ".site-config") == """
            SITE_NAME=News
            LANG=en
            SITE_URL=https://example.com
            WEBMENTION_RECEIVE_ENABLED=true
            WEBSUB_ENABLED=false

            """)
    }

    /// A static site's Worker is provisioned after the build, so `prepare` has to work out which
    /// endpoints this version will serve.
    @Test("the build advertises the endpoints of the version it is for, not of the last one", arguments: [
        // Turned off since the last publish: no longer advertised.
        ([], "false", "false", "false"),
        // Turned on: advertised from this publish.
        ([WorkerComposition.webmentionWorkerID, WorkerComposition.micropubWorkerID, WorkerComposition.websubWorkerID],
         "true", "true", "true"),
    ] as [([String], String, String, String)])
    func endpointFlagsBeforeTheBuild(
        workers: [String], webmention: String, micropub: String, websub: String
    ) async throws {
        let site = try writeSiteTree(prefix: "endpoint-flags", [
            ".site-config": "WEBMENTION_RECEIVE_ENABLED=true\nWEBSUB_ENABLED=true\nSITE_NAME=News\n",
        ])
        defer { try? FileManager.default.removeItem(at: site) }
        let target = SocialWorkerProvisionTarget(
            cloudflareTarget: CloudflareDeployTarget(tokenSource: { "token" }), siteName: "news",
            workers: workers.map {
                WorkerDescriptor(
                    id: $0, displayName: $0, description: $0, group: "social", binding: .settingsActivated,
                    resources: .init(needsD1: true, needsKV: false, needsR2: false))
            },
            keyPairSource: { _ in .init(privateKeyPem: "private", publicKeyPem: "public", publishToken: "publish") },
            solidOidcSigningKeySource: { _ in "jwk" }, webdavPepperSource: { _ in "pepper" },
            signInSecretStore: EmDashDeployTargetTests.MemorySecretStore(),
            accountIDSource: { _ in nil })
        // Every Cloudflare call fails, so nothing is provisioned.
        let context = DeployTargetContext(
            siteID: "s", siteDirectory: site, configDirectory: site.appendingPathComponent("Config"),
            currentRoutes: [], credential: "token", baseEnvironment: [:],
            executor: EmDashDeployTargetTests.FakeExecutor([
                "cf d1 create --name news-social": .init(exitCode: 1, output: "Authentication error"),
            ]),
            onDomainAttach: nil, onMarkdownForAgents: nil, onProgress: nil)

        #expect(await target.prepare(context: context) == nil)
        #expect(try value("WEBMENTION_RECEIVE_ENABLED", site) == webmention)
        #expect(try value("MICROPUB_ENABLED", site) == micropub)
        #expect(try value("WEBSUB_ENABLED", site) == websub)
        #expect(try value("SITE_NAME", site) == "News")
        #expect(ContainerDeployExecutor.appWrittenValues(siteDirectory: site).map(\.value) == [webmention, micropub, websub])

        guard !workers.isEmpty else { return }
        // The publish stopped before its resources existed, so the flags are off again.
        guard case .failed = await target.publish(context: context) else { Issue.record("expected a failure"); return }
        for key in SocialWorkerProvisionTarget.liveEndpointFlags {
            #expect(try value(key, site) == "false", "\(key)")
        }
    }

    @Test("the staged keys are the ones the template's build reads")
    func templateReadsStagedKeys() throws {
        let template = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Template")
        let sources = try ["astro.config.ts", "src/layouts/BaseLayout.astro", "src/lib/indiemark-astro.ts"].map {
            try String(contentsOf: template.appendingPathComponent($0), encoding: .utf8)
        }.joined()
        for key in ["SITE_URL"] + SocialWorkerProvisionTarget.liveEndpointFlags {
            #expect(sources.contains("\"\(key)\""), "\(key)")
        }
    }
}

@Suite("The domain check's published headers (#2601)")
struct PublishedHeadersTests {
    private struct Probe: ServedHeadersProbing {
        var headers: [String: String]?
        func fetchHeaders(domain: String) async -> [String: String]? { headers }
    }

    private func findings(
        saved: String?, served: [String: String]?, published: Bool = true, deployTarget: String? = nil,
        emDash: Bool = false, attached: String? = "example.com"
    ) async throws -> [DomainConfigAudit.Finding] {
        let root = try makeTempDir(prefix: "published-headers")
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("News.anglesite"), displayName: "News", kind: emDash ? .emdash : .anglesite)
        if published { await CloudflareDeployTarget.persistWorkerDeployed(configDirectory: package.configURL) }
        try PublishedHeaders.record(saved, in: package.configURL)
        try "DOMAIN=example.com\n\(attached.map { "CF_DOMAIN_ATTACHED=\($0)\n" } ?? "")".write(
            to: package.sourceURL.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        return await PublishedHeaders.findings(
            deployTarget: deployTarget, domain: "example.com", sourceDirectory: package.sourceURL,
            configDirectory: package.configURL, probe: Probe(headers: served))
    }

    private let declared = "/*\n  X-Frame-Options: DENY\n  Content-Security-Policy: default-src 'self'\n"

    @Test("a header the last publish declared and the live site doesn't serve is found")
    func missingHeader() async throws {
        let found = try await findings(saved: declared, served: ["x-frame-options": "DENY"])
        #expect(found.map(\.title) == ["Content-Security-Policy isn't being served"])
        let allServed = ["X-Frame-Options": "DENY", "Content-Security-Policy": "default-src 'self'"]
        #expect(try await findings(saved: declared, served: allServed).isEmpty)
    }

    @Test("a published site with no saved headers says the check didn't run; an unpublished one says nothing")
    func notChecked() async throws {
        #expect(try await findings(saved: nil, served: [:]) == [PublishedHeaders.notChecked])
        #expect(try await findings(saved: nil, served: [:], published: false).isEmpty)
    }

    @Test("a site the check doesn't apply to, and a live site that doesn't answer, give no finding")
    func skipped() async throws {
        #expect(try await findings(saved: declared, served: [:], deployTarget: GitHubPagesDeployTarget.id).isEmpty)
        #expect(try await findings(saved: nil, served: [:], emDash: true).isEmpty)
        #expect(try await findings(saved: declared, served: nil).isEmpty)
    }

    @Test("a domain that isn't attached to the site yet is never checked: it can be another website", arguments: [
        nil, "old.example",
    ])
    func unattachedDomain(attached: String?) async throws {
        #expect(try await findings(saved: declared, served: [:], attached: attached).isEmpty)
        #expect(try await findings(saved: nil, served: [:], attached: attached).isEmpty)
    }

    @Test("the headers are read from the checkout the publish built, and a failure is logged")
    func readsCheckout() async throws {
        func executor(_ result: ContainerExecResult, _ logs: LogCenter) -> (FakeLocalContainerControl, ContainerDeployExecutor) {
            let control = FakeLocalContainerControl(execResult: result)
            return (control, ContainerDeployExecutor(
                control: control, siteID: "s", configDirectory: URL(fileURLWithPath: "/host/no-config"),
                logCenter: logs, workTree: .committed))
        }
        // The same answer serves the checkout's own commit check.
        let commit = String(repeating: "c", count: 40)
        let logs = LogCenter()
        let (control, committed) = executor(.init(exitCode: 0, stdout: commit, stderr: ""), logs)
        #expect(await committed.builtHeaders(source: "deploy:s") == commit)
        #expect(await control.execCalls.last?.argv == ["cat", "dist/_headers"])
        #expect(await control.execCalls.last?.cwd == committed.checkoutPath)

        let failing = ContainerDeployExecutor(
            control: FakeLocalContainerControl(execResult: .init(exitCode: 1, stdout: "", stderr: "No such file")),
            siteID: "s", configDirectory: URL(fileURLWithPath: "/host/no-config"), logCenter: logs)
        #expect(await failing.builtHeaders(source: "deploy:s") == nil)
        #expect(await logs.snapshot().contains { $0.text.contains("No such file") })
    }
}
