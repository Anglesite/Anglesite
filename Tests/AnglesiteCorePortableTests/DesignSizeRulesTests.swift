// The size tokens for theme packs and for sites made before the template read them (#2555):
// the block Design Settings appends to an older site's global.css, and the packs' own
// stylesheets. Portable target, so these run on the Linux CI leg too.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("Design size rules (#2555)")
struct DesignSizeRulesTests {
    /// The repository root.
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The parts of the template's `global.css` from before #2573 that the block reads past.
    static let olderCSS = DesignSettingsModelTests.css + """

    html {
      font-family: var(--font-body);
      line-height: 1.6;
    }

    main {
      flex: 1;
      max-width: 72rem;
    }

    .skip-link:focus {
      transform: none;
    }

    .embed-card {
      border-radius: var(--radius-md);
    }

    """

    /// Each theme pack's `global.css`, by pack name.
    static func packStylesheets() throws -> [(name: String, css: String)] {
        let packs = repoRoot.appendingPathComponent("Resources/Template/packs", isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: packs.path).sorted()
        return try names.compactMap { name in
            let url = packs.appendingPathComponent(name).appendingPathComponent("src/styles/global.css")
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (name, try String(contentsOf: url, encoding: .utf8))
        }
    }

    /// Every `var(--<token>, <fallback>)` fallback in `css`.
    static func fallbacks(of token: String, in css: String) -> [String] {
        let pattern = #"var\(--\#(NSRegularExpression.escapedPattern(for: token)),\s*([^)]+)\)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: css, range: NSRange(css.startIndex..., in: css)).compactMap { match in
            Range(match.range(at: 1), in: css).map { css[$0].trimmingCharacters(in: .whitespaces) }
        }
    }

    // MARK: - The appended block

    @Test("an older stylesheet gets the block once, at the end, with the template's defaults")
    func appendsOnce() throws {
        let css = Self.olderCSS
        #expect(!DesignSettingsModel.readsSizeTokens(css))
        let result = try #require(DesignSizeRules.appending(to: css))
        // No existing line changes: the old text is the start of the new.
        #expect(result.hasPrefix(css))
        #expect(result.contains("/* \(DesignSizeRules.marker)"))
        #expect(result.hasSuffix("/* End of Anglesite: text size, shadows and page width. */\n"))
        #expect(DesignSettingsModel.readsSizeTokens(result))
        #expect(result.contains(":where(:root) {\n  --font-size-body: 1rem;\n  --line-height-body: 1.6;"))
        #expect(result.contains("main {\n  max-width: var(--content-width, 72rem);\n}"))
        #expect(result.contains(".embed-card {\n  box-shadow: var(--shadow-md, none);\n}"))
        #expect(result.contains("html {\n  line-height: var(--line-height-body, 1.6);\n}"))
        // Heading sizes would override an owner's own `h1 { font-size: … }`, so they're left out.
        #expect(!result.contains("font-size-h1"))
        // The file's own :root is what the pane reads and writes; the block doesn't change it.
        #expect(DesignApplyService.rootVars(in: result) == DesignApplyService.rootVars(in: css))
        // A second press adds nothing.
        #expect(DesignSizeRules.appending(to: result) == nil)
    }

    @Test("tokens the site already declares are kept and not declared again")
    func keepsDeclaredTokens() throws {
        let css = Self.olderCSS.replacingOccurrences(
            of: "  --radius-lg: 1rem;\n",
            with: "  --radius-lg: 1rem;\n  --font-size-body: 1.125rem;\n  --content-width: 60rem;\n")
        let result = try #require(DesignSizeRules.appending(to: css))
        let block = String(result.dropFirst(css.count))
        #expect(!block.contains("--font-size-body:"))
        #expect(!block.contains("--content-width:"))
        #expect(block.contains("--shadow-md: none;"))
        #expect(DesignApplyService.rootVars(in: result)["font-size-body"] == "1.125rem")
        #expect(DesignApplyService.rootVars(in: result)["content-width"] == "60rem")
    }

    @Test("a site that declares every token gets the rules alone")
    func noTokenRuleWhenAllDeclared() throws {
        let declarations = DesignSizeRules.tokens.map { "  --\($0.name): \($0.value);\n" }.joined()
        let css = Self.olderCSS.replacingOccurrences(
            of: "  --radius-lg: 1rem;\n", with: "  --radius-lg: 1rem;\n" + declarations)
        let result = try #require(DesignSizeRules.appending(to: css))
        #expect(!result.contains(":where(:root)"))
        #expect(result.contains("body {\n  font-size: var(--font-size-body, 1rem);\n}"))
    }

    @Test("a rule whose token the site already reads is not added again")
    func skipsRulesAlreadyRead() throws {
        let css = Self.olderCSS + ".embed-card { box-shadow: var(--shadow-md, none); }\n"
        let result = try #require(DesignSizeRules.appending(to: css))
        let block = String(result.dropFirst(css.count))
        #expect(!block.contains(".embed-card"))
        #expect(block.contains(".skip-link:focus"))
    }

    @Test("a stylesheet that already has the marker gets no second block")
    func noDuplicateBlock() {
        let css = Self.olderCSS + "/* \(DesignSizeRules.marker) */\nbody { font-size: var(--font-size-body, 1rem); }\n"
        #expect(DesignSizeRules.hasBlock(css))
        #expect(DesignSizeRules.appending(to: css) == nil)
    }

    @Test("a file with Windows line endings keeps them, and one without a final newline gets one")
    func crlf() throws {
        let css = Self.olderCSS.replacingOccurrences(of: "\n", with: "\r\n")
        let result = try #require(DesignSizeRules.appending(to: css))
        let bytes = Array(result.utf8)
        for (index, byte) in bytes.enumerated() where byte == UInt8(ascii: "\n") {
            #expect(index > 0 && bytes[index - 1] == UInt8(ascii: "\r"), "line feed at \(index) has no carriage return")
        }
        #expect(DesignSettingsModel.readsSizeTokens(result))

        let unterminated = "main { max-width: 72rem; }"
        let appended = try #require(DesignSizeRules.appending(to: unterminated))
        #expect(appended.hasPrefix(unterminated + "\n\n/* "))
    }

    // MARK: - The template and the theme packs

    @Test("the template and every theme pack declare the size tokens and read them")
    func packsReadTokens() throws {
        let template = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Resources/Template/src/styles/global.css"), encoding: .utf8)
        let packs = try Self.packStylesheets()
        #expect(packs.count >= 5)
        for (name, css) in [("template", template)] + packs {
            let vars = DesignApplyService.rootVars(in: css)
            for slot in DesignDocumentTokenMapping.sizeSlots {
                let declared = vars[slot.cssVar]
                #expect(declared != nil, "\(name) declares --\(slot.cssVar)")
                #expect(css.contains("var(--\(slot.cssVar)"), "\(name) reads --\(slot.cssVar)")
                // Each fallback is the declared default, so a site whose :root lacks the token
                // looks the same.
                for fallback in Self.fallbacks(of: slot.cssVar, in: css) {
                    #expect(fallback == declared, "\(name): --\(slot.cssVar) falls back to \(fallback), declares \(declared ?? "nothing")")
                }
            }
            #expect(DesignSettingsModel.readsSizeTokens(css), "\(name) shows the size fields")
            #expect(DesignSizeRules.appending(to: css) == nil, "\(name) needs no block")
        }
    }

    @Test("each pack's defaults are its own look")
    func packDefaults() throws {
        let stylesheets = try Self.packStylesheets()
        let packs = Dictionary(uniqueKeysWithValues: stylesheets.map { ($0.name, DesignApplyService.rootVars(in: $0.css)) })
        #expect(packs["astrowind"]?["content-width"] == "72rem")
        #expect(packs["astroplate"]?["content-width"] == "68rem")
        #expect(packs["astropaper"]?["content-width"] == "48rem")
        #expect(packs["astropaper"]?["line-height-body"] == "1.75")
        #expect(packs["cactus"]?["content-width"] == "48rem")
        #expect(packs["cactus"]?["line-height-body"] == "1.75")
        #expect(packs["starfolio"]?["content-width"] == "44rem")
        #expect(packs["starfolio"]?["font-size-h2"] == "1.25rem")
        for (name, vars) in packs {
            #expect(vars["shadow-md"] == "none", "\(name) stays flat")
        }
    }

    // MARK: - Design Settings

    @Test("turning the sizes on shows the fields and changes nothing else") @MainActor
    func turnOn() throws {
        let package = try DesignSettingsModelTests.package(designMD: nil, css: Self.olderCSS)
        let cssURL = package.sourceURL.appendingPathComponent("src/styles/global.css")
        let model = DesignSettingsModel(package: package)
        #expect(!model.offersSizes)
        model.turnOnSizes()
        #expect(model.offersSizes)
        #expect(model.sizesFailure == nil)
        #expect(model.textSize == .standard)
        #expect(!model.hasChanges)
        let css = try String(contentsOf: cssURL, encoding: .utf8)
        #expect(css.hasPrefix(Self.olderCSS))

        // Pressing it again, or in a pane opened later, adds no second block.
        model.turnOnSizes()
        #expect(model.sizesFailure == nil)
        let again = try String(contentsOf: cssURL, encoding: .utf8)
        #expect(again.components(separatedBy: DesignSizeRules.marker).count == 2)
        #expect(DesignSettingsModel(package: package).offersSizes)
    }

    @Test("a size picked after turning them on goes in the file's own :root, which wins") @MainActor
    func pickAfterTurnOn() throws {
        let package = try DesignSettingsModelTests.package(designMD: nil, css: Self.olderCSS)
        let model = DesignSettingsModel(package: package)
        model.turnOnSizes()
        model.textSize = .large
        model.pageWidth = .wide
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(DesignApplyService.rootVars(in: css)["font-size-body"] == "1.125rem")
        #expect(DesignApplyService.rootVars(in: css)["content-width"] == "90rem")
        // The block's defaults stay, under :where(), which has no specificity, so the top-level
        // :root above wins though it comes first.
        #expect(css.contains(":where(:root) {\n  --font-size-body: 1rem;"))
        let reopened = DesignSettingsModel(package: package)
        #expect(reopened.textSize == .large)
        #expect(reopened.pageWidth == .wide)
    }

    @Test("a block someone cut down is reported, not added again") @MainActor
    func incompleteBlock() throws {
        let css = Self.olderCSS + "/* \(DesignSizeRules.marker) */\n"
        let package = try DesignSettingsModelTests.package(designMD: nil, css: css)
        let model = DesignSettingsModel(package: package)
        model.turnOnSizes()
        #expect(!model.offersSizes)
        #expect(model.sizesFailure == .blockIncomplete)
        let after = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(after == css)
    }
}
