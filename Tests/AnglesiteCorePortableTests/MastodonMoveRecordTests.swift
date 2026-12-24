import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Mastodon move record (#2671)")
struct MastodonMoveRecordTests {
    @Test("the list to follow leaves out the owner's own accounts and repeats, and completes local handles")
    func followsLeaveOutOwnAccounts() {
        let follows = MastodonMoveRecord.follows(
            from: [
                ("bo@social.example", "https://social.example/users/bo"),
                ("cy", "https://mastodon.example/users/cy"),
                ("Bo@social.example", "https://social.example/users/bo"),
                ("site.example@site.example", "https://site.example/users/site"),
                ("amy@first.example", "https://first.example/users/amy"),
                ("me@SITE.example", nil),
                ("ed@later.example", nil),
            ],
            server: "mastodon.example", ownActors: ["https://first.example/users/amy"], siteHost: "site.example")
        #expect(follows.map(\.handle) == ["bo@social.example", "cy@mastodon.example", "ed@later.example"])
        #expect(follows.map(\.actor) == [
            "https://social.example/users/bo", "https://mastodon.example/users/cy", nil,
        ])
        #expect(follows.allSatisfy { $0.state == .waiting && $0.sentAt == nil })
    }

    @Test("a recorded list with an account that moved gives its new address, one time (#2694)")
    func followsTakeNewAddress() throws {
        let following = try JSONDecoder().decode([MastodonAccount].self, from: Data(#"""
            [{"id":"7","username":"bo","acct":"bo@old.example","uri":"https://old.example/users/bo",
              "url":"https://old.example/@bo",
              "moved":{"id":"8","username":"bo","acct":"bo@new.example","uri":"https://new.example/users/bo",
                       "url":"https://new.example/@bo"}},
             {"id":"9","username":"cy","acct":"cy","uri":"https://mastodon.example/users/cy","moved":null},
             {"id":"8","username":"bo","acct":"bo@new.example","uri":"https://new.example/users/bo"},
             {"id":"10","username":"di","acct":"di@old.example","uri":"https://old.example/users/di",
              "moved":{"id":"11","username":"di","acct":"di"}},
             {"id":"12","username":"amy","acct":"amy@old.example","uri":"https://old.example/users/amy",
              "moved":{"id":"13","username":"site","acct":"site@site.example","uri":"https://site.example/users/site"}}]
            """#.utf8))
        let follows = MastodonMoveRecord.follows(
            from: following.map(\.followTarget), server: "mastodon.example",
            ownActors: ["https://site.example/users/site"], siteHost: "site.example")
        // A server older than Mastodon 4.2 gives no address, so the handle is looked up later.
        #expect(follows.map(\.handle) == ["bo@new.example", "cy@mastodon.example", "di@mastodon.example"])
        #expect(follows.map(\.actor) == ["https://new.example/users/bo", "https://mastodon.example/users/cy", nil])
    }

    @Test("two handles with the same address are one account (#2694)")
    func followsLeaveOutSameAddress() {
        let bo = "https://social.example/users/bo"
        let follows = MastodonMoveRecord.follows(
            from: [("bo@social.example", bo), ("bo@example.com", bo)],
            server: "mastodon.example", ownActors: [], siteHost: nil)
        #expect(follows.map(\.handle) == ["bo@social.example"])
    }

    @Test("reads the handles from Mastodon's exported file, and none from some other file")
    func followsFile() {
        let file = """
            \u{FEFF}Account address,Show boosts,Notify on new posts,Languages\r
            bo@social.example,true,false,\r
            "@di@other.example",true,false,"en, fr"\r
            \r
            """
        #expect(MastodonFollowsFile.handles(in: file) == ["bo@social.example", "di@other.example"])
        #expect(MastodonFollowsFile.handles(in: "Name,Amount\nCoffee,3\n").isEmpty)
        #expect(MastodonFollowsFile.handles(in: "").isEmpty)
    }

    @Test("the profile takes the owner's own text and no placeholder picture")
    func profileTakesOwnText() throws {
        let account = try JSONDecoder().decode(MastodonAccount.self, from: Data(#"""
            {"id":"1","username":"amy","acct":"amy",
             "avatar_static":"https://files.example/amy.png",
             "header_static":"https://mastodon.example/headers/original/missing.png",
             "note":"<p>Bikes &amp; bread</p>",
             "source":{"note":" Bikes & bread\n","fields":[{"name":"Website","value":"https://amy.example"},{"name":"x","value":" "}]}}
            """#.utf8))
        let profile = MastodonProfile(account)
        #expect(profile.bio == "Bikes & bread")
        #expect(profile.links == [.init(name: "Website", value: "https://amy.example")])
        #expect(profile.picture == URL(string: "https://files.example/amy.png"))
        #expect(profile.banner == nil)
        #expect(!profile.isEmpty)
    }

    @Test("a picture is recognized by its bytes, and a script in SVG clothes is refused")
    func pictureKinds() {
        #expect(MastodonMovePreparation.fileExtension(of: MastodonMoveWorld.png) == "png")
        #expect(MastodonMovePreparation.fileExtension(of: Data([0xFF, 0xD8, 0xFF, 0xE0])) == "jpg")
        #expect(MastodonMovePreparation.fileExtension(of: Data("GIF89a".utf8)) == "gif")
        #expect(MastodonMovePreparation.fileExtension(of: Data("RIFF\0\0\0\0WEBPVP8 ".utf8)) == "webp")
        #expect(MastodonMovePreparation.fileExtension(of: Data("<svg onload='x'/>".utf8)) == nil)
        #expect(MastodonMovePreparation.fileExtension(of: Data()) == nil)
    }

    @Test("reads the files that no commit has from a real repository")
    func uncommittedPaths() async throws {
        let site = try PublishCheckoutTests.Fixture().host
        #expect(await MastodonMovePreparation.uncommittedPaths(site) == [])
        try PublishCheckoutTests.Fixture.write("new", site, "src/pages/new.md")
        try PublishCheckoutTests.Fixture.write("# Changed\n", site, "src/pages/about.md")
        #expect(await MastodonMovePreparation.uncommittedPaths(site).map(Set.init)
            == ["src/pages/about.md", "src/pages/new.md"])
        let notASite = site.deletingLastPathComponent().appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: notASite, withIntermediateDirectories: true)
        #expect(await MastodonMovePreparation.uncommittedPaths(notASite) == nil)
    }
}

@Suite("Fediverse profile variable (#2671)")
struct FediverseProfileTests {
    private func decode(_ text: String?) throws -> [String: Any] {
        let text = try #require(text)
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test("carries the bio, banner and links, without blank ones")
    func carriesProfile() throws {
        let value = FediverseProfile.variable(for: .init(
            bio: " Line one\r\nLine \"two\"\u{0}\n", banner: "/fediverse-banner.png",
            links: [.init(name: "Website", value: "https://amy.example"), .init(name: " ", value: "x")]))
        let profile = try decode(value)
        #expect(profile["summary"] as? String == "Line one\nLine \"two\"")
        #expect(profile["image"] as? String == "/fediverse-banner.png")
        #expect(profile["fields"] as? [[String: String]] == [["name": "Website", "value": "https://amy.example"]])
        #expect(value?.contains("\n") == false)
    }

    @Test("is absent when there is nothing to say")
    func absentWhenEmpty() {
        #expect(FediverseProfile.variable(for: nil) == nil)
        #expect(FediverseProfile.variable(for: .init()) == nil)
        #expect(FediverseProfile.variable(for: .init(bio: "  ", links: [])) == nil)
    }

    @Test("never goes over Cloudflare's limit: the links go first, then the bio")
    func staysUnderTheLimit() throws {
        let long = String(repeating: "é", count: 1_000)
        let links = (1...4).map { DomainConfig.Fediverse.Link(name: "\($0)", value: long) }
        let value = try #require(FediverseProfile.variable(for: .init(bio: "Hello", links: links)))
        #expect(value.utf8.count <= FediverseProfile.maximumBytes)
        let profile = try decode(value)
        #expect(profile["summary"] as? String == "Hello")
        #expect((profile["fields"] as? [[String: String]])?.map { $0["name"] } == ["1", "2"])

        let noBio = try decode(FediverseProfile.variable(for: .init(
            bio: String(repeating: "é", count: 5_000), banner: "/b.png", links: links)))
        #expect(noBio.keys.sorted() == ["image"])
        #expect(FediverseProfile.variable(for: .init(bio: String(repeating: "é", count: 5_000))) == nil)
    }

    @Test("TOML can hold the variable")
    func tomlString() {
        #expect(WorkerComposition.tomlBasicString(#"{"summary":"a \"b\"\nc"}"#) == #""{\"summary\":\"a \\\"b\\\"\\nc\"}""#)
    }

    @Test("anglesite.json keeps the section, and a broken section doesn't lose the rest of the file")
    func domainConfigRoundTrip() throws {
        let config = try JSONDecoder().decode(DomainConfig.self, from: Data(
            #"{"version":1,"domain":{"hostname":"site.example"},"fediverse":{"bio":"Hi","links":[{"name":"a","value":"b"}]}}"#.utf8))
        #expect(config.fediverse == .init(bio: "Hi", links: [.init(name: "a", value: "b")]))
        #expect(try JSONDecoder().decode(DomainConfig.self, from: JSONEncoder().encode(config)) == config)

        let broken = try JSONDecoder().decode(DomainConfig.self, from: Data(
            #"{"version":1,"domain":{"hostname":"site.example"},"fediverse":{"bio":7}}"#.utf8))
        #expect(broken.fediverse == nil)
        #expect(broken.domain?.hostname == "site.example")
    }
}
