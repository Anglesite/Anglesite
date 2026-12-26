import Testing
import Foundation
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

    @Test("Every picture that the views name is in the asset catalog", arguments:
        ["AboutArt", "SprayWall"] + PhasePanel.allCases.flatMap { [$0.litImageName, $0.dimImageName] })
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

    @Test("The macOS version is only its number")
    func systemVersion() {
        #expect(AboutInfo.number(of: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)) == "27.2")
        #expect(AboutInfo.number(of: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)) == "27.2.1")
    }
}
