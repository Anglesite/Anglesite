import Foundation
import Testing
@testable import AnglesiteCore

/// #2556: the platform-neutral parts of branded QR codes — the module grid, the brand style, the
/// scan rules, the layout, the SVG, the target URL and the saved list. The Core Image encoder and
/// the Vision scan check are Apple-only and tested in `AnglesiteCoreTests`.
@Suite("Branded QR codes")
struct BrandedQRCodeTests {
    /// A 21×21 grid with the three finder patterns and one dark data module at (10, 10), plus any
    /// extra dark modules given.
    static func syntheticMatrix(size: Int = 21, extraDark: Set<[Int]> = [[10, 10]]) -> QRCodeMatrix {
        var rows = Array(repeating: Array(repeating: false, count: size), count: size)
        for origin in [(0, 0), (size - 7, 0), (0, size - 7)] {
            for dy in 0..<7 {
                for dx in 0..<7 {
                    let ring = min(dx, dy, 6 - dx, 6 - dy)
                    rows[origin.1 + dy][origin.0 + dx] = ring != 1
                }
            }
        }
        for point in extraDark { rows[point[1]][point[0]] = true }
        return QRCodeMatrix(rows: rows)!
    }

    // MARK: - Matrix

    @Test("a square grid with finders in three corners has standard orientation")
    func standardOrientation() {
        let matrix = Self.syntheticMatrix()
        #expect(matrix.size == 21)
        #expect(matrix.hasStandardOrientation)
        #expect(matrix.isFinderModule(x: 0, y: 0))
        #expect(matrix.isFinderModule(x: 20, y: 6))
        #expect(!matrix.isFinderModule(x: 20, y: 20))
        #expect(matrix[10, 10])
        #expect(!matrix[-1, 0])
    }

    @Test("an upside-down grid fails the orientation check until it is flipped back")
    func flippedOrientation() {
        let flipped = Self.syntheticMatrix().flippedVertically()
        #expect(!flipped.hasStandardOrientation)
        #expect(flipped.flippedVertically().hasStandardOrientation)
    }

    @Test("trimming removes Core Image's light border and keeps the symbol")
    func trimsLightBorder() {
        let symbol = Self.syntheticMatrix()
        let border = 2
        let side = symbol.size + 2 * border
        let rows = (0..<side).map { y in
            (0..<side).map { x in symbol[x - border, y - border] }
        }
        #expect(QRCodeMatrix.trimmingLightBorder(rows) == symbol)
    }

    @Test("a blank bitmap and a non-square grid give no matrix")
    func rejectsBadInput() {
        #expect(QRCodeMatrix.trimmingLightBorder([[false, false], [false, false]]) == nil)
        #expect(QRCodeMatrix(rows: [[true, false]]) == nil)
        #expect(QRCodeMatrix(rows: []) == nil)
    }

    // MARK: - Brand tokens and style

    @Test("tokens come from the template's custom property names, first declaration winning")
    func tokensFromGlobalCSS() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrandedQRCodeTests-\(UUID().uuidString)", isDirectory: true)
        let styles = dir.appendingPathComponent("src/styles", isDirectory: true)
        try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try """
        :root { --color-primary: #1d4ed8; --color-text: #111827; --color-background: #fafafa;
          --radius-md: 0.5rem; --font-heading: 'Inter', system-ui, sans-serif; }
        @media (prefers-color-scheme: dark) { :root { --color-primary: #93c5fd; } }
        """.write(to: styles.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)

