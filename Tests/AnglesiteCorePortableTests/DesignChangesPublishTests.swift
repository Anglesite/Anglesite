import Foundation
import Testing
@testable import AnglesiteCore
#if compiler(>=6.4) && canImport(FoundationModels)
import FoundationModels
#endif

/// Design changes the app writes to `Source/` are in the next publish, which builds only committed
/// work (#2255, #2679). Each test changes a real repository and reads the publish checkout.
@Suite("Design changes reach the next publish (#2679)")
@MainActor
struct DesignChangesPublishTests {
    typealias Repo = PublishCheckoutTests.Fixture

    private static let cssPath = "src/styles/global.css"
    private static let teal = Theme(
        id: "teal", name: "Teal", blurb: "Cool and calm.", swatch: [], cssVars: ["color-primary": "#0f766e"])

    /// A site package whose `Source/` is a repository with everything committed.
    private struct Site {
        let repo: Repo
        let package: AnglesitePackage

        /// - Parameter files: Files to commit besides the stylesheet.
        init(files: [String: String] = [:]) throws {
            repo = try Repo()
            package = AnglesitePackage(url: repo.host.deletingLastPathComponent())
            try Repo.git(["config", "user.name", "T"], in: repo.host)
            try Repo.git(["config", "user.email", "t@example.com"], in: repo.host)
            try Repo.write(DesignSettingsModelTests.css, repo.host, cssPath)
            for (path, text) in files { try Repo.write(text, repo.host, path) }
            try Repo.git(["add", "-A"], in: repo.host)
            try Repo.git(["commit", "-q", "-m", "design"], in: repo.host)
        }

        /// The stylesheet the next publish builds from.
        func publishedCSS() async throws -> String {
            await SettingsCommitter.settled(in: package.sourceURL)
            let result = try repo.prepare()
            #expect(result.exitCode == 0, "\(result.stderr)")
            return try #require(repo.text(repo.publish, cssPath))
        }

        func uncommitted() throws -> String { try Repo.git(["status", "--porcelain"], in: repo.host) }
    }

    @Test("a color saved in the design settings")
    func designSettings() async throws {
        let site = try Site()
        let model = DesignSettingsModel(package: site.package)
        let index = try #require(model.colors.firstIndex { $0.token == "color-primary" })
        model.colors[index].value = "#0f766e"

        model.save()

        #expect(try await site.publishedCSS().contains("--color-primary: #0f766e;"))
        #expect(try site.uncommitted() == "")
    }

