// The owner's profiles on other services: the links on the home page, and what Mastodon needs before
// it can mark one as verified (#2695).
import AnglesiteTestSupport
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

@Suite("Profile links that Mastodon can check (#2695)")
struct ProfileLinkCheckTests {
    private static let gravatar = DomainConfig.Fediverse.Link(name: "Gravatar", value: "https://gravatar.com/someone")

    @Test("the Gravatar steps show only when the other address redirects to exactly the home page", arguments: [
        (.leads(to: "https://news.example/"), .gravatarSteps(address: "https://www.news.example/", homePage: "https://news.example/")),
        // Mastodon compares letter by letter, and follows no second redirect.
        (.leads(to: "https://news.example"), .gravatarNeedsRedirect(host: "www.news.example", homePage: "https://news.example/")),
        (.leads(to: "http://news.example/"), .gravatarNeedsRedirect(host: "www.news.example", homePage: "https://news.example/")),
        (.leads(to: "/"), .gravatarNeedsRedirect(host: "www.news.example", homePage: "https://news.example/")),
        (.staysThere, .gravatarNeedsRedirect(host: "www.news.example", homePage: "https://news.example/")),
        (.unknown, .gravatarUnknown(host: "www.news.example")),
        (nil, .gravatarChecking),
    ] as [(RedirectAnswer?, ProfileLinkCheck.Advice)])
    func gravatarSteps(answer: RedirectAnswer?, advice: ProfileLinkCheck.Advice) {
        let rows = ProfileLinkCheck.rows(links: [Self.gravatar], homePage: "https://news.example/", answer: answer)
        #expect(rows.map(\.advice) == [advice])
    }

    @Test("only a service with a known obstacle gets advice", arguments: [
        ("https://keybase.io/someone", .keybaseCannotMatch),
        ("https://KEYBASE.io/someone", .keybaseCannotMatch),
        ("https://en.gravatar.com/someone", .gravatarChecking),
        ("https://notgravatar.com/someone", .nothing),
        ("https://github.com/someone", .nothing),
    ] as [(String, ProfileLinkCheck.Advice)])
    func services(value: String, advice: ProfileLinkCheck.Advice) {
        let links = [DomainConfig.Fediverse.Link(name: "Link", value: value)]
        #expect(ProfileLinkCheck.rows(links: links, homePage: "https://news.example/", answer: nil).map(\.advice) == [advice])
        // Before the first publish no service can check anything.
        #expect(ProfileLinkCheck.rows(links: links, homePage: nil, answer: nil).map(\.advice) == [.nothing])
    }

    @Test("the other address of a site", arguments: [
        ("https://news.example/", "https://www.news.example/"),
        ("https://www.news.example/", "https://news.example/"),
        ("https://news.someone.workers.dev/", nil),
        ("https://someone.github.io/news/", nil),
        ("http://localhost:4321/", nil),
    ] as [(String, String?)])
    func otherAddress(homePage: String, other: String?) {
        #expect(ProfileLinkCheck.addressToAsk(links: [Self.gravatar], homePage: homePage) == other)
        #expect(ProfileLinkCheck.addressToAsk(links: [], homePage: homePage) == nil)
        if other == nil {
            let rows = ProfileLinkCheck.rows(links: [Self.gravatar], homePage: homePage, answer: nil)
            #expect(rows.map(\.advice) == [.gravatarCannotMatch])
        }
    }

