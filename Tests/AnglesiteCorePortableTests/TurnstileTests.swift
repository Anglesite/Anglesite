import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

/// Turnstile for the owner's forms (#2946): the widget at Cloudflare, and what a publish does with it.
@Suite("Turnstile")
struct TurnstileTests {
    /// The part of Cloudflare's API that makes and finds widgets.
    private actor Cloudflare {
        struct Widget: Codable, Equatable {
            var sitekey, name, mode: String
            var domains: [String]
            var secret: String?
        }

        private(set) var widgets: [Widget]
        private(set) var writes: [String] = []
        var subdomain: String?
        /// The status of each answer about widgets, for an account that refuses.
        var refusal: Int?

        init(widgets: [Widget] = [], subdomain: String? = "owner", refusal: Int? = nil) {
            self.widgets = widgets
            self.subdomain = subdomain
            self.refusal = refusal
        }

        nonisolated var client: TurnstileWidgets { TurnstileWidgets { try await self.answer($0) } }

        private func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            let url = try #require(request.url)
            let method = try #require(request.httpMethod)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
            func answer(_ result: some Encodable, status: Int = 200) throws -> (Data, HTTPURLResponse) {
                (try JSONEncoder().encode(["result": result]),
                 try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
            }
            func refuse(_ status: Int) throws -> (Data, HTTPURLResponse) {
                (Data(#"{"success":false,"errors":[{"code":10000,"message":"Authentication error"}]}"#.utf8),
                 try answer("", status: status).1)
            }
            let path = url.path.replacingOccurrences(of: "/client/v4/accounts/acc/", with: "")
            if path == "workers/subdomain" {
                return try subdomain.map { try answer(["subdomain": $0]) } ?? refuse(404)
            }
            if let refusal { return try refuse(refusal) }
            struct Settings: Decodable { let name, mode: String; let domains: [String] }
            let sent = try request.httpBody.map { try JSONDecoder().decode(Settings.self, from: $0) }
            if method != "GET" { writes.append(method) }
            guard path != "challenges/widgets" else {
                guard let sent else {
                    // The real list has no secrets.
                    return try answer(widgets.map { Widget(sitekey: $0.sitekey, name: $0.name, mode: $0.mode, domains: $0.domains) })
                }
                let made = Widget(sitekey: "key-\(widgets.count + 1)", name: sent.name, mode: sent.mode, domains: sent.domains, secret: "new")
                widgets.append(made)
                return try answer(made)
            }
            guard let index = widgets.firstIndex(where: { path == "challenges/widgets/\($0.sitekey)" }) else { return try refuse(404) }
            if let sent { widgets[index].domains = sent.domains }
            return try answer(widgets[index])
        }
    }

    private static func widget(_ key: String, name: String = "Forms of news (Anglesite)", domains: [String]) -> Cloudflare.Widget {
        .init(sitekey: key, name: name, mode: "managed", domains: domains, secret: "secret-\(key)")
    }

    private static func find(
        _ cloudflare: Cloudflare, siteKey: String? = nil, siteURL: String? = "https://www.example.com/"
    ) async throws -> TurnstileWidgets.Widget {
        try await cloudflare.client.widget(siteName: "news", siteKey: siteKey, siteURL: siteURL, accountID: "acc", token: "tok")
    }

    // MARK: - The widget

    @Test("the first publish makes a widget for the site's addresses, and the next one finds it")
    func makesOne() async throws {
        let cloudflare = Cloudflare()
        let made = try await Self.find(cloudflare)
        #expect(made == .init(siteKey: "key-1", secret: "new"))
        #expect(await cloudflare.widgets.first == .init(
            sitekey: "key-1", name: "Forms of news (Anglesite)", mode: "managed",
            domains: ["example.com", "news.owner.workers.dev"], secret: "new"))
        #expect(try await Self.find(cloudflare, siteKey: "key-1") == made)
        // By its name, after a publish that stopped before it wrote the key.
        #expect(try await Self.find(cloudflare) == made)
        #expect(await cloudflare.writes == ["POST"])
    }

    @Test("a widget that the owner deleted is made again")
    func deleted() async throws {
        let cloudflare = Cloudflare(widgets: [Self.widget("other", name: "Shop", domains: ["shop.example"])])
        #expect(try await Self.find(cloudflare, siteKey: "gone").siteKey == "key-2")
    }

    @Test("a new domain is added, and the widget keeps the owner's own")
    func newDomain() async throws {
        let cloudflare = Cloudflare(widgets: [Self.widget("a", domains: ["old.example"])])
        #expect(try await Self.find(cloudflare, siteKey: "a").secret == "secret-a")
        #expect(await cloudflare.widgets.first?.domains == ["example.com", "news.owner.workers.dev", "old.example"])
        #expect(await cloudflare.writes == ["PUT"])
    }

    @Test("a site with no address yet gets no widget")
    func noAddress() async throws {
        await #expect(throws: TurnstileWidgets.Failure.noAddress) {
            try await Self.find(Cloudflare(subdomain: nil), siteURL: nil)
        }
    }

    // MARK: - A publish

    private struct NoExecutor: DeployExecutor {
        func run(
            step: DeployStep, siteDirectory: URL, environment: [String: String], source: String
        ) async -> DeployStepResult { .init(exitCode: 1, output: "") }
    }

    /// Prepares a publish of a site with one form, and returns its `.site-config` and the secrets for
    /// the Worker.
    private static func publish(
        turnstile: Bool, capture: Bool = true, config: String = "", cloudflare: Cloudflare
    ) async throws -> (config: String, secret: String?) {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("turnstile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        let file = source.appendingPathComponent(".site-config")
        try config.write(to: file, atomically: true, encoding: .utf8)
        _ = try SiteFormsStore(sourceDirectory: source).save([
            .init(id: "volunteer", name: "Volunteer", fields: [.init(type: .text, label: "Your name")], turnstile: turnstile),
        ])
        let target = SocialWorkerProvisionTarget(
            cloudflareTarget: CloudflareDeployTarget(tokenSource: { "tok" }), siteName: "news", workers: [],
            knownResources: .init(inboxKVNamespaceID: "kv", inboxAccountID: "acc"),
            inboxCaptureEnabled: capture,
            keyPairSource: { _ in .init(privateKeyPem: "", publicKeyPem: "", publishToken: "") },
            solidOidcSigningKeySource: { _ in "" }, webdavPepperSource: { _ in "" },
            signInSecretStore: InMemorySecretStore(), accountIDSource: { _ in "acc" }, turnstile: cloudflare.client)
        let context = DeployTargetContext(
            siteID: "s", siteDirectory: source, configDirectory: source.appendingPathComponent("Config"), currentRoutes: [],
            credential: "tok", baseEnvironment: [:], executor: NoExecutor(), onDomainAttach: nil, onMarkdownForAgents: nil,
            onProgress: nil)
        #expect(await target.prepare(context: context) == nil)
        _ = await target.provision(context: context, accountID: "acc")
        return (try String(contentsOf: file, encoding: .utf8), await target.deploySecrets[TurnstileWidgets.secretName])
    }

    private static let on = "TURNSTILE_SITE_KEY=a\nSCRIPT_ALLOW=maps.example,challenges.cloudflare.com\n"

    @Test("a form with Turnstile gets the key in the page and the secret in the Worker")
    func turnedOn() async throws {
        let (config, secret) = try await Self.publish(turnstile: true, config: "SCRIPT_ALLOW=maps.example\n", cloudflare: Cloudflare())
        #expect(SiteConfigFile.value(forKey: "TURNSTILE_SITE_KEY", in: config) == "key-1")
        #expect(SiteConfigFile.value(forKey: "SCRIPT_ALLOW", in: config) == "maps.example,challenges.cloudflare.com")
        #expect(secret == "new")
    }

    @Test("a site that doesn't use Turnstile asks Cloudflare nothing and allows no other server", arguments: [(false, true), (true, false)])
    func turnedOff(turnstile: Bool, capture: Bool) async throws {
        let cloudflare = Cloudflare()
        let (config, secret) = try await Self.publish(turnstile: turnstile, capture: capture, config: Self.on, cloudflare: cloudflare)
        #expect(SiteConfigFile.value(forKey: "TURNSTILE_SITE_KEY", in: config) == "")
        #expect(SiteConfigFile.value(forKey: "SCRIPT_ALLOW", in: config) == "maps.example")
        #expect(secret == nil)
        #expect(await cloudflare.widgets.isEmpty)
    }

    @Test("a refusal doesn't stop the publish, and keeps what the last one made")
    func refused() async throws {
        for before in ["", Self.on] {
            let (config, secret) = try await Self.publish(turnstile: true, config: before, cloudflare: Cloudflare(refusal: 403))
            #expect(SiteConfigFile.value(forKey: "TURNSTILE_SITE_KEY", in: config) == (before.isEmpty ? nil : "a"))
            #expect(config.contains("challenges.cloudflare.com") == !before.isEmpty)
            #expect(secret == nil)
        }
    }
}
