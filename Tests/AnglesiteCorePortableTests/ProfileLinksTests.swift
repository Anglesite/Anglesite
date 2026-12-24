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

    /// `layout` with `line` at the end of the head, where the IndieWeb integration puts its lines.
    private static func adding(_ line: String, to layout: String) -> String {
        let anchor = "<!-- anglesite:head-end -->"
        #expect(layout.contains(anchor))
        return layout.replacingOccurrences(of: anchor, with: line + "\n" + anchor)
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
        let ownLinks = ["rel=\"me\"", "rel='me'", "rel=\"me noopener\"", "rel=\"noopener me\"", "REL=\"Me\"", "rel={\"me\"}"]
            .map { Self.adding("    <a \($0) href=\"https://github.com/someone\">GitHub</a>", to: older) }
        for contents in ownLinks + [older.replacingOccurrences(of: "<slot name=\"head\" />", with: ""), "<html></html>"] {
            #expect(ProfileLinksLayoutMigration.layout(of: contents) == .ownersOwn)
            #expect(ProfileLinksLayoutMigration.updating(contents) == nil)
        }
    }

    @Test("the IndieWeb integration's own lines, and other rel values, don't make a layout the owner's")
    func integrationLines() throws {
        let current = try Self.read(Self.layoutPath)
        let older = try Self.older(current)
        let snippets = IntegrationCatalog.descriptor(for: .indieweb).operations.compactMap { operation -> String? in
            guard case .injectAtAnchor(_, _, let snippet, _, _) = operation else { return nil }
            return snippet.raw
        }
        #expect(snippets.contains { $0.contains("rel=\"me\"") })
        for line in snippets + ["    <link rel=\"metadata\" href=\"/m\" />", "    <a rel=\"noopener\" title=\"me\" href=\"/\">me</a>"] {
            let contents = Self.adding(line, to: older)
            #expect(ProfileLinksLayoutMigration.layout(of: contents) == .older, "\(line)")
            #expect(ProfileLinksLayoutMigration.updating(contents) == Self.adding(line, to: current), "\(line)")
        }
    }

    @Test("the line doesn't come back after the owner takes it out", arguments: [true, false])
    func removalLasts(addedByThisStep: Bool) throws {
        let current = try Self.read(Self.layoutPath)
        let older = try Self.older(current)
        let (source, template) = try Self.site(layout: addedByThisStep ? older : current, config: Self.withLinks)
        let config = try writeSiteTree(prefix: "profile-links-config", [:])
        defer { for url in [source, template, config] { try? FileManager.default.removeItem(at: url) } }

        #expect(try ProfileLinksLayoutMigration.apply(
            sourceDirectory: source, configDirectory: config, templateDirectory: template) == addedByThisStep)
        #expect(ProfileLinksLayoutMigration.layout(sourceDirectory: source, configDirectory: config) == .linksProfiles)

        try older.write(to: source.appendingPathComponent(Self.layoutPath), atomically: true, encoding: .utf8)
        #expect(ProfileLinksLayoutMigration.layout(sourceDirectory: source, configDirectory: config) == .ownersOwn)
        #expect(try ProfileLinksLayoutMigration.apply(
            sourceDirectory: source, configDirectory: config, templateDirectory: template) == false)
        #expect(try Self.read(Self.layoutPath, in: source) == older)
    }

    @Test("only a site with profile links and the template's scripts is changed", arguments: [
        (withLinks, true, true), (withLinks, false, false), (withoutLinks, true, false), ("{}", true, false),
    ])
    func appliesWhenNeeded(config: String, scripts: Bool, changes: Bool) throws {
        let current = try Self.read(Self.layoutPath)
        let older = try Self.older(current)
        let (source, template) = try Self.site(layout: older, config: config, scripts: scripts)
        let state = try writeSiteTree(prefix: "profile-links-config", [:])
        defer { for url in [source, template, state] { try? FileManager.default.removeItem(at: url) } }
        func apply(_ template: URL?) throws -> Bool {
            try ProfileLinksLayoutMigration.apply(
                sourceDirectory: source, configDirectory: state, templateDirectory: template)
        }

        #expect(try apply(nil) == false)
        #expect(try apply(template) == changes)
        #expect(try Self.read(Self.layoutPath, in: source) == (changes ? current : older))
        #expect(try apply(template) == false)
        // A site that couldn't take the line yet still gets it later.
        #expect(ProfileLinksLayoutMigration.layout(sourceDirectory: source, configDirectory: state)
            == (changes ? .linksProfiles : .older))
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
