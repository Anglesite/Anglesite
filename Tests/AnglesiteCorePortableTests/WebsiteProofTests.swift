import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
@testable import AnglesiteCore

@Suite("The proof that a copied website is the owner's")
struct WebsiteProofTests {
    private static let home = URL(string: "https://www.example.com/")!
    private let website = CopiedWebsite(address: home, code: "anglesite-abcdefghjk")

    private func proof(
        domains: Set<String> = [], page: String = "", status: Int = 200, at address: URL = home,
        ownsDomain: WebsiteProof.DomainCheck? = nil
    ) -> WebsiteProof {
        WebsiteProof(
            ownsDomain: ownsDomain ?? { domains.contains($0) },
            transport: { _, _ in
                (Data(page.utf8), HTTPURLResponse(url: address, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!)
            }, logCenter: LogCenter())
    }

    @Test("the domain in the owner's Cloudflare account is enough, also for a part of it")
    func domain() async {
        #expect(await proof(domains: ["example.com"], status: 500).check(website) == .proven)
        #expect(await proof(domains: ["another.example"]).check(website) == .codeMissing)
        #expect(WebsiteProof.domains(of: URL(string: "https://Blog.example.co.uk/a")!) == ["blog.example.co.uk", "example.co.uk", "co.uk"])
    }

    @Test("the code in the head of the old home page is enough, also when Cloudflare doesn't answer")
    func code() async {
        let page = "<!doctype html><html><head><title>My Bakery ANGLESITE-abcdefghjk</title></head><body></body></html>"
        #expect(await proof(page: page, ownsDomain: { _ in throw URLError(.timedOut) }).check(website) == .proven)
    }

    @Test("a page that can't be read, or that is another website now, proves nothing")
    func noAnswer() async {
        let page = "<title>anglesite-abcdefghjk</title>"
        for answer in [
            await proof(page: page, status: 404).check(website),
            await proof(page: page, at: URL(string: "https://parked.example/")!).check(website),
        ] {
            guard case .noAnswer = answer else { Issue.record("got \(answer)"); continue }
        }
    }

    @Test("only the title and the meta elements of the head count", arguments: [
        ("<head><meta name=\"description\" content=\"Bread CODE\"></head>", true),
        ("<head><meta content='1 < 2 CODE'></head>", true),
        ("<title>Bread &amp; CODE</title><p>", true),
        ("<head><!-- a <div> --><style>a<b{}</style><script>if(a<b)'<div>'</script><link rel=x><title>\nCODE</title>", true),
        // A visitor can write all of these.
        ("<head><title>News</title></head><body><p>CODE</p>", false),
        ("<title>News</title><p>A comment</p><svg><title>CODE</title></svg>", false),
        ("<title>News</title><p><meta content=\"CODE\">", false),
        ("<head><script>var newest = 'CODE <title>CODE</title>'</script><!-- <title>CODE</title> --></head>", false),
        ("<title>News</title>CODE <p>", false),
        ("<meta charset=utf-8>CODE <p>", false),
        ("<head><title>News</title></head>", false),
        ("", false),
    ])
    func places(page: String, isProof: Bool) {
        #expect(WebsiteProof.hasCode(website.code, in: page.replacingOccurrences(of: "CODE", with: website.code)) == isProof)
    }

    @Test("each copy has a code of its own")
    func newCode() {
        let code = WebsiteProof.newCode()
        #expect(code.wholeMatch(of: #/anglesite-[a-z2-9]{10}/#) != nil)
        #expect(code != WebsiteProof.newCode())
        #expect(website.name == "example.com")
    }

    // MARK: - Publishing

    private func makeConfig(_ copied: CopiedWebsite?) throws -> URL {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("website-proof-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try SiteConfigStore.update(in: config) { $0.copiedWebsite = copied }
        return config
    }

    @Test("a copy can't be published before the proof, and can after it")
    func refusal() async throws {
        let config = try makeConfig(website)
        defer { try? FileManager.default.removeItem(at: config) }
        #expect(WebsiteProof.missing(configDirectory: config) == website)
        #expect(WebsiteProof.refusalOfPublish(configDirectory: config) != nil)
        try await WebsiteProof.record(configDirectory: config)
        #expect(WebsiteProof.refusalOfPublish(configDirectory: config) == nil)

        let other = try makeConfig(nil)
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(WebsiteProof.refusalOfPublish(configDirectory: other) == nil)
        // A site that isn't a copy doesn't become one.
        try await WebsiteProof.record(configDirectory: other)
        #expect(try SiteConfigStore.read(from: other).copiedWebsite == nil)
    }

    @Test("a copy that is exported and imported again is still a copy")
    func exported() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("website-proof-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (first, second) = (root.appendingPathComponent("1"), root.appendingPathComponent("2"))
        for site in [first, second] {
            try FileManager.default.createDirectory(at: site.appendingPathComponent("Source"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: site.appendingPathComponent("Config"), withIntermediateDirectories: true)
        }
        try Data("SITE_NAME=Pots\n".utf8).write(to: first.appendingPathComponent("Source/.site-config"))
        try WebsiteProof.mark(website, sourceDirectory: first.appendingPathComponent("Source"), configDirectory: first.appendingPathComponent("Config"))
        #expect(WebsiteProof.missing(configDirectory: first.appendingPathComponent("Config")) == website)
        #expect(try String(contentsOf: first.appendingPathComponent("Source/.site-config"), encoding: .utf8).contains("SITE_NAME=Pots\n"))

        try WebsiteProof.takeMark(from: first.appendingPathComponent("Source"), configDirectory: second.appendingPathComponent("Config"))
        #expect(WebsiteProof.missing(configDirectory: second.appendingPathComponent("Config"))?.address == website.address)
        // Another site stays as it is.
        try FileManager.default.removeItem(at: second.appendingPathComponent("Config/settings.plist"))
        try WebsiteProof.takeMark(from: second.appendingPathComponent("Source"), configDirectory: second.appendingPathComponent("Config"))
        #expect(WebsiteProof.refusalOfPublish(configDirectory: second.appendingPathComponent("Config")) == nil)
    }

    @Test("settings that can't be read stop a publish")
    func unreadable() throws {
        let config = try makeConfig(website)
        defer { try? FileManager.default.removeItem(at: config) }
        let file = config.appendingPathComponent("settings.plist")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        #expect(WebsiteProof.refusalOfPublish(configDirectory: config) != nil)
    }

    /// Every way to put a site or a draft on the internet ends here.
    @Test("a copy without the proof is refused before anything is read, built or sent")
    func deployRefuses() async throws {
        let config = try makeConfig(website)
        defer { try? FileManager.default.removeItem(at: config) }
        let asked = Mutex(false)
        let target = CloudflareDeployTarget(tokenSource: { asked.withLock { $0 = true }; return "token" })
        let result = await DeployCommand(target: target).deploy(
            siteID: "s", siteDirectory: config.appendingPathComponent("Source"), configDirectory: config)
        guard case .failed(let reason, _) = result else { Issue.record("got \(result)"); return }
        #expect(reason.contains("copy of another website"))
        #expect(!asked.withLock { $0 })
    }
}
