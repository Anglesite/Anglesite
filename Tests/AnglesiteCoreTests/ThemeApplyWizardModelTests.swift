// Tests/AnglesiteCoreTests/ThemeApplyWizardModelTests.swift
import Testing
import Foundation
@testable import AnglesiteCore

/// Stub `URLProtocol` that returns a canned status/body for every request, so the
/// freedesignmd branch of `ThemeApplyWizardModel` can be exercised without a real network
/// call. Mirrors `FreedesignmdStubURLProtocol` in FreedesignmdCatalogTests.swift, kept
/// separate/private here to avoid cross-file coupling on a `private` type.
private final class WizardFreedesignmdStubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var statusCode = 200
    nonisolated(unsafe) static var body = ""
    /// When set, a request started now holds its response until the gate is signalled. Status and
    /// body are read when the request starts, so a test can change them for the next request.
    nonisolated(unsafe) static var gate: DispatchSemaphore?
    /// Requests started so far, so a test can wait until a held request has begun.
    nonisolated(unsafe) static var startedCount = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let statusCode = Self.statusCode
        let body = Self.body
        let gate = Self.gate
        Self.startedCount += 1
        let respond: @Sendable () -> Void = { [self] in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if let gate {
            DispatchQueue.global().async {
                gate.wait()
                respond()
            }
        } else {
            respond()
        }
    }

    override func stopLoading() {}

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WizardFreedesignmdStubURLProtocol.self]
        return URLSession(configuration: config)
    }
}

// .serialized: the freedesignmd tests share WizardFreedesignmdStubURLProtocol's mutable
// static status/body, which would race under Swift Testing's default parallel execution.
@Suite(.serialized) struct ThemeApplyWizardModelTests {
    private func makeSite() throws -> AnglesitePackage {
        let packageRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let stylesDir = packageRoot.appendingPathComponent("Source/src/styles")
        try FileManager.default.createDirectory(at: stylesDir, withIntermediateDirectories: true)
        try ":root {\n  --color-primary: #000000;\n}\n".write(
            to: stylesDir.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)
        return AnglesitePackage(url: packageRoot)
    }

    private var testCatalog: ThemeCatalog {
        ThemeCatalog(themes: [Theme(id: "warm", name: "Warm", blurb: "cozy", swatch: ["#a11", "#a22"],
                                    cssVars: ["color-primary": "#a11111", "color-accent": "#a22222"])])
    }

