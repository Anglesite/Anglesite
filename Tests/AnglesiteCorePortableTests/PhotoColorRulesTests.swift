import Testing
import Foundation
@testable import AnglesiteCore

/// The owner's switch for the colors that a theme gives to photos.
@Suite("Photo colors of a theme")
struct PhotoColorRulesTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    @Test("the block goes at the end of global.css, and leaves no trace when it goes away",
          arguments: ["", "a { color: red; }", "a { color: red; }\n", "a { color: red; }\n\n"])
    func roundTrip(css: String) {
        let kept = PhotoColorRules.stylesheet(css, keepingTrueColors: true)
        #expect(kept.hasPrefix(css))
        #expect(PhotoColorRules.keepsTrueColors(kept))
        #expect(PhotoColorRules.stylesheet(kept, keepingTrueColors: true) == kept)
        let back = PhotoColorRules.stylesheet(kept, keepingTrueColors: false)
        #expect(!PhotoColorRules.keepsTrueColors(back))
        #expect(back.trimmingCharacters(in: .newlines) == css.trimmingCharacters(in: .newlines))
    }

    @Test("rules after the block stay when it goes away")
    func keepsLaterRules() {
        let css = PhotoColorRules.stylesheet("a { color: red; }\n", keepingTrueColors: true) + "\nb { color: blue; }\n"
        #expect(PhotoColorRules.stylesheet(css, keepingTrueColors: false) == "a { color: red; }\n\nb { color: blue; }\n")
    }

    @Test("without its end comment, the block's own rules still go away, and other rules stay")
    func missingEndComment() {
        let css = PhotoColorRules.stylesheet("a { color: red; }\n", keepingTrueColors: true)
            .replacingOccurrences(of: "/* anglesite:photo-colors-end */", with: "b { color: blue; }")
        let back = PhotoColorRules.stylesheet(css, keepingTrueColors: false)
        #expect(!PhotoColorRules.keepsTrueColors(back))
        #expect(!back.contains(".hero-image"))
        #expect(back == "a { color: red; }\n\nb { color: blue; }\n")
    }

    @Test("a stylesheet that can't be read stays as it is") @MainActor
    func unreadableStylesheet() throws {
        let package = try DesignSettingsModelTests.package(designMD: nil)
        let cssURL = package.sourceURL.appendingPathComponent("src/styles/global.css")
        let bytes = Data([0x61, 0x7B, 0x7D, 0xFF, 0xFE, 0x0A])
        try bytes.write(to: cssURL)
        let model = DesignSettingsModel(package: package)
        model.matchesPhotos = false
        model.save()
        #expect(model.saveResult == .failure(.missingGlobalCSS))
        #expect(try Data(contentsOf: cssURL) == bytes)
    }

    @Test("a photo counts when the class is on the element round it", arguments: [
        (#"<figure class="hero-image"><img src="a.jpg"></figure>"#, true),
        (#"<div id="x" class="wide hero-image">"#, true),
        (#"<img src="/hero.png" alt="" class="hero-image" />"#, false),
        (#"<figure class="under-construction">"#, false),
    ])
    func themedPhoto(page: String, expected: Bool) {
        #expect(PhotoColorRules.hasThemedPhoto(page) == expected)
    }

    @Test("a save that stops halfway keeps the photo choice for the next save") @MainActor
    func partialSave() throws {
        let package = try DesignSettingsModelTests.package(designMD: nil)
        let designURL = package.sourceURL.appendingPathComponent("DESIGN.md")
        let model = DesignSettingsModel(package: package)
        // A folder in the place of DESIGN.md makes the second write fail.
        try FileManager.default.createDirectory(
            at: designURL.appendingPathComponent("x"), withIntermediateDirectories: true)
        model.matchesPhotos = false
        model.save()
        guard case .failure(.writeFailed(_, let written))? = model.saveResult else {
            Issue.record("the save must fail"); return
        }
        #expect(written.contains("src/styles/global.css"))
        #expect(model.hasChanges)

        try FileManager.default.removeItem(at: designURL)
        model.save()
        guard case .success(let applied)? = model.saveResult else { Issue.record("not saved"); return }
        #expect(applied.writtenFiles.contains("src/styles/global.css"))
        #expect(!model.hasChanges)
    }

    /// The block takes away a filter on the picture and the two color layers, so a style file must not
    /// change a photo in another way.
    @Test("each style file changes a photo only with what the switch can take away")
    func looksUseOnlyWhatTheBlockResets() throws {
        var treated: [String] = []
        for theme in try ThemeCatalog.load(templateURL: Self.template).themes {
            guard let path = theme.look else { continue }
            let look = try String(contentsOf: Self.template.appendingPathComponent(path), encoding: .utf8)
            #expect(look.contains(":root:root body {"), "the block wins only over rules in :root:root body: \(theme.id)")
            // From the selector to the `}` in the same column.
            let lines = look.components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains(".true-colors") {
                treated.append(theme.id)
                let indent = line.prefix { $0 == " " }
                let onImage = line.hasSuffix(" img {")
                let body = lines[(index + 1)...].prefix { $0 != indent + "}" }
                var selectors = [onImage ? "img" : ".hero-image"]
                for item in body.map({ $0.trimmingCharacters(in: .whitespaces) }) where !item.isEmpty {
                    if item == "}" { selectors.removeLast(); continue }
                    if item.hasSuffix("{") {
                        selectors.append(item.hasPrefix("@media") ? selectors[selectors.count - 1] : String(item.dropLast(2)))
                    } else if item.hasSuffix(";") {
                        switch selectors.last {
                        case "img": #expect(item.hasPrefix("filter:"), "\(theme.id): \(item)")
                        case "&::before", "&::after": break
                        default: Issue.record("\(theme.id): \(item) is not on the picture or on a color layer")
                        }
                    }
                }
            }
        }
        #expect(treated.sorted() == [
            "academia", "aero", "atompunk", "brutalism", "cassette", "coffeehouse", "craftsman", "cutecore",
            "dreamcore", "femboy", "foodcourt", "formal", "friendly", "glass", "goth", "hippie", "liminal", "matanero",
            "mcbling", "memphis", "neon", "oldweb", "playful", "raygun", "silicon", "solarpunk", "spaceage", "structured",
            "webcore", "weirdcore", "y2k",
        ])
    }

    @Test("Design Settings offers the switch for such a theme, and saves it") @MainActor
    func designSettings() throws {
        let package = try DesignSettingsModelTests.package(designMD: nil)
        #expect(!DesignSettingsModel(package: package).offersPhotoColors)

        let cssURL = package.sourceURL.appendingPathComponent("src/styles/global.css")
        let before = try String(contentsOf: cssURL, encoding: .utf8)
        try FileManager.default.copyItem(
            at: Self.template.appendingPathComponent("looks/glass.css"),
            to: package.sourceURL.appendingPathComponent("src/styles/look.css"))
        // The blank site has no photo that the theme changes.
        #expect(!DesignSettingsModel(package: package).offersPhotoColors)
        let page = package.sourceURL.appendingPathComponent("src/pages/shop/index.astro")
        try FileManager.default.createDirectory(at: page.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"<section class="hero"><figure class="hero-image"><img src="/a.jpg" alt=""></figure></section>"#
            .write(to: page, atomically: true, encoding: .utf8)
        let model = DesignSettingsModel(package: package)
        #expect(model.offersPhotoColors)
        #expect(model.matchesPhotos)
        model.matchesPhotos = false
        #expect(model.hasChanges)
        model.save()
        guard case .success(let applied)? = model.saveResult else { Issue.record("not saved"); return }
        #expect(applied.writtenFiles.contains("src/styles/global.css"))
        let css = try String(contentsOf: cssURL, encoding: .utf8)
        #expect(css.hasSuffix(PhotoColorRules.block + "\n"))

        let again = DesignSettingsModel(package: package)
        #expect(!again.matchesPhotos)
        #expect(!again.hasChanges)
        #expect(again.offersPhotoColors)
        #expect(again.colors == model.colors)
        again.matchesPhotos = true
        again.save()
        #expect(try String(contentsOf: cssURL, encoding: .utf8).trimmingCharacters(in: .newlines)
            == before.trimmingCharacters(in: .newlines))
    }
}
