import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("PlistEditorModel profile links (#2695)")
@MainActor
struct PlistEditorModelProfileLinksTests {
    private struct Probe: RedirectProbing {
        let answers: [String: RedirectAnswer]
        func redirect(from address: String) async -> RedirectAnswer { answers[address] ?? .unknown }
    }

    private func loaded(config: String, probe: Probe) async throws -> PlistEditorModel {
        let site = try writeSiteTree(prefix: "plist-editor-profile-links", [
            ".site-config": "SITE_URL=https://news.example\n", "anglesite.json": config,
        ])
        defer { try? FileManager.default.removeItem(at: site) }
        let model = PlistEditorModel(
            file: FileRef(url: site.appendingPathComponent("Info.plist"), group: .metadata, name: "Info.plist"),
            websiteTitle: "My Test Site",
            sourceDirectory: site,
            redirectProbe: probe)
        await model.loadSocial()
        await model.loadProfileLinks()
        return model
    }

    @Test("a Gravatar link gets its steps once the other address is known to lead home")
    func gravatar() async throws {
        let model = try await loaded(
            config: #"{"version":1,"fediverse":{"links":[{"name":"Gravatar","value":"https://gravatar.com/someone"}]}}"#,
            probe: Probe(answers: ["https://www.news.example/": .leads(to: "https://news.example/")]))
        #expect(model.profileLinks.map(\.advice)
            == [.gravatarSteps(address: "https://www.news.example/", homePage: "https://news.example/")])
        // This site has no layout of the template's.
        #expect(model.profileLinksLayout == .ownersOwn)
    }

    @Test("a site with no profile links shows none")
    func noLinks() async throws {
        let model = try await loaded(config: #"{"version":1}"#, probe: Probe(answers: [:]))
        #expect(model.profileLinks.isEmpty)
    }
}
