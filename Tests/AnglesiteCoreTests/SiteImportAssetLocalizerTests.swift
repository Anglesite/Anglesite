import Foundation
import Testing
#if canImport(Darwin)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif
@testable import AnglesiteCore

@Suite struct SiteImportAssetLocalizerTests {
    /// A real 1x1 PNG, so `LinkImageAsset.format(sniffing:)` sniffs it as `.png`.
    private static let pngBytes = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
    )!

    /// Creates an isolated snapshot directory (with the PNG written under it) and an isolated
    /// site directory, both cleaned up by the caller via the returned URLs.
    private func makeFixture() throws -> (snapshotDirectory: URL, siteDirectory: URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("AssetLocalizerTests-\(UUID().uuidString)", isDirectory: true)
        let snapshotDirectory = base.appendingPathComponent("snapshot", isDirectory: true)
        let siteDirectory = base.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siteDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: snapshotDirectory.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Self.pngBytes.write(to: snapshotDirectory.appendingPathComponent("assets/photo.png"))
        return (snapshotDirectory, siteDirectory)
    }

    private func cleanup(_ snapshotDirectory: URL) {
        try? FileManager.default.removeItem(at: snapshotDirectory.deletingLastPathComponent())
    }

    @Test func installsCapturedImageAndRewritesMarkdown() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        let imageURL = "https://example.com/photo.png"
        let snapshot = ImportSnapshot(
            siteURL: "https://example.com", probes: SiteProbes(), pages: [],
            assets: [CapturedAsset(sourceURL: imageURL, relativePath: "assets/photo.png")],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "See ![alt](\(imageURL))",
            imageURLs: [imageURL], itemSlug: "hello",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        // LinkImageAsset.fileName (existing, not modified here) always prefixes "link-", so the
        // installed path is /images/link-<slug>-<n>.<ext>, not /images/<slug>-<n>.<ext>.
        #expect(result.markdown == "See ![alt](/images/link-hello-1.png)")
        #expect(result.installedPaths == ["public/images/link-hello-1.png"])
        #expect(result.problems.isEmpty)

        let installedFile = siteDirectory.appendingPathComponent("public/images/link-hello-1.png")
        #expect(FileManager.default.fileExists(atPath: installedFile.path))
    }

    @Test func replacesAllOccurrencesOfTheSameURL() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        let imageURL = "https://example.com/photo.png"
        let snapshot = ImportSnapshot(
            siteURL: "https://example.com", probes: SiteProbes(), pages: [],
            assets: [CapturedAsset(sourceURL: imageURL, relativePath: "assets/photo.png")],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "![a](\(imageURL)) and again ![b](\(imageURL))",
            imageURLs: [imageURL], itemSlug: "twice",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        #expect(result.markdown == "![a](/images/link-twice-1.png) and again ![b](/images/link-twice-1.png)")
        #expect(result.problems.isEmpty)
    }

    @Test func missingAssetYieldsOneProblemAndLeavesURLUnchanged() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        let missingURL = "https://example.com/missing.png"
        let snapshot = ImportSnapshot(
            siteURL: "https://example.com", probes: SiteProbes(), pages: [], assets: [],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "See ![alt](\(missingURL))",
            imageURLs: [missingURL], itemSlug: "hello",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        #expect(result.markdown == "See ![alt](\(missingURL))")
        #expect(result.installedPaths.isEmpty)
        #expect(result.problems.count == 1)
        #expect(result.problems[0].sourceURL == missingURL)
        #expect(result.problems[0].kind == .imageNotCopied)
        #expect(result.problems[0].message.hasPrefix("Image could not be imported:"))
    }

    @Test func unreadableFileYieldsOneProblemAndLeavesURLUnchanged() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        // Asset record exists, but no file was written at that relative path.
        let imageURL = "https://example.com/ghost.png"
        let snapshot = ImportSnapshot(
            siteURL: "https://example.com", probes: SiteProbes(), pages: [],
            assets: [CapturedAsset(sourceURL: imageURL, relativePath: "assets/ghost.png")],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "![alt](\(imageURL))",
            imageURLs: [imageURL], itemSlug: "hello",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        #expect(result.markdown == "![alt](\(imageURL))")
        #expect(result.problems.count == 1)
    }

    @Test func oversizedImageIsRefused() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        // Build an oversized but still PNG-signed payload so only the size check trips.
        var oversized = Self.pngBytes
        oversized.append(Data(repeating: 0, count: ImportedFile.maximumBytes + 1))
        let imageURL = "https://example.com/huge.png"
        try oversized.write(to: snapshotDirectory.appendingPathComponent("assets/huge.png"))
        let snapshot = ImportSnapshot(
            siteURL: "https://example.com", probes: SiteProbes(), pages: [],
            assets: [CapturedAsset(sourceURL: imageURL, relativePath: "assets/huge.png")],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "![alt](\(imageURL))",
            imageURLs: [imageURL], itemSlug: "hello",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        #expect(result.markdown == "![alt](\(imageURL))")
        #expect(result.installedPaths.isEmpty)
        #expect(result.problems.count == 1)
    }

    @Test func svgComesOverWithoutItsScript() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        let svgBytes = Data("<svg xmlns='http://www.w3.org/2000/svg'><script>a()</script><path/></svg>".utf8)
        let imageURL = "https://example.com/icon.svg"
        try svgBytes.write(to: snapshotDirectory.appendingPathComponent("assets/icon.svg"))
        let snapshot = ImportSnapshot(
            siteURL: "https://example.com", probes: SiteProbes(), pages: [],
            assets: [CapturedAsset(sourceURL: imageURL, relativePath: "assets/icon.svg")],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "![alt](\(imageURL))",
            imageURLs: [imageURL], itemSlug: "hello",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        #expect(result.markdown == "![alt](/images/link-hello-1.svg)")
        #expect(result.problems.isEmpty)
        let file = siteDirectory.appendingPathComponent("public/images/link-hello-1.svg")
        #expect(try String(contentsOf: file, encoding: .utf8) == "<svg xmlns='http://www.w3.org/2000/svg'><path/></svg>")
    }

    @Test func webPageWithTheNameOfAnSVGIsRefused() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        let imageURL = "https://example.com/gone.svg"
        try Data("<!DOCTYPE html><html><svg/></html>".utf8).write(to: snapshotDirectory.appendingPathComponent("assets/gone.svg"))
        let snapshot = ImportSnapshot(
            siteURL: "https://example.com", probes: SiteProbes(), pages: [],
            assets: [CapturedAsset(sourceURL: imageURL, relativePath: "assets/gone.svg")],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "![alt](\(imageURL))",
            imageURLs: [imageURL], itemSlug: "hello",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        #expect(result.installedPaths.isEmpty)
        #expect(result.problems.count == 1)
    }

    @Test func multipleImagesAreIndexedInOrder() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        let urlOne = "https://example.com/one.png"
        let urlTwo = "https://example.com/two.png"
        try Self.pngBytes.write(to: snapshotDirectory.appendingPathComponent("assets/two.png"))
        let snapshot = ImportSnapshot(
            siteURL: "https://example.com", probes: SiteProbes(), pages: [],
            assets: [
                CapturedAsset(sourceURL: urlOne, relativePath: "assets/photo.png"),
                CapturedAsset(sourceURL: urlTwo, relativePath: "assets/two.png"),
            ],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "![a](\(urlOne)) ![b](\(urlTwo))",
            imageURLs: [urlOne, urlTwo], itemSlug: "gallery",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        #expect(result.markdown == "![a](/images/link-gallery-1.png) ![b](/images/link-gallery-2.png)")
        #expect(result.installedPaths == ["public/images/link-gallery-1.png", "public/images/link-gallery-2.png"])
        #expect(result.problems.isEmpty)
    }

    /// A plain substring replace would corrupt a longer, distinct URL that merely starts with the
    /// exact URL being replaced (e.g. a `?v=2` query-string variant) — regression coverage for
    /// that boundary bug.
    @Test func doesNotCorruptALongerURLThatStartsWithTheExactMatch() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        let exactURL = "https://e.com/photo.jpg"
        let variantURL = "https://e.com/photo.jpg?v=2"
        let snapshot = ImportSnapshot(
            siteURL: "https://e.com", probes: SiteProbes(), pages: [],
            assets: [CapturedAsset(sourceURL: exactURL, relativePath: "assets/photo.png")],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "![a](\(exactURL)) ![b](\(variantURL)) ![c](\(exactURL))",
            imageURLs: [exactURL], itemSlug: "hello",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        #expect(result.markdown == "![a](/images/link-hello-1.png) ![b](\(variantURL)) ![c](/images/link-hello-1.png)")
        #expect(result.problems.isEmpty)
    }

    /// The same URL appearing twice in `imageURLs` (e.g. an item referencing one photo from both
    /// the body and a `photos` frontmatter field) must not re-install the same bytes under a new
    /// slug — that would leave `installedPaths`/`localizedURLs` inconsistent with what the
    /// markdown actually references. The first occurrence wins; the duplicate is a true no-op.
    @Test func duplicateImageURLsInstallOnlyOnce() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        let imageURL = "https://example.com/photo.png"
        let snapshot = ImportSnapshot(
            siteURL: "https://example.com", probes: SiteProbes(), pages: [],
            assets: [CapturedAsset(sourceURL: imageURL, relativePath: "assets/photo.png")],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "![a](\(imageURL))",
            imageURLs: [imageURL, imageURL], itemSlug: "hello",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        #expect(result.markdown == "![a](/images/link-hello-1.png)")
        #expect(result.installedPaths == ["public/images/link-hello-1.png"])
        #expect(result.installedPaths.count == 1)
        #expect(result.localizedURLs == [imageURL: "/images/link-hello-1.png"])
        #expect(result.problems.isEmpty)
    }

    /// A right-boundary-only guard lets a captured URL that appears as the *suffix* of a longer
    /// token (e.g. embedded in a tracking link's query string) get rewritten too, mangling the
    /// outer URL. A symmetric left-boundary negative lookbehind must prevent that while still
    /// matching a standalone occurrence directly preceded by Markdown syntax like `(`.
    @Test func doesNotCorruptAURLEmbeddedAsASuffixOfALongerToken() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }

        let imageURL = "https://x.com/photo.jpg"
        let trackingURL = "https://analytics.example.com/hit?dest=\(imageURL)"
        let snapshot = ImportSnapshot(
            siteURL: "https://x.com", probes: SiteProbes(), pages: [],
            assets: [CapturedAsset(sourceURL: imageURL, relativePath: "assets/photo.png")],
            conversions: [:])

        let result = AssetLocalizer.localize(
            markdown: "[track](\(trackingURL)) and ![img](\(imageURL))",
            imageURLs: [imageURL], itemSlug: "hello",
            snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)

        #expect(result.markdown == "[track](\(trackingURL)) and ![img](/images/link-hello-1.png)")
        #expect(result.problems.isEmpty)
    }

    #if canImport(Darwin)
    @Test("A photo of more than 10 MB comes in smaller, and without the place where it was taken")
    func largePhoto() throws {
        let (snapshotDirectory, siteDirectory) = try makeFixture()
        defer { cleanup(snapshotDirectory) }
        // Each pixel has a color of its own, as in a photo, so the file is large.
        let width = 4000, height = 3000
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        let provider = try #require(CGDataProvider(data: pixels as CFData))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        var properties = ImageOptimizerTests.taggedProperties()
        properties[kCGImageDestinationLossyCompressionQuality] = 1.0
        let photo = ImageOptimizerTests.encode(image, type: .jpeg, properties: properties)
        #expect(photo.count > 10_000_000)
        try photo.write(to: snapshotDirectory.appendingPathComponent("assets/photo.jpg"))

        let url = "https://example.com/photo.jpg"
        let result = AssetLocalizer.localize(
            markdown: "![Kiln](\(url))", imageURLs: [url], itemSlug: "kiln",
            snapshot: ImportSnapshot(
                siteURL: "https://example.com", probes: SiteProbes(), pages: [],
                assets: [CapturedAsset(sourceURL: url, relativePath: "assets/photo.jpg")], conversions: [:]),
            snapshotDirectory: snapshotDirectory, siteDirectory: siteDirectory)
        #expect(result.markdown == "![Kiln](/images/link-kiln-1.jpg)")
        #expect(result.madeSmaller == 1 && result.problems.isEmpty)
        let written = try Data(contentsOf: siteDirectory.appendingPathComponent("public/images/link-kiln-1.jpg"))
        #expect(written.count < photo.count)
        #expect(!ImageOptimizer.containsLocation(written))
        #expect(ImageOptimizerTests.properties(of: written)[kCGImagePropertyPixelWidth] as? Int == ImageOptimizer.defaultMaxPixelSize)
    }
    #endif
}
