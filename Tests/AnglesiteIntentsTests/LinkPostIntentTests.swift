import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteIntents

@Suite("AddLinkPostIntent")
struct LinkPostIntentTests {
    private static let aSite = "site-1"

    private func entity() -> SiteEntity {
        SiteEntity(TestStore.site(id: Self.aSite, name: "My Site"))
    }

    /// Records the createTyped call the intent makes.
    private final class Recorder: @unchecked Sendable {
        var calls: [(siteID: String, typeID: String, title: String, slug: String?, fieldValues: [String: String])] = []
    }

    @Test("forwards bookmarkOf, body, draft=true by default; fetches title when absent")
    func forwardsAndFetches() async throws {
        let recorder = Recorder()
        let creator: ContentCreationWorkflow.TypedSlugCreator = { siteID, typeID, title, slug, fieldValues, _ in
            recorder.calls.append((siteID, typeID, title, slug, fieldValues))
            return .created(filePath: "src/content/bookmarks/example.md", identifier: "example")
        }
        try await TypedContentOverride.$scoped.withValue(creator) {
            try await LinkMetadataOverride.$scoped.withValue({ _ in LinkMetadata(title: "Fetched Title") }) {
                var intent = AddLinkPostIntent()
                intent.site = entity()
                intent.url = URL(string: "https://example.com/post")!
                intent.commentary = "Neat."
                intent.publish = false
                _ = try await intent.perform()
            }
        }
        let call = try #require(recorder.calls.first)
        #expect(call.typeID == "bookmark")
        #expect(call.title == "Fetched Title")
        #expect(call.fieldValues["bookmarkOf"] == "https://example.com/post")
        #expect(call.fieldValues["body"] == "Neat.")
        #expect(call.fieldValues["draft"] == "true")
    }

    @Test("publish=true writes draft=false; explicit title skips the fetch")
    func publishAndExplicitTitle() async throws {
        let recorder = Recorder()
        let creator: ContentCreationWorkflow.TypedSlugCreator = { siteID, typeID, title, slug, fieldValues, _ in
            recorder.calls.append((siteID, typeID, title, slug, fieldValues))
            return .created(filePath: "src/content/bookmarks/x.md", identifier: "x")
        }
        try await TypedContentOverride.$scoped.withValue(creator) {
            try await LinkMetadataOverride.$scoped.withValue({ _ in
                Issue.record("must not fetch when a title is supplied")
                return LinkMetadata()
            }) {
                var intent = AddLinkPostIntent()
                intent.site = entity()
                intent.url = URL(string: "https://example.com/post")!
                intent.title2 = "My Title"
                intent.publish = true
                _ = try await intent.perform()
            }
        }
        let call = try #require(recorder.calls.first)
        #expect(call.title == "My Title")
        #expect(call.fieldValues["draft"] == "false")
        #expect(call.fieldValues["body"] == "")  // no commentary → explicit empty body, never the placeholder
    }

    /// Runs the intent with the owner's answer set to no, and returns what it wrote.
    private func callsAfterDecline(publish: Bool) async throws -> Int {
        let recorder = Recorder()
        let creator: ContentCreationWorkflow.TypedSlugCreator = { siteID, typeID, title, slug, fieldValues, _ in
            recorder.calls.append((siteID, typeID, title, slug, fieldValues))
            return .created(filePath: "src/content/bookmarks/x.md", identifier: "x")
        }
        try await TypedContentOverride.$scoped.withValue(creator) {
            try await ConfirmationOverride.$scoped.withValue(.decline) {
                var intent = AddLinkPostIntent()
                intent.site = entity()
                intent.url = URL(string: "https://example.com/post")!
                intent.title2 = "My Title"
                intent.publish = publish
                _ = try await intent.perform()
            }
        }
        return recorder.calls.count
    }

    @Test("with Publish on, nothing is written when the owner says no (#2755)")
    func publishDeclined() async throws {
        #expect(try await callsAfterDecline(publish: true) == 0)
    }

    @Test("a draft is saved with no question (#2755)")
    func draftDoesNotAsk() async throws {
        #expect(try await callsAfterDecline(publish: false) == 1)
    }

    @Test("the publish question names the linked site, the title and what visitors will see")
    func publishQuestion() throws {
        let url = try #require(URL(string: "https://example.com/post"))
        #expect(LinkPostDialogs.publishConfirmation(url: url, title: "A Title", siteName: "My Site")
            == "Publish a link to example.com on My Site, with the title “A Title”? Visitors will see this as soon as your site publishes.")
        #expect(LinkPostDialogs.publishConfirmation(url: url, title: "", siteName: "My Site")
            == "Publish a link to example.com on My Site? Visitors will see this as soon as your site publishes.")
        // The title can come from someone else's page. A long one doesn't hide the last sentence.
        let long = LinkPostDialogs.publishConfirmation(url: url, title: String(repeating: "x", count: 400), siteName: "My Site")
        #expect(long.hasSuffix(PublicChangeDialogs.visitorsWillSee))
        #expect(long.count < 200)
        // A long host keeps its end, which says whose site it is.
        let label = String(repeating: "x", count: 60)
        let disguised = try #require(URL(string: "https://harborbakery.com.\(label).example.net/"))
        let question = LinkPostDialogs.publishConfirmation(url: disguised, title: "", siteName: "My Site")
        #expect(question.contains(".example.net on My Site"))
        #expect(!question.contains("harborbakery.com"))
    }

    @Test("fetch failure still creates, with an empty title")
    func fetchFailureProceeds() async throws {
        let recorder = Recorder()
        let creator: ContentCreationWorkflow.TypedSlugCreator = { siteID, typeID, title, slug, fieldValues, _ in
            recorder.calls.append((siteID, typeID, title, slug, fieldValues))
            return .created(filePath: "src/content/bookmarks/y.md", identifier: "y")
        }
        try await TypedContentOverride.$scoped.withValue(creator) {
            try await LinkMetadataOverride.$scoped.withValue({ _ in
                throw LinkMetadataFetchError(reason: "offline")
            }) {
                var intent = AddLinkPostIntent()
                intent.site = entity()
                intent.url = URL(string: "https://example.com/post")!
                _ = try await intent.perform()
            }
        }
        #expect(recorder.calls.first?.title == "")
    }

    @Test("dialog wording is honest about draft vs published-pending-deploy")
    func dialogs() {
        let ok = ContentCreateResult.created(filePath: "src/content/bookmarks/z.md", identifier: "z")
        #expect(LinkPostDialogs.created(ok, siteName: "My Site", published: false)
            == "Saved a link post draft on My Site.")
        #expect(LinkPostDialogs.created(ok, siteName: "My Site", published: true)
            == "Published a link post to My Site — it goes live the next time the site publishes.")
        #expect(LinkPostDialogs.created(.failed(reason: "boom"), siteName: "My Site", published: false)
            == "Couldn’t add that link post to My Site. Your other content is unchanged. Try again.")
    }

    @Test("returned PostEntity mirrors the publish state, not PostEntity's draft default")
    func createdEntityDraftState() {
        let ok = ContentCreateResult.created(filePath: "src/content/bookmarks/z.md", identifier: "z")
        let published = AddLinkPostIntent.createdLinkPost(ok, siteID: Self.aSite, title: "T", published: true)
        #expect(published?.isDraft == false)
        let draft = AddLinkPostIntent.createdLinkPost(ok, siteID: Self.aSite, title: "T", published: false)
        #expect(draft?.isDraft == true)
        #expect(AddLinkPostIntent.createdLinkPost(
            .failed(reason: "x"), siteID: Self.aSite, title: "T", published: true) == nil)
    }
}