    @Test("the probe asks once with HEAD and gives the redirect as it is written")
    func probe() async throws {
        func answer(_ status: Int, _ headers: [String: String]) async -> RedirectAnswer {
            await HTTPRedirectProbe { request in
                #expect(request.httpMethod == "HEAD")
                let url = try #require(request.url)
                return (Data(), try #require(HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: headers)))
            }.redirect(from: "https://www.news.example/")
        }
        #expect(await answer(301, ["Location": "https://news.example/"]) == .leads(to: "https://news.example/"))
        #expect(await answer(308, ["location": "https://news.example"]) == .leads(to: "https://news.example"))
        #expect(await answer(200, [:]) == .staysThere)
        #expect(await answer(200, ["Location": "https://news.example/"]) == .staysThere)
    }

    @Test("no such address is an answer; no connection isn't", arguments: [
        (.cannotFindHost, .staysThere), (.serverCertificateUntrusted, .staysThere),
        (.notConnectedToInternet, .unknown), (.timedOut, .unknown),
    ] as [(URLError.Code, RedirectAnswer)])
    func probeFailure(code: URLError.Code, expected: RedirectAnswer) async {
        let probe = HTTPRedirectProbe { _ in throw URLError(code) }
        #expect(await probe.redirect(from: "https://www.news.example/") == expected)
    }
}

@Suite("An older site's home page links to the owner's profiles (#2695)")
struct ProfileLinksLayoutMigrationTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)
    private static let layoutPath = ProfileLinksLayoutMigration.layoutPath
    private static let withLinks = #"{"version":1,"fediverse":{"links":[{"name":"Gravatar","value":"https://gravatar.com/someone"}]}}"#
    private static let withoutLinks = #"{"version":1,"fediverse":{"links":[{"name":"Pronouns","value":"they/them"}]}}"#

    private static func read(_ path: String, in root: URL = template) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// `layout` as it was before #2695: with each edit undone.
    private static func older(_ layout: String) throws -> String {
        var layout = layout
        for edit in ProfileLinksLayoutMigration.edits {
            #expect(layout.components(separatedBy: edit.new).count == 2, "\(edit.new)")
            layout = layout.replacingOccurrences(of: edit.new, with: edit.old)
        }
        return layout
    }

    /// A site, less what the sync brings, and a template with only what this step reads.
    private static func site(layout: String, config: String, scripts: Bool = true) throws -> (source: URL, template: URL) {
        var files = [layoutPath: layout, "anglesite.json": config, ".site-config": "SECURITY_TXT_MODE=disabled\n"]
        var shipped: [String: String] = [:]
        for path in ProfileLinksLayoutMigration.scriptsTheLineLoads { shipped[path] = try read(path) }
        if scripts { files.merge(shipped) { $1 } }
        return (try writeSiteTree(prefix: "profile-links-site", files), try writeSiteTree(prefix: "profile-links-template", shipped))
    }

    @Test("the edits give the template's own layout, byte for byte, with every theme pack",
          arguments: ["", "packs/astropaper/", "packs/astroplate/", "packs/astrowind/", "packs/cactus/", "packs/starfolio/"])
    func matchesTemplate(pack: String) throws {
        let current = try Self.read(pack + Self.layoutPath)
        let older = try Self.older(current)
        #expect(ProfileLinksLayoutMigration.layout(of: older) == .older)
        #expect(ProfileLinksLayoutMigration.updating(older) == current)
        #expect(ProfileLinksLayoutMigration.layout(of: current) == .linksProfiles)
        #expect(ProfileLinksLayoutMigration.updating(current) == nil)
    }

    @Test("a layout that has its own rel=me link, or another shape, stays as it is")
    func ownersOwnLayout() throws {
        let older = try Self.older(try Self.read(Self.layoutPath))
        let ownLink = older.replacingOccurrences(
            of: "    <slot name=\"head\" />", with: "    <link rel=\"me\" href=\"https://github.com/someone\" />\n    <slot name=\"head\" />")
        for contents in [ownLink, older.replacingOccurrences(of: "<slot name=\"head\" />", with: ""), "<html></html>"] {
            #expect(ProfileLinksLayoutMigration.layout(of: contents) == .ownersOwn)
            #expect(ProfileLinksLayoutMigration.updating(contents) == nil)
        }
    }

    @Test("only a site with profile links and the template's scripts is changed", arguments: [
        (withLinks, true, true), (withLinks, false, false), (withoutLinks, true, false), ("{}", true, false),
    ])
    func appliesWhenNeeded(config: String, scripts: Bool, changes: Bool) throws {
        let current = try Self.read(Self.layoutPath)
        let older = try Self.older(current)
        let (source, template) = try Self.site(layout: older, config: config, scripts: scripts)
        defer { for url in [source, template] { try? FileManager.default.removeItem(at: url) } }

        #expect(try ProfileLinksLayoutMigration.apply(sourceDirectory: source, templateDirectory: nil) == false)
        #expect(try ProfileLinksLayoutMigration.apply(sourceDirectory: source, templateDirectory: template) == changes)
        #expect(try Self.read(Self.layoutPath, in: source) == (changes ? current : older))
        #expect(try ProfileLinksLayoutMigration.apply(sourceDirectory: source, templateDirectory: template) == false)
    }

    @Test("opening the site brings the scripts and then the layout, and the notice says so")
    func opensOlderSite() async throws {
        let current = try Self.read(Self.layoutPath)
        let (source, template) = try Self.site(layout: try Self.older(current), config: Self.withLinks, scripts: false)
        let config = try writeSiteTree(prefix: "profile-links-config", [:])
        defer { for url in [source, template, config] { try? FileManager.default.removeItem(at: url) } }

        let report = await ExistingSiteMigration.runNoninteractively(
            sourceDirectory: source, configDirectory: config, templateDirectory: template,
            source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" })

        #expect(report.profileLinksAdded)
        #expect(report.touchedPaths.contains(Self.layoutPath))
        #expect(try Self.read(Self.layoutPath, in: source) == current)
        let notice = try #require(SiteOpenUpdateNotice.build(migration: report))
        #expect(notice.details.contains(
            "Your home page now links to the profiles in your Fediverse profile. Publish your site to bring this online."))
    }
}