    @Test @MainActor func picksBuiltInFlowAndApplies() async throws {
        let package = try makeSite()
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery", package: package)
        model.source = .builtIn
        await model.advance() // pickSource -> pickBuiltIn
        #expect(model.step == .pickBuiltIn)
        model.selectedBuiltInID = "warm"
        await model.advance() // pickBuiltIn -> review
        #expect(model.step == .review)
        #expect(model.canContinue)
        await model.apply()
        #expect(model.step == .applying)
        guard case .success(let applied) = model.applyResult else { Issue.record("expected success"); return }
        #expect(applied.updatedVars["color-primary"] == "#a11111")

        #expect(applied.writtenFiles.contains("DESIGN.md"))
        #expect(applied.writtenFiles.contains("PRODUCT.md"))
        let designMD = try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8)
        #expect(designMD.contains("`warm`")) // the applied theme id
        #expect(designMD.contains("`--color-primary`"))
        let productMD = try String(contentsOf: package.sourceURL.appendingPathComponent("PRODUCT.md"), encoding: .utf8)
        #expect(productMD.contains("Kind of website: bakery"))
    }

    @Test("a described theme is applied with its colors, and other colors discard the contrast fixes")
    @MainActor func appliesDescribedColors() async throws {
        let package = try makeSite()
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery", package: package)
        model.source = .builtIn
        model.builtInChoice = ThemeChoice(id: "warm", colors: ThemeColors(main: "#0b5d3b"))
        #expect(model.selectedBuiltInID == "warm")
        #expect(model.effectiveCSSVars["color-primary"] == "#0b5d3b")
        #expect(model.contrastFindings.isEmpty && model.darkContrastFindings.isEmpty)
        await model.apply()
        guard case .success(let applied) = model.applyResult else { Issue.record("expected success"); return }
        #expect(applied.updatedVars["color-primary"] == "#0b5d3b")

        model.selectedBuiltInID = "warm"
        #expect(model.builtInChoice?.colors.main == "#0b5d3b", "the same theme keeps its colors")
        model.builtInChoice = ThemeChoice(id: "warm")
        #expect(model.effectiveCSSVars["color-primary"] == "#a11111")
    }

    @Test @MainActor func canContinueRequiresSourceChoiceFirst() {
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery",
                                          package: AnglesitePackage(url: FileManager.default.temporaryDirectory))
        #expect(model.canContinue == false)
        model.source = .builtIn
        #expect(model.canContinue)
    }

    @Test @MainActor func canContinueRequiresBuiltInSelection() async {
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery",
                                          package: AnglesitePackage(url: FileManager.default.temporaryDirectory))
        model.source = .builtIn
        await model.advance()
        #expect(model.canContinue == false)
        model.selectedBuiltInID = "warm"
        #expect(model.canContinue)
    }

    @Test @MainActor func backReturnsToPickSource() async {
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery",
                                          package: AnglesitePackage(url: FileManager.default.temporaryDirectory))
        model.source = .builtIn
        await model.advance()
        model.back()
        #expect(model.step == .pickSource)
    }

    // MARK: - Fix 1: apply() must not leave applyResult nil when there's nothing to apply

    @Test @MainActor func applyFailsExplicitlyWhenBuiltInSelectionMissing() async {
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery",
                                          package: AnglesitePackage(url: FileManager.default.temporaryDirectory))
        model.source = .builtIn
        // No selectedBuiltInID set — simulate a caller reaching `.review` then clearing the
        // selection and calling apply() directly, bypassing canContinue's advance() gate.
        await model.apply()
        #expect(model.step == .applying)
        guard case .failure = model.applyResult else {
            Issue.record("expected apply() to surface a failure, not leave applyResult nil")
            return
        }
    }

    @Test @MainActor func applyFailsExplicitlyWhenFreedesignmdSelectionMissing() async {
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery",
                                          package: AnglesitePackage(url: FileManager.default.temporaryDirectory))
        model.source = .freedesignmd
        // No selectedFreedesignmdSlug set.
        await model.apply()
        #expect(model.step == .applying)
        guard case .failure = model.applyResult else {
            Issue.record("expected apply() to surface a failure, not leave applyResult nil")
            return
        }
    }

    @Test @MainActor func applyFailsExplicitlyWhenSourceMissing() async {
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery",
                                          package: AnglesitePackage(url: FileManager.default.temporaryDirectory))
        // source is nil.
        await model.apply()
        guard case .failure = model.applyResult else {
            Issue.record("expected apply() to surface a failure, not leave applyResult nil")
            return
        }
    }

    // MARK: - Fix 2: freedesignmd branch coverage

    private let sampleListHTML = """
    <script type="application/ld+json">{"@context":"https://schema.org","@graph":[{"@type":"BreadcrumbList"},{"@type":"CollectionPage","mainEntity":{"@type":"ItemList","numberOfItems":2,"itemListElement":[{"@type":"ListItem","position":1,"url":"https://freedesignmd.com/system/linear-orbit","name":"Linear Orbit"},{"@type":"ListItem","position":2,"url":"https://freedesignmd.com/system/vinyl-noir","name":"Vinyl Noir"}]}}]}</script>
    """

    private let sampleDetailHTML = """
    <meta name="description" content="Hairline-thin product workspace."/>
    """

    @Test @MainActor func picksFreedesignmdFlowAndPopulatesCandidates() async throws {
        WizardFreedesignmdStubURLProtocol.statusCode = 200
        WizardFreedesignmdStubURLProtocol.body = sampleListHTML
        let session = WizardFreedesignmdStubURLProtocol.makeSession()
        let package = try makeSite()
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery", package: package,
                                          session: session)
        model.source = .freedesignmd
        await model.advance() // pickSource -> browseFreedesignmd, loads candidates
        #expect(model.step == .browseFreedesignmd)
        #expect(model.fetchError == nil)
        #expect(model.freedesignmdCandidates.map(\.slug) == ["linear-orbit", "vinyl-noir"])
    }

    @Test @MainActor func loadFreedesignmdCandidatesSetsFetchErrorOnHTTPFailure() async {
        WizardFreedesignmdStubURLProtocol.statusCode = 500
        WizardFreedesignmdStubURLProtocol.body = "server error"
        let session = WizardFreedesignmdStubURLProtocol.makeSession()
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery",
                                          package: AnglesitePackage(url: FileManager.default.temporaryDirectory),
                                          session: session)
        model.source = .freedesignmd
        await model.advance() // pickSource -> browseFreedesignmd, load fails
        #expect(model.step == .browseFreedesignmd)
        #expect(model.freedesignmdCandidates.isEmpty)
        #expect(model.fetchError != nil)
    }

    @Test @MainActor func backThenContinueClearsAnEarlierFetchError() async {
        WizardFreedesignmdStubURLProtocol.statusCode = 500
        WizardFreedesignmdStubURLProtocol.body = "server error"
        let session = WizardFreedesignmdStubURLProtocol.makeSession()
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery",
                                          package: AnglesitePackage(url: FileManager.default.temporaryDirectory),
                                          session: session)
        model.source = .freedesignmd
        await model.advance() // load fails
        #expect(model.fetchError != nil)

        // #2292: the owner copy says "click Back and Continue to try again", so a retry that
        // works must not keep showing the old failure.
        WizardFreedesignmdStubURLProtocol.statusCode = 200
        WizardFreedesignmdStubURLProtocol.body = sampleListHTML
        model.back()
        await model.advance()
        #expect(model.fetchError == nil)
        #expect(!model.freedesignmdCandidates.isEmpty)
    }

    @Test @MainActor func aLateFailureFromAnOlderLoadDoesNotOverwriteANewerList() async {
        // #2292 review: Back stays enabled while a load runs. Continue (load A, slow, fails) →
        // Back → Continue (load B, succeeds) → A fails late. A must not show its error.
        let gate = DispatchSemaphore(value: 0)
        WizardFreedesignmdStubURLProtocol.statusCode = 500
        WizardFreedesignmdStubURLProtocol.body = "server error"
        WizardFreedesignmdStubURLProtocol.gate = gate
        WizardFreedesignmdStubURLProtocol.startedCount = 0
        defer { WizardFreedesignmdStubURLProtocol.gate = nil }
        let session = WizardFreedesignmdStubURLProtocol.makeSession()
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery",
                                          package: AnglesitePackage(url: FileManager.default.temporaryDirectory),
                                          session: session)
        model.source = .freedesignmd
        let loadA = Task { await model.advance() }
        while WizardFreedesignmdStubURLProtocol.startedCount < 1 { await Task.yield() }

        WizardFreedesignmdStubURLProtocol.gate = nil
        WizardFreedesignmdStubURLProtocol.statusCode = 200
        WizardFreedesignmdStubURLProtocol.body = sampleListHTML
        model.back()
        await model.advance() // load B
        #expect(!model.freedesignmdCandidates.isEmpty)

        gate.signal()
        await loadA.value
        #expect(model.fetchError == nil)
        #expect(!model.freedesignmdCandidates.isEmpty)
    }

    private let sampleDesignMarkdown = """
    ---
    name: Linear Orbit
    description: Hairline-thin product workspace.
    colors:
      light:
        background: "#ffffff"
        foreground: "#111318"
        primary: "#16181d"
        primaryForeground: "#ffffff"
        ring: "#1e6ef4"
    type:
      body: { font: body, size: 17, leading: 1.53 }
    ---
    """

    @Test @MainActor func continuingFromTheSystemListReadsItsDesignFile() async throws {
        WizardFreedesignmdStubURLProtocol.statusCode = 200
        WizardFreedesignmdStubURLProtocol.body = sampleDesignMarkdown
        let session = WizardFreedesignmdStubURLProtocol.makeSession()
        let package = try makeSite()
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery", package: package,
                                          session: session)
        model.source = .freedesignmd
        model.step = .browseFreedesignmd
        model.selectedFreedesignmdSlug = "linear-orbit"
        await model.advance() // browseFreedesignmd -> review, reads linear-orbit.md
        #expect(model.step == .review)
        #expect(!model.isReadingFreedesignmdDesign)
        #expect(model.freedesignmdDesign?.document.name == "Linear Orbit")
        #expect(model.effectiveCSSVars["color-primary"] == "#16181d")
        #expect(model.effectiveCSSVars["font-size-body"] == "17px")

        await model.apply()
        guard case .success(let applied) = model.applyResult else { Issue.record("expected success"); return }
        #expect(applied.writtenFiles.contains("src/styles/global.css"))
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(css.contains("--color-primary: #16181d;"))
        #expect(css.contains("--color-accent: #1e6ef4;"))
    }

    @Test @MainActor func aDesignFileThatCantBeFetchedFallsBackToTheDescription() async throws {
        WizardFreedesignmdStubURLProtocol.statusCode = 404
        WizardFreedesignmdStubURLProtocol.body = "not found"
        let session = WizardFreedesignmdStubURLProtocol.makeSession()
        let package = try makeSite()
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery", package: package,
                                          session: session)
        model.source = .freedesignmd
        model.step = .browseFreedesignmd
        model.selectedFreedesignmdSlug = "linear-orbit"
        await model.advance()
        // Not an error: the review step says only the description will be saved.
        #expect(model.step == .review)
        #expect(model.freedesignmdDesign == nil)
        #expect(model.effectiveCSSVars.isEmpty)
        #expect(model.fetchError == nil)

        await model.apply()
        guard case .success(let applied) = model.applyResult else { Issue.record("expected success"); return }
        #expect(!applied.writtenFiles.contains("src/styles/global.css"))
        let brand = try String(contentsOf: package.sourceURL.appendingPathComponent("docs/brand.md"), encoding: .utf8)
        #expect(brand.contains("Applied from freedesignmd.com/system/linear-orbit."))
    }

    @Test @MainActor func aFailedDesignReadIsTriedAgainAfterBackThenContinue() async throws {
        // #2612 review: Back then Continue is how the owner retries, as for the system list.
        WizardFreedesignmdStubURLProtocol.statusCode = 404
        WizardFreedesignmdStubURLProtocol.body = "not found"
        let session = WizardFreedesignmdStubURLProtocol.makeSession()
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery", package: try makeSite(),
                                          session: session)
        model.source = .freedesignmd
        model.step = .browseFreedesignmd
        model.selectedFreedesignmdSlug = "linear-orbit"
        await model.advance()
        #expect(model.step == .review)
        #expect(model.freedesignmdDesign == nil)

        WizardFreedesignmdStubURLProtocol.statusCode = 200
        WizardFreedesignmdStubURLProtocol.body = sampleDesignMarkdown
        model.back()
        #expect(model.step == .browseFreedesignmd)
        await model.advance()
        #expect(model.step == .review)
        #expect(model.freedesignmdDesign?.document.name == "Linear Orbit")
    }

    @Test @MainActor func aLateDesignReadKeepsFixesMadeToAnotherSource() async throws {
        // #2612 review: Continue (slow read) → Back → a built-in theme with fixes → the read ends.
        let gate = DispatchSemaphore(value: 0)
        WizardFreedesignmdStubURLProtocol.statusCode = 200
        WizardFreedesignmdStubURLProtocol.body = sampleDesignMarkdown
        WizardFreedesignmdStubURLProtocol.gate = gate
        WizardFreedesignmdStubURLProtocol.startedCount = 0
        defer { WizardFreedesignmdStubURLProtocol.gate = nil }
        let catalog = ThemeCatalog(themes: [Theme(id: "pastel", name: "Pastel", blurb: "soft", swatch: [], cssVars: [
            "color-primary": "#a5d8ff", "color-background": "#ffffff", "color-text": "#1e293b",
        ])])
        let model = ThemeApplyWizardModel(catalog: catalog, businessType: "bakery", package: try makeSite(),
                                          session: WizardFreedesignmdStubURLProtocol.makeSession())
        model.source = .freedesignmd
        model.step = .browseFreedesignmd
        model.selectedFreedesignmdSlug = "linear-orbit"
        let read = Task { await model.advance() }
        while WizardFreedesignmdStubURLProtocol.startedCount < 1 { await Task.yield() }
        #expect(model.isReadingFreedesignmdDesign)

        model.back()
        #expect(model.step == .pickSource)
        #expect(!model.isReadingFreedesignmdDesign)
        model.source = .builtIn
        await model.advance()
        model.selectedBuiltInID = "pastel"
        await model.advance()
        model.fixAllContrast()
        let fixes = model.tokenOverrides
        #expect(!fixes.isEmpty)

        gate.signal()
        await read.value
        #expect(model.tokenOverrides == fixes)
        #expect(model.freedesignmdDesign == nil)
        #expect(model.step == .review)
        #expect(model.source == .builtIn)
    }

    @Test @MainActor func aLateDesignReadDoesNotMoveTheWizardOnByItself() async throws {
        // #2612 review: Continue (slow read) → Back → Continue into the system list again.
        let gate = DispatchSemaphore(value: 0)
        WizardFreedesignmdStubURLProtocol.statusCode = 200
        WizardFreedesignmdStubURLProtocol.body = sampleDesignMarkdown
        WizardFreedesignmdStubURLProtocol.gate = gate
        WizardFreedesignmdStubURLProtocol.startedCount = 0
        defer { WizardFreedesignmdStubURLProtocol.gate = nil }
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery", package: try makeSite(),
                                          session: WizardFreedesignmdStubURLProtocol.makeSession())
        model.source = .freedesignmd
        model.step = .browseFreedesignmd
        model.selectedFreedesignmdSlug = "linear-orbit"
        let read = Task { await model.advance() }
        while WizardFreedesignmdStubURLProtocol.startedCount < 1 { await Task.yield() }

        WizardFreedesignmdStubURLProtocol.gate = nil
        WizardFreedesignmdStubURLProtocol.body = sampleListHTML
        model.back()
        await model.advance() // pickSource -> browseFreedesignmd, loads the list
        #expect(model.step == .browseFreedesignmd)

        gate.signal()
        await read.value
        #expect(model.step == .browseFreedesignmd)
        #expect(model.freedesignmdDesign == nil)
        #expect(model.canContinue)
    }

    @Test @MainActor func appliesFreedesignmdSelection() async throws {
        WizardFreedesignmdStubURLProtocol.statusCode = 200
        WizardFreedesignmdStubURLProtocol.body = sampleDetailHTML
        let session = WizardFreedesignmdStubURLProtocol.makeSession()
        let package = try makeSite()
        let model = ThemeApplyWizardModel(catalog: testCatalog, businessType: "bakery", package: package,
                                          session: session)
        model.source = .freedesignmd
        model.selectedFreedesignmdSlug = "linear-orbit"
        model.step = .review
        await model.apply()
        #expect(model.step == .applying)
        guard case .success(let applied) = model.applyResult else {
            Issue.record("expected success"); return
        }
        #expect(applied.writtenFiles.isEmpty == false)
        #expect(applied.writtenFiles.contains("docs/brand.md"))
        // Every request gets the page HTML here, so the system's "DESIGN.md" holds no tokens:
        // the flow writes no CSS vars and the global.css upsert step must be skipped.
        #expect(!applied.writtenFiles.contains("src/styles/global.css"))

        let brandURL = package.sourceURL.appendingPathComponent("docs/brand.md")
        let brand = try String(contentsOf: brandURL, encoding: .utf8)
        #expect(brand.contains("freedesignmd: linear-orbit"))
        #expect(brand.contains("Hairline-thin product workspace."))

        #expect(applied.writtenFiles.contains("DESIGN.md"))
        #expect(applied.writtenFiles.contains("PRODUCT.md"))
        let designMD = try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8)
        // No candidates were loaded in this test (selectedFreedesignmdSlug was set directly), so
        // the system's display name falls back to its slug — see ThemeApplyWizardModel.apply()'s
        // `freedesignmdCandidates.first { ... }?.name ?? slug` fallback.
        #expect(designMD.contains("/system/linear-orbit"))
    }
}
