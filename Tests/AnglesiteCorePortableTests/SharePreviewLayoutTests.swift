// Portable target so that the Linux CI leg runs it; the rules are pure values.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("SharePreviewLayout (#1995)")
struct SharePreviewLayoutTests {
    private static func card(picture: Bool = true, siteName: String? = "Acme") -> SharePreviewCard {
        SharePreviewCard(
            title: "About", description: "Who we are.",
            imageURL: picture ? URL(string: "http://localhost:4321/a.jpg") : nil,
            siteName: siteName, domain: "example.com")
    }

    private static let landscape = SharePreviewLayout.PictureSize(width: 1600, height: 900)
    private static let portrait = SharePreviewLayout.PictureSize(width: 900, height: 1600)

    private static func texts(_ layout: SharePreviewLayout) -> [String?] { layout.lines.map(\.text) }

    @Test("the general card shows every field, and no stand-in for a missing picture")
    func general() {
        let layout = Self.card().layout(for: .general)
        #expect(layout.picture == .banner(aspectRatio: 1200.0 / 630.0))
        #expect(Self.texts(layout) == ["About", "Who we are.", "example.com"])
        #expect(Self.card(picture: false).layout(for: .general).picture == .none)
    }

    @Test("Mastodon puts the site's name first, and falls back to the domain")
    func mastodonSiteLine() {
        #expect(Self.texts(Self.card().layout(for: .mastodon)) == ["Acme", "About", "Who we are."])
        #expect(Self.card(siteName: nil).layout(for: .mastodon).lines.first?.text == "example.com")
    }

    @Test("Mastodon gives the whole width only to a picture wider than it is high")
    func mastodonPicture() {
        let wide = Self.card().layout(for: .mastodon, pictureSize: Self.landscape)
        #expect(wide.picture == .banner(aspectRatio: 1.91))
        #expect(wide.lines.map(\.lineLimit) == [1, 2, 1])

        for size in [Self.portrait, .init(width: 1200, height: 1200)] {
            let narrow = Self.card().layout(for: .mastodon, pictureSize: size)
            #expect(narrow.picture == .thumbnail)
            #expect(narrow.lines.map(\.lineLimit) == [1, 1, 1])
        }

        let bare = Self.card(picture: false).layout(for: .mastodon)
        #expect(bare.picture == .icon)
        #expect(bare.lines.map(\.lineLimit) == [1, 1, 1])
    }

    @Test("Bluesky gives the description more room when there is no picture")
    func bluesky() {
        let layout = Self.card().layout(for: .bluesky, pictureSize: Self.portrait)
        #expect(layout.picture == .banner(aspectRatio: 1200.0 / 630.0))
        #expect(Self.texts(layout) == ["About", "Who we are.", "example.com"])
        #expect(layout.lines.map(\.lineLimit) == [3, 2, 1])
        let bare = Self.card(picture: false).layout(for: .bluesky)
        #expect(bare.picture == .none)
        #expect(bare.lines.map(\.lineLimit) == [3, 4, 1])
    }

    @Test("Messages shows no description, and an icon for a picture under 150 pixels wide")
    func messages() {
        let layout = Self.card().layout(for: .messages, pictureSize: .init(width: 150, height: 100))
        #expect(layout.picture == .banner(aspectRatio: nil))
        #expect(Self.texts(layout) == ["About", "example.com"])
        #expect(Self.card().layout(for: .messages, pictureSize: .init(width: 149, height: 100)).picture == .icon)
        #expect(Self.card(picture: false).layout(for: .messages).picture == .icon)
    }

    @Test("until the picture has loaded, a page with one is taken to have a large one", arguments: SharePreviewNetwork.allCases)
    func unknownSize(network: SharePreviewNetwork) {
        guard case .banner = Self.card().layout(for: network).picture else {
            Issue.record("expected a banner for \(network)")
            return
        }
    }

    @Test("a missing title or description stays missing, for the view to say so", arguments: SharePreviewNetwork.allCases)
    func missingTexts(network: SharePreviewNetwork) {
        let empty = SharePreviewCard(title: nil, description: nil, imageURL: nil, domain: "example.com")
        let lines = empty.layout(for: network).lines
        #expect(lines.contains { $0.role == .title && $0.text == nil })
        #expect(lines.allSatisfy { $0.role == .site || $0.text == nil })
    }
}