        let tokens = GlobalCSSBrandTokenSource(sourceDirectory: dir).brandTokens()
        #expect(tokens == QRBrandTokens(primary: "#1d4ed8", text: "#111827", background: "#fafafa",
                                        radius: "0.5rem", headingFont: "'Inter', system-ui, sans-serif"))
    }

    @Test("a dark brand color on a light background is used as is, with rounded modules")
    func usesBrandColor() {
        let style = QRBrandStyleResolver.style(
            for: QRBrandTokens(primary: "#1D4ED8", text: "#111827", background: "#fafafa", radius: "0.5rem"),
            hasLogo: true)
        #expect(style.foreground == "#1d4ed8")
        #expect(style.background == "#fafafa")
        #expect(style.moduleShape == .rounded)
        #expect(style.roundedFinders)
        #expect(style.showsLogo)
        #expect(style.errorCorrection == .high)
        #expect(QRCodeLint.problems(for: style).isEmpty)
    }

    @Test("a light brand color falls back to the text color, then to black")
    func fallsBackFromLightBrand() {
        let text = QRBrandStyleResolver.style(
            for: QRBrandTokens(primary: "#fde68a", text: "#1f2937", background: "#ffffff"), hasLogo: false)
        #expect(text.foreground == "#1f2937")

        let black = QRBrandStyleResolver.style(
            for: QRBrandTokens(primary: "oklch(70% 0.1 200)", text: "#eeeeee", background: "#ffffff"), hasLogo: false)
        #expect(black.foreground == "#000000")
    }

    @Test("a dark site background is replaced with white, so the code is never inverted")
    func darkBackgroundBecomesWhite() {
        let style = QRBrandStyleResolver.style(
            for: QRBrandTokens(primary: "#2563eb", text: "#f9fafb", background: "#0b1120"), hasLogo: false)
        #expect(style.background == "#ffffff")
        #expect(style.foreground == "#2563eb")
        #expect(QRCodeLint.problems(for: style).isEmpty)
    }

    @Test("radius tokens: zero and missing give squares, any positive length gives rounding")
    func radiusTokens() {
        #expect(!QRBrandStyleResolver.radiusIsAboveZero(nil))
        #expect(!QRBrandStyleResolver.radiusIsAboveZero("0"))
        #expect(!QRBrandStyleResolver.radiusIsAboveZero("0px"))
        #expect(QRBrandStyleResolver.radiusIsAboveZero(" 4px"))
        #expect(QRBrandStyleResolver.radiusIsAboveZero(".25rem"))
    }

    @Test("error correction: H with a logo, Q for shaped modules, M for plain squares")
    func errorCorrectionLevels() {
        #expect(QRCodeStyle().errorCorrection == .medium)
        #expect(QRCodeStyle(moduleShape: .dots).errorCorrection == .quartile)
        #expect(QRCodeStyle(showsLogo: true).errorCorrection == .high)
    }

    // MARK: - Lint

    @Test("lint flags inverted colors, low contrast, a thin quiet zone and a large logo")
    func lintProblems() {
        #expect(QRCodeLint.problems(for: QRCodeStyle(foreground: "#ffffff", background: "#000000"))
                == [.invertedColors])
        let low = QRCodeLint.problems(for: QRCodeStyle(foreground: "#999999", background: "#ffffff"))
        guard case let .lowContrast(ratio)? = low.first else {
            Issue.record("expected lowContrast, got \(low)")
            return
        }
        #expect(ratio < 4.5)
        #expect(QRCodeLint.problems(for: QRCodeStyle(quietZone: 2)) == [.quietZoneTooSmall(modules: 2)])
        #expect(QRCodeLint.problems(for: QRCodeStyle(showsLogo: true, logoSideFraction: 0.5))
                == [.logoTooLarge(sideFraction: 0.5)])
        // The lint limit is the layout's cap, so a logo at the cap is not flagged.
        #expect(QRCodeLint.problems(for: QRCodeStyle(showsLogo: true,
                                                     logoSideFraction: QRCodeStyle.maximumLogoSideFraction)).isEmpty)
        #expect(QRCodeLint.problems(for: QRCodeStyle(foreground: "red"))
                == [.unreadableColor("red")])
    }

    // MARK: - Layout

    @Test("a plain code is the symbol plus a 4-module quiet zone, with three finder shapes")
    func plainLayout() {
        let layout = QRCodeLayout.make(matrix: Self.syntheticMatrix(), style: QRCodeStyle(), hasLogoImage: false)
        #expect(layout.width == 29)
        #expect(layout.height == 29)
        #expect(layout.logoRect == nil)
        #expect(layout.callToAction == nil)
        // Background, one data module, three finders of three rects each.
        #expect(layout.shapes.count == 1 + 1 + 9)
        #expect(layout.shapes.contains(.rect(x: 14, y: 14, width: 1, height: 1, cornerRadius: 0, paint: .foreground)))
    }

    @Test("a logo leaves out the modules under it and stays clear of the finders")
    func logoHole() {
        let matrix = Self.syntheticMatrix(size: 33, extraDark: [[16, 16], [12, 3]])
        let style = QRCodeStyle(showsLogo: true)
        let layout = QRCodeLayout.make(matrix: matrix, style: style, hasLogoImage: true)
        // 33 × 0.25 rounds up to 9 (odd, like the symbol): modules 12…20 are left out.
        #expect(layout.logoRect == QRCodeLayout.Rect(x: 16.5, y: 16.5, width: 8, height: 8))
        let dataModules = layout.shapes.filter {
            if case let .rect(_, _, width, _, _, paint) = $0 { return width == 1 && paint == .foreground }
            return false
        }
        // (16, 16) is under the logo; only (12, 3) is drawn.
        #expect(dataModules == [.rect(x: 16, y: 7, width: 1, height: 1, cornerRadius: 0, paint: .foreground)])
    }

    @Test("the logo area never covers finders, separators, timing, format or version modules (versions 1 to 40)")
    func logoHoleMargins() {
        for version in 1...40 {
            let size = 17 + 4 * version
            for fraction in [0.1, QRCodeStyle.defaultLogoSideFraction, QRCodeStyle.maximumLogoSideFraction, 0.9] {
                guard let hole = QRCodeLayout.logoHole(symbolSize: size, sideFraction: fraction) else { continue }
                #expect(hole.lowerBound >= QRCodeLayout.reservedEdgeModules, "version \(version)")
                #expect(hole.upperBound <= size - QRCodeLayout.reservedEdgeModules, "version \(version)")
                // Centered: equal margins on both sides.
                #expect(hole.lowerBound == size - hole.upperBound, "version \(version)")
                // Never larger than the cap the lint uses (plus the one module that centering adds).
                let cap: Double = (Double(size) * QRCodeStyle.maximumLogoSideFraction).rounded(.up) + 1
                #expect(Double(hole.count) <= cap)
            }
        }
        // From version 2 up, a default logo always gets an area.
        #expect(QRCodeLayout.logoHole(symbolSize: 25, sideFraction: QRCodeStyle.defaultLogoSideFraction) != nil)
    }

    @Test("alignment pattern positions match the ISO/IEC 18004 table")
    func alignmentPositions() {
        #expect(QRCodeMatrix.alignmentCenters(version: 1).isEmpty)
        #expect(QRCodeMatrix.alignmentCenters(version: 2).map { [$0.x, $0.y] } == [[18, 18]])
        let v7 = QRCodeMatrix.alignmentCenters(version: 7).map { [$0.x, $0.y] }
        #expect(v7 == [[22, 6], [6, 22], [22, 22], [38, 22], [22, 38], [38, 38]])
        let table: [Int: [Int]] = [14: [6, 26, 46, 66], 32: [6, 34, 60, 86, 112, 138], 40: [6, 30, 58, 86, 114, 142, 170]]
        for (version, positions) in table {
            let centers = QRCodeMatrix.alignmentCenters(version: version)
            #expect(centers.count == positions.count * positions.count - 3)
            #expect(Set(centers.map(\.x)) == Set(positions))
        }
    }

    @Test("alignment patterns are whole shapes, and one inside the logo area is drawn over the logo")
    func alignmentOverlay() throws {
        var extra: Set<[Int]> = []
        for center in QRCodeMatrix.alignmentCenters(version: 7) {
            for dy in -2...2 {
                for dx in -2...2 where max(abs(dx), abs(dy)) != 1 {
                    extra.insert([center.x + dx, center.y + dy])
                }
            }
        }
        let matrix = Self.syntheticMatrix(size: 45, extraDark: extra)
        #expect(matrix.version == 7)
        #expect(matrix.alignmentCenters.count == 6)

        let layout = QRCodeLayout.make(matrix: matrix, style: QRCodeStyle(showsLogo: true), hasLogoImage: true)
        let hole = try #require(QRCodeLayout.logoHole(symbolSize: 45, sideFraction: QRCodeStyle.defaultLogoSideFraction))
        #expect(hole.contains(22))
        // The center pattern (22, 22) goes on top of the logo, as three whole rects. Coordinates
        // include the 4-module quiet zone.
        let centerPattern: [QRCodeLayout.Shape] = [
            .rect(x: 24, y: 24, width: 5, height: 5, cornerRadius: 0, paint: .foreground),
            .rect(x: 25, y: 25, width: 3, height: 3, cornerRadius: 0, paint: .background),
            .rect(x: 26, y: 26, width: 1, height: 1, cornerRadius: 0, paint: .foreground),
        ]
        #expect(layout.overlayShapes == centerPattern)
        // The pattern at (6, 22) is outside the logo: drawn before it, as a whole 5×5 shape...
        let sidePattern = QRCodeLayout.Shape.rect(x: 8, y: 24, width: 5, height: 5, cornerRadius: 0, paint: .foreground)
        #expect(layout.shapes.contains(sidePattern))
        // ...so none of its modules is drawn as a single square.
        let sideModule = QRCodeLayout.Shape.rect(x: 8, y: 24, width: 1, height: 1, cornerRadius: 0, paint: .foreground)
        #expect(!layout.shapes.contains(sideModule))
    }

    @Test("a logo style with no logo image leaves no hole")
    func noImageNoHole() {
        let layout = QRCodeLayout.make(matrix: Self.syntheticMatrix(), style: QRCodeStyle(showsLogo: true),
                                       hasLogoImage: false)
        #expect(layout.logoRect == nil)
        #expect(layout.shapes.contains(.rect(x: 14, y: 14, width: 1, height: 1, cornerRadius: 0, paint: .foreground)))
    }

    @Test("a call to action adds a frame outside the quiet zone and a text band under the code")
    func framedLayout() throws {
        let style = QRCodeStyle(callToAction: "  Scan for the menu ")
        let layout = QRCodeLayout.make(matrix: Self.syntheticMatrix(), style: style, hasLogoImage: false)
        #expect(layout.width == 31)
        #expect(layout.height == 29 + 1 + QRCodeLayout.callToActionBand)
        #expect(layout.shapes.first == .rect(x: 0, y: 0, width: 31, height: 35, cornerRadius: 0, paint: .foreground))
        #expect(layout.shapes.dropFirst().first == .rect(x: 1, y: 1, width: 29, height: 29, cornerRadius: 0, paint: .background))
        let line = try #require(layout.callToAction)
        #expect(line.text == "Scan for the menu")
        #expect(line.centerX == 15.5)
        #expect(line.baselineY > 30 && line.baselineY < 35)
    }

    @Test("dots and rounded modules use circles and rounded squares")
    func moduleShapes() {
        let dots = QRCodeLayout.make(matrix: Self.syntheticMatrix(), style: QRCodeStyle(moduleShape: .dots),
                                     hasLogoImage: false)
        #expect(dots.shapes.contains(.circle(centerX: 14.5, centerY: 14.5, radius: 0.45, paint: .foreground)))
        let rounded = QRCodeLayout.make(matrix: Self.syntheticMatrix(),
                                        style: QRCodeStyle(moduleShape: .rounded, roundedFinders: true),
                                        hasLogoImage: false)
        #expect(rounded.shapes.contains(.rect(x: 14, y: 14, width: 1, height: 1, cornerRadius: 0.3, paint: .foreground)))
        #expect(rounded.shapes.contains(.rect(x: 4, y: 4, width: 7, height: 7, cornerRadius: 2, paint: .foreground)))
    }

    // MARK: - SVG

    @Test("the SVG merges square modules into one path and escapes text")
    func svgOutput() {
        let style = QRCodeStyle(foreground: "#1d4ed8", callToAction: "Fish & <chips>",
                                callToActionFont: "\"Inter\", sans-serif")
        let layout = QRCodeLayout.make(matrix: Self.syntheticMatrix(), style: style, hasLogoImage: false)
        let svg = QRCodeSVGRenderer.svg(layout: layout, style: style, pixelsPerModule: 10,
                                        title: "https://example.com/?a=1&b=2")
        #expect(svg.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 31 35\" width=\"310\" height=\"350\""))
        #expect(svg.contains("<path d=\"M15 15h1v1h-1z\" fill=\"#1d4ed8\"/>"))
        #expect(svg.contains(">Fish &amp; &lt;chips&gt;</text>"))
        #expect(svg.contains("font-family=\"&quot;Inter&quot;, sans-serif\""))
        #expect(svg.contains("<title>https://example.com/?a=1&amp;b=2</title>"))
        #expect(svg.contains("shape-rendering=\"crispEdges\""))
    }

    @Test("the SVG embeds the logo only where the layout has a logo area")
    func svgLogo() {
        let style = QRCodeStyle(showsLogo: true)
        let url = QRCodeSVGRenderer.dataURL(for: Data("<svg/>".utf8), mimeType: "image/svg+xml")
        #expect(url == "data:image/svg+xml;base64,PHN2Zy8+")
        let withLogo = QRCodeSVGRenderer.svg(
            layout: QRCodeLayout.make(matrix: Self.syntheticMatrix(), style: style, hasLogoImage: true),
            style: style, logoDataURL: url)
        // A version 1 symbol has room for only a 3-module area (modules 9…11), inside the margins.
        #expect(withLogo.contains("<image href=\"\(url)\" x=\"13.5\" y=\"13.5\" width=\"2\" height=\"2\""))
        let without = QRCodeSVGRenderer.svg(
            layout: QRCodeLayout.make(matrix: Self.syntheticMatrix(), style: style, hasLogoImage: false),
            style: style, logoDataURL: url)
        #expect(!without.contains("<image"))
    }

    @Test("numbers are written compactly in the C locale")
    func svgNumbers() {
        #expect(QRCodeSVGRenderer.number(4) == "4")
        #expect(QRCodeSVGRenderer.number(0.45) == "0.45")
        #expect(QRCodeSVGRenderer.number(1.0 / 3) == "0.333")
        #expect(QRCodeSVGRenderer.number(2.0004) == "2")
    }

    // MARK: - Target URL

    @Test("the target joins the site URL and route and adds non-empty UTM tags")
    func targetURL() {
        #expect(QRCodeTarget.url(siteURL: "https://example.com", route: "/menu")?.absoluteString
                == "https://example.com/menu")
        #expect(QRCodeTarget.url(siteURL: "https://example.com/", route: "")?.absoluteString
                == "https://example.com/")
        let tags = QRCodeUTMTags(campaign: "spring menu", term: " ")
        #expect(QRCodeTarget.url(siteURL: "https://example.com", route: "menu#drinks", tags: tags)?.absoluteString
                == "https://example.com/menu?utm_source=qr&utm_medium=print&utm_campaign=spring%20menu#drinks")
        #expect(QRCodeTarget.url(siteURL: "example.com", route: "/") == nil)
        // A tag with & or = cannot break the query.
        #expect(QRCodeTarget.url(siteURL: "https://example.com", route: "/",
                                 tags: QRCodeUTMTags(campaign: "a&b=c"))?.absoluteString
                == "https://example.com/?utm_source=qr&utm_medium=print&utm_campaign=a%26b%3Dc")
        #expect(QRCodeTarget.url(siteURL: "ftp://example.com", route: "/") == nil)
    }

    @Test("routes from a hand-edited file are encoded once, never trapped on or encoded twice")
    func routeEncoding() {
        func url(_ route: String, site: String = "https://example.com") -> String? {
            QRCodeTarget.url(siteURL: site, route: route)?.absoluteString
        }
        #expect(url("/menu?q=hot dogs") == "https://example.com/menu?q=hot%20dogs")
        #expect(url("/menu?q=café") == "https://example.com/menu?q=caf%C3%A9")
        #expect(url("/caf%C3%A9") == "https://example.com/caf%C3%A9")
        #expect(url("/café menu") == "https://example.com/caf%C3%A9%20menu")
        #expect(url("/50%off") == "https://example.com/50%25off")
        // The site URL's own query is kept, before the route's.
        #expect(url("/menu?q=1", site: "https://example.com/?ref=x") == "https://example.com/menu?ref=x&q=1")
    }

    @Test("a font stack that uses var() falls back to the system font")
    func fontStackWithVar() {
        #expect(QRBrandStyleResolver.usableFontStack("var(--font-body)") == nil)
        #expect(QRBrandStyleResolver.usableFontStack("  ") == nil)
        #expect(QRBrandStyleResolver.usableFontStack(" 'Inter', sans-serif ") == "'Inter', sans-serif")
        let style = QRBrandStyleResolver.style(for: QRBrandTokens(headingFont: "var(--font-body)"), hasLogo: false)
        #expect(style.callToActionFont == nil)
    }

    @Test("tags copy a saved UTM code")
    func tagsFromUTMCode() {
        let campaign = UTMCodesStore.Campaign(source: "flyer", medium: "print", campaign: "launch", content: "a")
        #expect(QRCodeUTMTags(campaign) == QRCodeUTMTags(source: "flyer", medium: "print", campaign: "launch", content: "a"))
    }

    // MARK: - Saved list

    @Test("the saved list round-trips through qr-codes.json and trims its fields")
    func storeRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QRCodesStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = QRCodesStore(sourceDirectory: dir)
        #expect(try store.load() == [])

        let entry = QRCodesStore.Entry(name: " Table menu ", route: " /menu", utm: QRCodeUTMTags(campaign: "tables"),
                                       callToAction: "  ", moduleShape: .dots)
        let saved = try store.save([entry])
        #expect(saved.first?.name == "Table menu")
        #expect(saved.first?.route == "/menu")
        #expect(saved.first?.callToAction == nil)
        #expect(try store.load() == saved)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("qr-codes.json").path))
    }

    @Test("the saved list refuses a missing name, a relative route and a duplicate id")
    func storeValidation() {
        let id = UUID()
        #expect(throws: QRCodesStore.ValidationError.missingName(id)) {
            try QRCodesStore.validate([QRCodesStore.Entry(id: id, name: " ", route: "/")])
        }
        #expect(throws: QRCodesStore.ValidationError.invalidRoute(id)) {
            try QRCodesStore.validate([QRCodesStore.Entry(id: id, name: "A", route: "menu")])
        }
        #expect(throws: QRCodesStore.ValidationError.duplicateID(id)) {
            try QRCodesStore.validate([QRCodesStore.Entry(id: id, name: "A"), QRCodesStore.Entry(id: id, name: "B")])
        }
    }

    @Test("an entry's choices go on top of the brand style")
    func entryStyle() {
        let brand = QRCodeStyle(foreground: "#1d4ed8", moduleShape: .rounded, roundedFinders: true, showsLogo: true)
        let entry = QRCodesStore.Entry(name: "A", callToAction: "Scan me", showsLogo: false, moduleShape: .square)
        let style = entry.style(over: brand)
        #expect(style.foreground == "#1d4ed8")
        #expect(!style.showsLogo)
        #expect(style.moduleShape == .square)
        #expect(!style.roundedFinders)
        #expect(style.callToAction == "Scan me")
    }

    // MARK: - Maker

    @Test("the maker refuses a site with no public URL, so no code ever points at the preview")
    func makerNeedsPublishedSite() {
        let entry = QRCodesStore.Entry(name: "Menu", route: "/menu")
        #expect(throws: BrandedQRCodeError.notPublished) {
            try BrandedQRCodeMaker.targetURL(siteURL: nil, entry: entry)
        }
        #expect(throws: BrandedQRCodeError.notPublished) {
            try BrandedQRCodeMaker.targetURL(siteURL: "  ", entry: entry)
        }
        #expect(throws: BrandedQRCodeError.invalidURL) {
            try BrandedQRCodeMaker.targetURL(siteURL: "not a url", entry: entry)
        }
        #expect((try? BrandedQRCodeMaker.targetURL(siteURL: "https://example.com", entry: entry))?.absoluteString
                == "https://example.com/menu")
    }

    @Test("the maker reads the brand through the token source seam and finds the logo")
    func makerBrandStyle() throws {
        struct FixedTokens: QRBrandTokenSource {
            func brandTokens() -> QRBrandTokens { QRBrandTokens(primary: "#7c2d12", radius: "4px") }
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrandedQRCodeMakerTests-\(UUID().uuidString)", isDirectory: true)
        let publicDir = dir.appendingPathComponent("public", isDirectory: true)
        try FileManager.default.createDirectory(at: publicDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let noLogo = BrandedQRCodeMaker.brandStyle(sourceDirectory: dir, tokenSource: FixedTokens())
        #expect(noLogo.foreground == "#7c2d12")
        #expect(noLogo.moduleShape == .rounded)
        #expect(!noLogo.showsLogo)

        try Data("<svg/>".utf8).write(to: publicDir.appendingPathComponent("logo.svg"))
        #expect(BrandedQRCodeMaker.brandStyle(sourceDirectory: dir, tokenSource: FixedTokens()).showsLogo)
        #expect(QRCodeLogoLocator.logoURL(sourceDirectory: dir)?.lastPathComponent == "logo.svg")
        #expect(QRCodeLogoLocator.mimeType(for: publicDir.appendingPathComponent("logo.svg"), data: Data("<svg/>".utf8)) == "image/svg+xml")
    }

    @Test("export file names come from the code's name")
    func fileStems() {
        #expect(BrandedQRCodeMaker.fileStem(for: QRCodesStore.Entry(name: "Table Menu: Spring!")) == "table-menu-spring-qr")
        #expect(BrandedQRCodeMaker.fileStem(for: QRCodesStore.Entry(name: "  ")) == "qr-code")
    }
}
