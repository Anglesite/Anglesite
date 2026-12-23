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

    @Test("a block someone cut down gets only its missing parts back")
    func repairsCutDownBlock() throws {
        let css = Self.olderCSS + "/* \(DesignSizeRules.marker) */\n:where(:root) {\n  --font-size-body: 1rem;\n}\n"
            + "body { font-size: var(--font-size-body, 1rem); }\n"
        #expect(DesignSizeRules.hasBlock(css))
        let result = try #require(DesignSizeRules.appending(to: css))
        #expect(result.hasPrefix(css))
        let added = String(result.dropFirst(css.count))
        #expect(added.contains("/* \(DesignSizeRules.marker)\n   Design Settings added back"))
        // What is still there isn't added again.
        #expect(!added.contains("--font-size-body"))
        #expect(!added.contains("body {"))
        #expect(added.contains("--content-width: 72rem;"))
        #expect(added.contains("main {\n  max-width: var(--content-width, 72rem);\n}"))
        #expect(added.contains(".embed-card {"))
        #expect(DesignSettingsModel.readsSizeTokens(result))
        #expect(DesignSizeRules.appending(to: result) == nil)
    }

    @Test("the owner's own text size and page width are the defaults, so the page doesn't change")
    func keepsOwnersValues() throws {
        let css = Self.olderCSS + """
        body { font-size: 18px; }
        main { max-width: 60rem !important; }
        .embed-card { box-shadow: 0 1px 2px #0002; }

        """
        let result = try #require(DesignSizeRules.appending(to: css))
        #expect(result.contains("  --font-size-body: 18px;\n"))
        #expect(result.contains("  --content-width: 60rem;\n"))
        #expect(result.contains("  --shadow-md: 0 1px 2px #0002;\n"))
        #expect(result.contains("body {\n  font-size: var(--font-size-body, 18px);\n}"))
        #expect(result.contains("main {\n  max-width: var(--content-width, 60rem);\n}"))
        #expect(result.contains(".embed-card {\n  box-shadow: var(--shadow-md, 0 1px 2px #0002);\n}"))
        // Nothing sets a line height but the older template's own html rule.
        #expect(result.contains("  --line-height-body: 1.6;\n"))
    }

    @Test("a body text size the owner set in @media is not overridden")
    func keepsSizeInMedia() throws {
        let css = Self.olderCSS + """
        body { font-size: 18px; }
        @media (max-width: 40rem) {
          body { font-size: 14px; }
        }

        """
        #expect(DesignSizeRules.heldBackTokens(in: css)["font-size-body"] == .conditional)
        let result = try #require(DesignSizeRules.appending(to: css))
        #expect(result.hasPrefix(css))
        let added = String(result.dropFirst(css.count))
        // No later top-level body rule beats the 14px on small screens.
        #expect(!added.contains("body {"))
        #expect(!added.contains("--font-size-body"))
        #expect(added.contains("   Left out: body font-size, which an @media"))
        // The other rules are still added.
        #expect(added.contains("main {\n  max-width: var(--content-width, 72rem);\n}"))
        #expect(added.contains(".embed-card {\n  box-shadow: var(--shadow-md, none);\n}"))
        // The note names no token, and a second press adds nothing.
        #expect(!added.contains("var(--font-size-body"))
        #expect(DesignSizeRules.appending(to: result) == nil)
    }

    @Test("a page width in @media nested in the main rule is not overridden")
    func keepsWidthInNestedMedia() throws {
        let css = Self.olderCSS + """
        main {
          @media (min-width: 90rem) {
            max-width: 80rem;
          }
          section { max-width: 10rem; }
        }

        """
        #expect(DesignSizeRules.heldBackTokens(in: css)["content-width"] == .conditional)
        let result = try #require(DesignSizeRules.appending(to: css))
        let added = String(result.dropFirst(css.count))
        #expect(!added.contains("main {"))
        #expect(!added.contains("--content-width"))
        #expect(added.contains("   Left out: main max-width"))
        #expect(added.contains("body {\n  font-size: var(--font-size-body, 1rem);\n}"))
        #expect(DesignSizeRules.appending(to: result) == nil)
    }

    @Test("a text size or line height set in an @layer or @supports rule is not overridden")
    func keepsSizeInLayer() throws {
        let css = Self.olderCSS + """
        @layer theme {
          body { font-size: 1.125rem; }
          @supports (display: grid) {
            html { font: 16px/1.5 Georgia, serif; }
          }
        }

        """
        let heldBack = DesignSizeRules.heldBackTokens(in: css)
        #expect(heldBack["font-size-body"] == .conditional)
        // The shorthand sets the line height too.
        #expect(heldBack["line-height-body"] == .conditional)
        #expect(heldBack["content-width"] == nil)
        let result = try #require(DesignSizeRules.appending(to: css))
        let added = String(result.dropFirst(css.count))
        #expect(!added.contains("body {"))
        #expect(!added.contains("html {"))
        #expect(!added.contains("--font-size-body"))
        #expect(!added.contains("--line-height-body"))
        #expect(added.contains("main {\n  max-width: var(--content-width, 72rem);\n}"))
        #expect(DesignSizeRules.appending(to: result) == nil)
    }

    @Test("a rule for other elements nested in main, or an @media for another selector, holds nothing back")
    func otherConditionalRulesHoldNothingBack() throws {
        let css = Self.olderCSS + """
        main { p { max-width: 30rem; } }
        @media (max-width: 40rem) {
          main p { font-size: 14px; }
          .card { max-width: 10rem; }
        }

        """
        #expect(DesignSizeRules.heldBackTokens(in: css).isEmpty)
        let result = try #require(DesignSizeRules.appending(to: css))
        #expect(result.contains("main {\n  max-width: var(--content-width, 72rem);\n}"))
        #expect(result.contains("body {\n  font-size: var(--font-size-body, 1rem);\n}"))
        #expect(!result.contains("Left out:"))
    }

    @Test("a font shorthand gives the text size and line height")
    func readsFontShorthand() throws {
        let css = Self.olderCSS + """
        body { font: 18px/1.7 Georgia, serif; }
        html { font: italic 600 15px "Iowan Old Style", serif; }

        """
        let result = try #require(DesignSizeRules.appending(to: css))
        let added = String(result.dropFirst(css.count))
        #expect(added.contains("  --font-size-body: 18px;\n"))
        #expect(added.contains("body {\n  font-size: var(--font-size-body, 18px);\n}"))
        // A shorthand with no line height resets it to normal, and the html rule keeps that.
        #expect(added.contains("  --line-height-body: normal;\n"))
        #expect(added.contains("html {\n  line-height: var(--line-height-body, normal);\n}"))
        #expect(!added.contains("Left out:"))
    }

    @Test("whichever of font and font-size comes last sets the text size")
    func fontShorthandCascadeOrder() throws {
        let longhandLast = Self.olderCSS + "body { font: 18px Georgia; font-size: 20px; }\n"
        #expect(DesignSizeRules.currentValues(in: longhandLast)["font-size-body"] == "20px")
        let shorthandLast = Self.olderCSS + "body { font-size: 20px; font: 18px/1.5 Georgia; }\n"
        #expect(DesignSizeRules.currentValues(in: shorthandLast)["font-size-body"] == "18px")
        let laterRule = Self.olderCSS + "body { font: 18px Georgia; }\nbody { font-size: 1.25rem; }\n"
        #expect(DesignSizeRules.currentValues(in: laterRule)["font-size-body"] == "1.25rem")
        // A readable value after an unreadable shorthand is used.
        let readableLast = Self.olderCSS + "body { font: inherit; }\nbody { font-size: 17px; }\n"
        #expect(DesignSizeRules.heldBackTokens(in: readableLast)["font-size-body"] == nil)
        #expect(DesignSizeRules.currentValues(in: readableLast)["font-size-body"] == "17px")
    }

    @Test("a font shorthand that can't be read leaves its rule out",
          arguments: ["inherit", "menu", "var(--font-shorthand)", "16px/var(--leading) Georgia", "18px"])
    func unreadableFontShorthand(font: String) throws {
        let css = Self.olderCSS + "body { font-size: 18px; }\nbody { font: \(font); }\nhtml { font: \(font); }\n"
        let heldBack = DesignSizeRules.heldBackTokens(in: css)
        #expect(heldBack["font-size-body"] == .unreadableShorthand, "\(font)")
        #expect(heldBack["line-height-body"] == .unreadableShorthand, "\(font)")
        let result = try #require(DesignSizeRules.appending(to: css))
        let added = String(result.dropFirst(css.count))
        #expect(!added.contains("body {"))
        #expect(!added.contains("html {"))
        #expect(!added.contains("--font-size-body"))
        #expect(added.contains("   Left out: body font-size, which this file sets with a font shorthand"))
        #expect(added.contains("main {\n  max-width: var(--content-width, 72rem);\n}"))
        #expect(DesignSizeRules.appending(to: result) == nil)
    }

    @Test("fontShorthand reads the size and line height of a valid shorthand only")
    func fontShorthandParsing() {
        let cases: [(String, String?, String?)] = [
            ("18px/1.7 Georgia, serif", "18px", "1.7"),
            ("italic small-caps bold 1.125rem / 150% 'Times New Roman', serif", "1.125rem", "150%"),
            ("oblique 10deg 600 clamp(1rem, 2vw, 1.25rem)/normal system-ui", "clamp(1rem, 2vw, 1.25rem)", "normal"),
            ("large serif", "large", "normal"),
            ("inherit", nil, nil),
            ("caption", nil, nil),
            ("bold Georgia", nil, nil),
            ("18px", nil, nil),
            ("18px/ Georgia", nil, nil),
            ("var(--font)", nil, nil),
        ]
        for (value, size, lineHeight) in cases {
            let font = DesignSizeRules.fontShorthand(value)
            #expect(font?.size == size, "\(value)")
            #expect(font?.lineHeight == lineHeight, "\(value)")
        }
    }

    @Test("the owner's own line height is the default, from the last html rule that sets it")
    func keepsOwnersLineHeight() throws {
        let css = Self.olderCSS + "html { line-height: 1.8; }\n"
        let result = try #require(DesignSizeRules.appending(to: css))
        let added = String(result.dropFirst(css.count))
        #expect(added.contains("  --line-height-body: 1.8;\n"))
        #expect(added.contains("html {\n  line-height: var(--line-height-body, 1.8);\n}"))
    }

    @Test("a rule that already reads the token gives its fallback as the default")
    func defaultFromOwnFallback() throws {
        let css = Self.olderCSS + "main { max-width: var(--content-width, 50rem); }\n"
        let result = try #require(DesignSizeRules.appending(to: css))
        let added = String(result.dropFirst(css.count))
        #expect(added.contains("  --content-width: 50rem;\n"))
        #expect(!added.contains("main {"))
    }

    @Test("blockVars reads the block's defaults, and resolved follows a plain var()")
    func blockVarsAndResolved() throws {
        let css = Self.olderCSS.replacingOccurrences(
            of: "  --radius-lg: 1rem;\n", with: "  --radius-lg: 1rem;\n  --measure: 48rem;\n")
            + ":where(:root) {\n  --content-width: var(--measure);\n  --shadow-md: none;\n}\n"
        #expect(DesignSizeRules.blockVars(in: css) == ["content-width": "var(--measure)", "shadow-md": "none"])
        #expect(DesignApplyService.rootVars(in: css)["content-width"] == nil)
        #expect(DesignSizeRules.resolved("var(--content-width)", in: css) == "48rem")
        #expect(DesignSizeRules.resolved("var(--content-width, 72rem)", in: css) == "48rem")
        #expect(DesignSizeRules.resolved("var(--unknown, 30rem)", in: css) == "30rem")
        #expect(DesignSizeRules.resolved("var(--unknown)", in: css) == "var(--unknown)")
        #expect(DesignSizeRules.resolved("calc(var(--measure) * 2)", in: css) == "calc(var(--measure) * 2)")
    }

    // MARK: - Theme packs from before #2555

    /// The theme packs whose stylesheets, as they were before this change, are in
    /// `Fixtures/OlderPacks/`, with the page width choice each should show once the block is in.
    static let olderPacks: [String: DesignSettingsModel.PageWidth] = [
        "astropaper": .narrow, "astroplate": .custom, "astrowind": .standard, "cactus": .narrow, "starfolio": .custom,
    ]

    /// A pack's `global.css` from before the size tokens (`git show` of main before #2611).
    static func olderPack(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "css", subdirectory: "Fixtures/OlderPacks"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// What `property` comes to on `selector`, as far as the block can change it: the last
    /// top-level rule for it that sets the property, with plain `var()`s followed.
    static func effective(_ selector: String, _ property: String, in css: String) -> String? {
        var value: String?
        for rule in DesignSizeRules.topLevelRules(in: css) where rule.selectors.contains(selector) {
            if let declared = rule.declarations.last(where: { $0.property == property }) { value = declared.value }
        }
        return value.map { DesignSizeRules.resolved($0, in: css) }
    }

    @Test("an older site made from a theme pack keeps its width, line height, text size and shadows",
          arguments: ["astropaper", "astroplate", "astrowind", "cactus", "starfolio"])
    func olderPackKeepsLook(pack: String) throws {
        let css = try Self.olderPack(pack)
        #expect(!DesignSettingsModel.readsSizeTokens(css), "\(pack)'s older stylesheet reads no size tokens")
        let result = try #require(DesignSizeRules.appending(to: css))
        #expect(result.hasPrefix(css))
        for rule in DesignSizeRules.rules {
            // No rule at all is the browser's own: text at 1rem, no shadow.
            let before = Self.effective(rule.selector, rule.property, in: css) ?? rule.fallback
            let after = Self.effective(rule.selector, rule.property, in: result)
            #expect(after == before, "\(pack): \(rule.selector) \(rule.property) was \(before), is \(after ?? "unset")")
        }
    }

    @Test("turning the sizes on for an older pack site shows its own width and changes nothing",
          arguments: ["astropaper", "astroplate", "astrowind", "cactus", "starfolio"]) @MainActor
    func olderPackPickers(pack: String) throws {
        let package = try DesignSettingsModelTests.package(designMD: nil, css: try Self.olderPack(pack))
        let model = DesignSettingsModel(package: package)
        model.turnOnSizes()
        #expect(model.offersSizes)
        #expect(model.pageWidth == Self.olderPacks[pack], "\(pack)")
        #expect(model.offersCustomPageWidth == (Self.olderPacks[pack] == .custom))
        #expect(model.textSize == .standard)
        #expect(model.shadows == .flat)
        #expect(!model.hasChanges, "\(pack)")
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

    @Test("a save after turning the sizes on writes the block's values back to DESIGN.md") @MainActor
    func saveSyncsBlockValues() throws {
        let design = """
        ---
        name: Bakery
        layout:
          content-width: 60rem
        ---
        """
        let package = try DesignSettingsModelTests.package(designMD: design, css: Self.olderCSS)
        let model = DesignSettingsModel(package: package)
        model.turnOnSizes()
        #expect(model.pageWidth == .standard)
        model.name = "Corner Bakery"
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        let written = try String(
            contentsOf: package.sourceURL.appendingPathComponent(DesignApplyService.designContextRelativePath), encoding: .utf8)
        #expect(written.contains("content-width: 72rem"))
        #expect(!written.contains("60rem"))
        #expect(written == model.designMarkdown)
    }

    @Test("a size the site sets in @media is held back, and the pane hides just that choice") @MainActor
    func heldBackSizeHidden() throws {
        let css = Self.olderCSS + """

        @media (max-width: 40rem) {
          body { font-size: 14px; }
        }

        """
        let package = try DesignSettingsModelTests.package(designMD: nil, css: css)
        let model = DesignSettingsModel(package: package)
        #expect(!model.offersSizes)
        model.turnOnSizes()
        #expect(model.sizesFailure == nil)
        #expect(model.offersSizes)
        #expect(model.heldBackSizeTokens == ["font-size-body"])
        model.textSize = .large
        model.pageWidth = .wide
        model.save()
        let written = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(DesignApplyService.rootVars(in: written)["font-size-body"] == nil)
        #expect(DesignApplyService.rootVars(in: written)["content-width"] == "90rem")
        let reopened = DesignSettingsModel(package: package)
        #expect(reopened.offersSizes)
        #expect(reopened.heldBackSizeTokens == ["font-size-body"])
    }

    @Test("a block someone cut down is mended, not reported") @MainActor
    func incompleteBlock() throws {
        let css = Self.olderCSS + "/* \(DesignSizeRules.marker) */\n"
        let package = try DesignSettingsModelTests.package(designMD: nil, css: css)
        let model = DesignSettingsModel(package: package)
        model.turnOnSizes()
        #expect(model.offersSizes)
        #expect(model.sizesFailure == nil)
        let after = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(after.hasPrefix(css))
        #expect(DesignSettingsModel.readsSizeTokens(after))
    }

    @Test("after turning them on, the pickers show what the site uses, not DESIGN.md's sizes") @MainActor
    func pickersFollowTheFile() throws {
        let designMD = """
        ---
        name: Bakery
        typography:
          body-md:
            fontSize: 1.125rem
        layout:
          maxWidth: 90rem
        ---

        # Bakery

        """
        let package = try DesignSettingsModelTests.package(designMD: designMD, css: Self.olderCSS)
        let model = DesignSettingsModel(package: package)
        // global.css has no size tokens, so DESIGN.md fills them while the fields are hidden.
        #expect(model.textSize == .large)
        #expect(model.pageWidth == .wide)
        model.colors[0].value = "#14532d"

        model.turnOnSizes()
        // The block wrote the sizes the page used: 1rem text, a 72rem page.
        #expect(model.textSize == .standard)
        #expect(model.pageWidth == .standard)
        #expect(!model.offersCustomTextSize)
        #expect(!model.offersCustomPageWidth)
        #expect(model.changedVars["font-size-body"] == nil)
        #expect(model.changedVars["content-width"] == nil)
        // The colour typed before the press is kept.
        #expect(model.colors[0].value == "#14532d")
        #expect(model.changedVars["color-primary"] == "#14532d")

        // Picking the size DESIGN.md had now counts as a change, and saving writes it.
        model.textSize = .large
        #expect(model.changedVars["font-size-body"] == "1.125rem")
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(DesignApplyService.rootVars(in: css)["font-size-body"] == "1.125rem")
        #expect(DesignSettingsModel(package: package).textSize == .large)
    }
}
