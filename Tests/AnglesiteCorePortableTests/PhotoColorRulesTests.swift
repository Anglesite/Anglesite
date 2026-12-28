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
        #expect(treated.sorted() == ["formal", "friendly", "glass", "memphis", "neon", "playful", "structured"])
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
        #expect(again.colors == model.colors)
        again.matchesPhotos = true
        again.save()
        #expect(try String(contentsOf: cssURL, encoding: .utf8).trimmingCharacters(in: .newlines)
            == before.trimmingCharacters(in: .newlines))
    }
}