    @Test("the size rules turned on in the design settings")
    func sizeRules() async throws {
        let site = try Site()
        let model = DesignSettingsModel(package: site.package)
        #expect(!model.offersSizes)

        model.turnOnSizes()

        #expect(model.offersSizes)
        #expect(try await site.publishedCSS() == String(
            contentsOf: site.package.sourceURL.appendingPathComponent(Self.cssPath), encoding: .utf8))
        #expect(try site.uncommitted() == "")
    }

    @Test("a theme from the wizard, with every file it wrote")
    func themeWizard() async throws {
        let site = try Site()
        let model = ThemeApplyWizardModel(
            catalog: ThemeCatalog(themes: [Self.teal]), businessType: "bakery", package: site.package)
        model.source = .builtIn
        model.selectedBuiltInID = "teal"

        await model.apply()

        #expect(try await site.publishedCSS().contains("--color-primary: #0f766e;"))
        #expect(try site.uncommitted() == "")
    }

    /// The interview also removes the rationale file older versions wrote (#2555), so its commit
    /// has a deleted file in it.
    @Test("a design from the interview, with the old rationale file it removes")
    func designInterview() async throws {
        let site = try Site(files: ["docs/DESIGN.md": "# Your Design System\n\nOld.\n"])
        let before = DesignSettingsModelTests.css
        let model = DesignInterviewModel(
            businessType: "bakery", assistant: NoAssistant(), package: site.package)

        await model.confirmAndApply()

        #expect(model.draft.stage == .done)
        #expect(try await site.publishedCSS() != before)
        #expect(site.repo.text(site.repo.publish, "docs/DESIGN.md") == nil)
        #expect(try site.uncommitted() == "")
    }

    @Test("values taken from an edited DESIGN.md; the owner's own edit to that file stays theirs to commit")
    func editedDesignDocument() async throws {
        let site = try Site(files: ["DESIGN.md": DesignDocumentEditorTests.imported])
        let session = DesignDocumentFollowSession(
            sourceDirectory: site.package.sourceURL, debounce: .zero, onFollow: { _ in })
        let edited = DesignDocumentEditorTests.imported.replacingOccurrences(of: "#9a3412", with: "#0f766e")
        try #require(edited != DesignDocumentEditorTests.imported)
        try Repo.write(edited, site.repo.host, "DESIGN.md")

        await session.handle(FileChangeBatch(
            paths: [site.package.sourceURL.appendingPathComponent("DESIGN.md")], needsFullRescan: false))
        await session.waitForPending()

        #expect(try await site.publishedCSS().contains("--color-primary: #0f766e;"))
        #expect(try site.uncommitted() == "M DESIGN.md")
    }

    /// Undo and redo go through `NativeContentOperations`, as `SiteWindowModel.applyContentUndo`
    /// does. Undo takes away a file the theme created, which needs that file in the history.
    @Test("undoing a theme is published too, and so is redoing it")
    func undoAndRedo() async throws {
        let site = try Site()
        let source = site.package.sourceURL
        func contents(_ path: String) -> String? {
            try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8)
        }
        let paths = [Self.cssPath, "DESIGN.md"]
        let before = paths.map(contents)
        let model = ThemeApplyWizardModel(
            catalog: ThemeCatalog(themes: [Self.teal]), businessType: "bakery", package: site.package)
        model.source = .builtIn
        model.selectedBuiltInID = "teal"
        await model.apply()
        let after = paths.map(contents)
        #expect(before[1] == nil && after[1] != nil)

        let operations = NativeContentOperations(siteDirectory: { _ in source })
        func realize(_ side: [String?]) async {
            for (path, contents) in zip(paths, side) {
                if let contents {
                    let result = await operations.restoreContent(siteID: "s", relativePath: path, contents: contents)
                    #expect(result == .created(filePath: path, identifier: path))
                } else {
                    #expect(await operations.deleteContent(siteID: "s", relativePath: path) == .deleted(filePath: path))
                }
            }
        }

        await realize(before)
        #expect(try await site.publishedCSS() == before[0])
        #expect(site.repo.text(site.repo.publish, "DESIGN.md") == nil)
        await realize(after)
        #expect(try await site.publishedCSS() == after[0])
        #expect(site.repo.text(site.repo.publish, "DESIGN.md") == after[1])
    }

    @Test("an old rationale file that was never committed doesn't hold back the design")
    func uncommittedRationale() async throws {
        let site = try Site()
        try Repo.write("# Your Design System\n\nOld.\n", site.repo.host, "docs/DESIGN.md")
        let model = DesignInterviewModel(businessType: "bakery", assistant: NoAssistant(), package: site.package)

        await model.confirmAndApply()

        #expect(try await site.publishedCSS() != DesignSettingsModelTests.css)
        #expect(try site.uncommitted() == "")
    }

    @Test("a design that couldn't be written commits nothing")
    func failedApply() async throws {
        let site = try Site()
        try FileManager.default.removeItem(at: site.package.sourceURL.appendingPathComponent(Self.cssPath))
        let head = try Repo.git(["rev-parse", "HEAD"], in: site.repo.host)
        let model = ThemeApplyWizardModel(
            catalog: ThemeCatalog(themes: [Self.teal]), businessType: "bakery", package: site.package)
        model.source = .builtIn
        model.selectedBuiltInID = "teal"

        await model.apply()

        await SettingsCommitter.settled(in: site.package.sourceURL)
        #expect(try Repo.git(["rev-parse", "HEAD"], in: site.repo.host) == head)
    }

    /// Applying a design never asks the assistant anything.
    private struct NoAssistant: ConversationalAssistant {
        var capabilities: AssistantCapabilities {
            AssistantCapabilities(
                supportsStreaming: false, supportsStructuredOutput: false, supportsVision: false,
                supportsTools: false, maxContextTokens: 0, providerName: "None")
        }
        func generate(prompt: String, context: AssistantContext) async throws -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { $0.finish() }
        }
        #if compiler(>=6.4) && canImport(FoundationModels)
        func generateStructured<T: Generable & Sendable>(
            prompt: String, context: AssistantContext, resultType: T.Type
        ) async throws -> T { throw CancellationError() }
        #endif
        func converse(prompt: String, context: AssistantContext) async throws -> AsyncStream<AssistantEvent> {
            AsyncStream { $0.finish() }
        }
        func cancel() async {}
        func resetSession() async {}
    }
}
