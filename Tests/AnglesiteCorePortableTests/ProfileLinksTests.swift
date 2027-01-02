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

@Suite("The home page links to the owner's profiles (#2695)")
struct HomePageProfileLinksTests {
    @Test("the template's layout has the links, with every theme pack; an owner's own doesn't",
          arguments: ["", "packs/astropaper/", "packs/astroplate/", "packs/astrowind/", "packs/cactus/", "packs/starfolio/"])
    func layouts(pack: String) throws {
        let template = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Template/\(pack)", isDirectory: true)
        #expect(ProfileLinkCheck.homePageHasLinks(sourceDirectory: template))

        let own = try writeSiteTree(prefix: "own-layout", ["src/layouts/BaseLayout.astro": "<html><slot /></html>\n"])
        defer { try? FileManager.default.removeItem(at: own) }
        #expect(!ProfileLinkCheck.homePageHasLinks(sourceDirectory: own))
    }
}
