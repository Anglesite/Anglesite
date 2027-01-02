// The keys of the records in the owner's Bluesky account, and the layouts that name them (#2819).
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Record keys are TIDs (#2819)")
struct ATProtoRecordKeyTests {
    private static let site = "11111111-2222-3333-4444-555555555555"

    private static func key(milliseconds: Double, _ seed: String) -> String {
        ATProtoRecordKey.make(date: Date(timeIntervalSince1970: milliseconds / 1000), seed: seed)
    }

    // The template makes the same keys (`scripts/standard-site.ts`). The values of the first two tests
    // stand in `scripts/standard-site.test.ts` too. When one side changes, only its own suite fails:
    // make the other side the same again, and don't change the values. A key that changes gives every
    // published post a second record.

    @Test("the rule for a date and a seed is the one of @dwk/standard-site")
    func dated() {
        #expect(Self.key(milliseconds: 1_798_279_200_000, "/posts/hello") == "3n5ku2ismwgze") // 2026-12-26T10:00Z
        #expect(Self.key(milliseconds: 1_767_225_600_000, "/notes/hello/") == "3mbd3542kc24t") // 2026-01-01
        #expect(Self.key(milliseconds: 1_657_274_400_250, "/blog/caf%C3%A9/") == "3j5d33ysb5iyq") // 2022-07-08T10:00:00.250Z
        #expect(Self.key(milliseconds: -14_182_980_000, "/moon/") == "2222222223jzg") // 1969-07-20T20:17Z
    }

    @Test("the publication's key is a part of each document's key")
    func records() {
        func entry(_ path: String, milliseconds: Double?) -> StandardSiteDocumentPlan.Entry {
            .init(
                sourceFile: "src/content/entry.md", path: path, title: "Hello", description: nil, tags: [],
                publishedAt: milliseconds.map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date(),
                isDated: milliseconds != nil, updatedAt: nil, textContent: "")
        }
        let note = entry("/notes/hello/", milliseconds: 1_767_225_600_000) // 2026-01-01
        let event = entry("/events/hello-event/", milliseconds: nil)

        let own = StandardSitePublishCommand.publicationKey(siteID: Self.site, config: "ATPROTO_SITE_ID=\(Self.site)\n")
        #expect(own == "2xewzdeb5bjyt")
        #expect(StandardSitePublishCommand.documentKey(publicationKey: own, entry: note) == "3mbd3542kroes")
        #expect(StandardSitePublishCommand.documentKey(publicationKey: own, entry: event) == "2uukhox2e2spp")

        // The key of a record that the site had before it came to Anglesite.
        let earlier = StandardSitePublishCommand.publicationKey(siteID: Self.site, config: "ATPROTO_SITE_ID=3lwafzkjqm25s\n")
        #expect(earlier == "3lwafzkjqm25s")
        #expect(StandardSitePublishCommand.documentKey(publicationKey: earlier, entry: note) == "3mbd3542knjsl")
        #expect(StandardSitePublishCommand.documentKey(publicationKey: earlier, entry: event) == "236l3dlo7c7fm")
    }

    @Test("every key is a TID, and no two are equal")
    func format() {
        var keys = (0..<2000).map { ATProtoRecordKey.make(seed: "site-1\n/events/\($0)/") }
        keys += [Date.distantPast, .distantFuture, .now].map { ATProtoRecordKey.make(date: $0, seed: "/a/") }
        for key in keys { #expect(key.wholeMatch(of: #/[234567a-j][234567a-z]{12}/#) != nil, "\(key)") }
        #expect(Set(keys).count == keys.count)
    }

    @Test("a record's address has three parts")
    func address() throws {
        let address = try #require(ATProtoRecordAddress("at://did:plc:owner/site.standard.document/3abc"))
        #expect(address.account == "did:plc:owner")
        #expect(address.collection == "site.standard.document")
        #expect(address.key == "3abc")
        for other in ["", "at://did:plc:owner", "at://did:plc:owner/site.standard.document", "https://a.example/b/c"] {
            #expect(ATProtoRecordAddress(other) == nil, "\(other)")
        }
    }
}
