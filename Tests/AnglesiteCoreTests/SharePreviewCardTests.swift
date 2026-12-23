import Foundation
import Testing
@testable import AnglesiteCore

@Suite("SharePreviewCard")
struct SharePreviewCardTests {
    private let pageURL = URL(string: "http://localhost:4321/about")!

    @Test("full metadata carries through title, description, image, and domain")
    func fullMetadata() {
        let metadata = LinkMetadata(
            title: "About Us", description: "Who we are.", siteName: "Example",
            imageURL: "https://cdn.example.com/card.jpg")
        let card = SharePreviewCard.make(from: metadata, pageURL: pageURL)
        #expect(card.title == "About Us")
        #expect(card.description == "Who we are.")
        #expect(card.imageURL == URL(string: "https://cdn.example.com/card.jpg"))
        #expect(card.domain == "localhost:4321")
    }

    @Test("missing title surfaces as nil, not an invented value")
    func missingTitle() {
        let metadata = LinkMetadata(title: nil, description: "Who we are.")
        let card = SharePreviewCard.make(from: metadata, pageURL: pageURL)
        #expect(card.title == nil)
    }

    @Test("missing description surfaces as nil, not an invented value")
    func missingDescription() {
        let metadata = LinkMetadata(title: "About Us", description: nil)
        let card = SharePreviewCard.make(from: metadata, pageURL: pageURL)
        #expect(card.description == nil)
    }

    @Test("missing image surfaces as nil — never substitute artwork")
    func missingImage() {
        let metadata = LinkMetadata(title: "About Us", description: "Who we are.", imageURL: nil)
        let card = SharePreviewCard.make(from: metadata, pageURL: pageURL)
        #expect(card.imageURL == nil)
    }

    @Test("a relative og:image is resolved to absolute against the page URL")
    func relativeImageResolved() {
        let metadata = LinkMetadata(title: "About Us", imageURL: "/card.png")
        let card = SharePreviewCard.make(from: metadata, pageURL: pageURL)
        #expect(card.imageURL == URL(string: "http://localhost:4321/card.png"))
    }

    @Test("a non-http(s) og:image (e.g. data:) is dropped, never passed through")
    func nonHTTPImageDropped() {
        let metadata = LinkMetadata(title: "About Us", imageURL: "javascript:alert(1)")
        let card = SharePreviewCard.make(from: metadata, pageURL: pageURL)
        #expect(card.imageURL == nil)
    }

    @Test("display domain is the page URL's host, plus its port when it has one")
    func displayDomainWithPort() {
        #expect(SharePreviewCard.displayDomain(for: URL(string: "http://localhost:4321/about")!) == "localhost:4321")
        #expect(SharePreviewCard.displayDomain(for: URL(string: "https://example.com/about")!) == "example.com")
        #expect(SharePreviewCard.displayDomain(for: URL(string: "https://example.com:8443/about")!) == "example.com:8443")
    }

    // MARK: - The site's own picture, in the preview

    @Test("a picture on the published site's address is loaded from the preview server instead")
    func ownPictureComesFromPreview() {
        let metadata = LinkMetadata(
            title: "About Us", siteName: "Example",
            imageURL: "https://example.com/images/my%20shop.jpg?v=2", pageAddress: "https://example.com/about/")
        let card = SharePreviewCard.make(from: metadata, pageURL: pageURL)
        #expect(card.imageURL?.absoluteString == "http://localhost:4321/images/my%20shop.jpg?v=2")
        #expect(card.siteName == "Example")
    }

    @Test("a picture on any other address stays where it is", arguments: [
        "https://cdn.example.com/a.jpg", "http://example.com/a.jpg", "https://example.com:8443/a.jpg",
    ])
    func otherPictureStays(image: String) {
        let metadata = LinkMetadata(imageURL: image, pageAddress: "https://example.com/about/")
        #expect(SharePreviewCard.make(from: metadata, pageURL: pageURL).imageURL?.absoluteString == image)
    }
}
