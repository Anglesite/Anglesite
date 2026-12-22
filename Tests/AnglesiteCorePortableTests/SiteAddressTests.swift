// The published address and the other `.site-config` values a publish writes, and how they reach
// the next publish's build (#2602, #2630).
import AnglesiteTestSupport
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
            ["wrangler": .init(exitCode: 0, output: "Deployed news\n https://news.me.workers.dev")],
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
            ["wrangler": .init(exitCode: 0, output: "Deployed news\n https://news.me.workers.dev")])
        _ = await target.publish(context: DeployTargetContext(
            siteID: "s", siteDirectory: site, configDirectory: config, currentRoutes: [], credential: "token",
            baseEnvironment: [:], executor: unread, onDomainAttach: nil, onMarkdownForAgents: nil, onProgress: nil))
        #expect(PublishedHeaders.load(from: config) == nil)
        #expect(try value("SITE_URL", site) == "https://example.com")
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
        emDash: Bool = false
    ) async throws -> [DomainConfigAudit.Finding] {
        let root = try makeTempDir(prefix: "published-headers")
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("News.anglesite"), displayName: "News", kind: emDash ? .emdash : .anglesite)
        if published { await CloudflareDeployTarget.persistWorkerDeployed(configDirectory: package.configURL) }
        try PublishedHeaders.record(saved, in: package.configURL)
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
