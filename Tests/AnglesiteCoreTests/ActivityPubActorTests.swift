import Testing
import Foundation
@testable import AnglesiteCore

@Suite("ActivityPubActor")
struct ActivityPubActorTests {
    /// The actor's address and shared inbox setting for a site with this `.site-config`.
    private func resolve(siteConfig: String?) throws -> (url: String, sharedInbox: Bool) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ActivityPubActorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        if let siteConfig {
            try siteConfig.write(
                to: directory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath),
                atomically: true, encoding: .utf8)
        }
        let site = try #require(URL(string: "https://example.com"))
        return (
            ActivityPubActor.actorURL(siteURL: site, siteDirectory: directory).absoluteString,
            ActivityPubActor.keepsSharedInbox(siteDirectory: directory))
    }

    @Test("the actor is at /users/site, with no shared inbox, unless .site-config says otherwise",
          arguments: [nil, "", "AP_USERNAME=alice\n", "AP_ACTOR_SLUG=\nAP_SHARED_INBOX=false\n"] as [String?])
    func defaultAddress(siteConfig: String?) throws {
        let actor = try resolve(siteConfig: siteConfig)
        #expect(actor.url == "https://example.com/users/site")
        #expect(!actor.sharedInbox)
    }

    /// The case is kept: a path is case-sensitive, unlike a handle.
    @Test("a site that came with an actor keeps its address and its shared inbox (#2684)")
    func keptAddress() throws {
        let actor = try resolve(siteConfig: "AP_ACTOR_SLUG=Alice.B\nAP_SHARED_INBOX=true\n")
        #expect(actor.url == "https://example.com/users/Alice.B")
        #expect(actor.sharedInbox)
    }

    /// The app builds the default address to reach a collection the template's Worker serves. If
    /// the template ever changes `DEFAULT_ACTOR_SLUG`, the Followers pane would silently 404 — this
    /// is the guard that turns that into a build failure instead.
    @Test("matches DEFAULT_ACTOR_SLUG in the template worker")
    func matchesTemplateConstant() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let workerURL = repoRoot.appendingPathComponent("Resources/Template/worker/worker.ts")
        let source = try String(contentsOf: workerURL, encoding: .utf8)
        #expect(source.contains("const DEFAULT_ACTOR_SLUG = \"\(ActivityPubActor.defaultSlug)\";"))
        #expect(source.contains("env.\(ActivityPubActor.slugKey)"))
        #expect(source.contains("env.\(ActivityPubActor.sharedInboxKey)"))
    }
}
