import Testing
import Foundation
import ImageIO
import AnglesiteCore
@testable import AnglesiteAppCore

/// A missing picture is an empty box at run time and no build error, so these tests look for each one.
@Suite("Spray-paint identity")
struct SprayPaintIdentityTests {
    private static let assets = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Assets.xcassets", isDirectory: true)

    private struct ImageSet: Decodable {
        struct Entry: Decodable { var filename: String? }
        var images: [Entry]
    }

    static let sheetNames: [String] = {
        var names: Set<String> = []
        for count in 0...3 { names.formUnion(PhasePanel.allCases.compactMap { $0.sheetName(filledCount: count) }) }
        return names.sorted()
    }()

    static let pictureNames: [String] = {
        var names = ["AboutArt", "AboutArtPartial", "AboutArtOff", "SprayWall"] + sheetNames
        for panel in PhasePanel.allCases { names += [panel.litImageName, panel.dimImageName] }
        return names
    }()

    @Test("Every picture that the views name is in the asset catalog", arguments: SprayPaintIdentityTests.pictureNames)
    func pictureExists(name: String) throws {
        let folder = Self.assets.appendingPathComponent("\(name).imageset", isDirectory: true)
        let set = try JSONDecoder().decode(
            ImageSet.self, from: Data(contentsOf: folder.appendingPathComponent("Contents.json")))
        let files = set.images.compactMap(\.filename)
        #expect(!files.isEmpty)
        for file in files {
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path))
        }
    }

    @Test("Every sheet has the number of square pictures that the app plays", arguments: SprayPaintIdentityTests.sheetNames)
    func sheetSize(name: String) throws {
        let file = Self.assets.appendingPathComponent("\(name).imageset/\(name)@2x.jpg")
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == NeonSheet.frameCount * image.height)
    }

    @Test("The iPhone and iPad icon is a full square in three looks, and only the dark one is transparent",
          arguments: [("icon-light", false), ("icon-dark", true), ("icon-tinted", false)])
    func mobileIcon(name: String, isTransparent: Bool) throws {
        let folder = Self.assets.deletingLastPathComponent()
            .appendingPathComponent("Assets-iOS.xcassets/AppIcon.appiconset", isDirectory: true)
        let set = try JSONDecoder().decode(
            ImageSet.self, from: Data(contentsOf: folder.appendingPathComponent("Contents.json")))
        #expect(set.images.compactMap(\.filename).contains("\(name).png"))
        let source = try #require(
            CGImageSourceCreateWithURL(folder.appendingPathComponent("\(name).png") as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 1024 && image.height == 1024)
        #expect([.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo) != isTransparent)
    }

    @Test("The newest lit panel plays its scene, and the panels before it keep only their gas")
    func activeScene() {
        let sheets = (0...3).map { count in PhasePanel.allCases.map { $0.sheetName(filledCount: count) } }
        #expect(sheets == [
            [nil, nil, nil],
            ["PhaseWalkLoop", nil, nil],
            ["PhaseWalkGas", "PhaseRunLoop", nil],
            ["PhaseWalkGas", "PhaseRunGas", "PhaseSignLoop"],
        ])
    }

    @Test("Panels light up from first to last and stay lit", arguments: 0...3)
    func panelsFillInOrder(filledCount: Int) {
        #expect(PhasePanel.allCases.map { $0.isLit(filledCount: filledCount) }
            == [filledCount >= 1, filledCount >= 2, filledCount >= 3])
    }

    @Test("The About window keeps the version, phase, system and copyright")
    func aboutInfo() {
        let info = AboutInfo(
            infoDictionary: [
                "CFBundleShortVersionString": "1.2.3",
                "CFBundleVersion": "45",
                "NSHumanReadableCopyright": "Copyright © 2026 Example.",
            ],
            system: "27.2")
        #expect(info.name == BuildInfo.appName)
        #expect(info.version == "1.2.3")
        #expect(info.build == "45")
        #expect(info.phase == BuildInfo.phase)
        #expect(info.system == "27.2")
        #expect(info.copyright == "Copyright © 2026 Example.")
    }

    @Test("The About window's links carry UTM tags, and the website shows only its host")
    func aboutLinks() {
        let tags = "?utm_source=anglesite&utm_medium=app&utm_campaign=about"
        #expect(AboutInfo.mineralURL.absoluteString == "https://en.wikipedia.org/wiki/Anglesite" + tags)
        #expect(AboutInfo.websiteURL.absoluteString == "https://anglesite.dwk.io/" + tags)
        #expect(AboutInfo.websiteURL.host() == "anglesite.dwk.io")
    }

    @Test("The first beta tester is thanked with a tagged link")
    func betaTesters() {
        #expect(BetaTester.all.first?.credit == "my mother")
        #expect(BetaTester.all.first?.website?.absoluteString
            == "https://pairadocs.farm/?utm_source=anglesite&utm_medium=app&utm_campaign=about")
        #expect(Set(BetaTester.all.map(\.id)).count == BetaTester.all.count)
    }

    @Test("The macOS version is only its number")
    func systemVersion() {
        #expect(AboutInfo.number(of: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)) == "27.2")
        #expect(AboutInfo.number(of: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)) == "27.2.1")
    }
}
