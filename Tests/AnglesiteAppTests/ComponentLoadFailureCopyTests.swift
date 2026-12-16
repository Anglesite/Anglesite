import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// Owner copy for a component the editor can't open, and for an Effects gallery that can't load
/// (#2292): the summary says what happened, that the site is unchanged, and the next step; the
/// raw reason stays in `detail` for Show Details.
@Suite("Component and Effects load failure copy (#2292)")
@MainActor
struct ComponentLoadFailureCopyTests {
    private struct Boom: LocalizedError {
        var errorDescription: String? { "The file “Card.astro” couldn’t be opened." }
    }

    private func loadedModel(_ toolCaller: @escaping ComponentModelClient.ToolCaller) async -> ComponentEditorModel {
        let context = ComponentEditorContext(
            baseURL: nil,
            modelClient: ComponentModelClient(toolCaller: toolCaller),
            sourceRoot: URL(fileURLWithPath: "/tmp/anglesite-load-copy-tests-\(UUID().uuidString)"),
            editRouter: nil
        )
        let file = FileRef(url: URL(fileURLWithPath: "/tmp/site/src/components/Card.astro"), group: .components, name: "Card.astro")
        let model = ComponentEditorModel(file: file, context: context)
        await model.load()
        return model
    }

    @Test("a tool failure says the site is unchanged and keeps the tool's reason for Show Details")
    func toolFailure() async {
        let model = await loadedModel { _, _ in
            MCPClient.ToolCallResult(
                content: [.init(type: "text", text: #"{"reason":"internal-error","detail":"boom"}"#)],
                isError: true)
        }
        #expect(model.loadErrorReason == .other)
        #expect(model.loadError
            == "Anglesite couldn't open this component. Your site is unchanged. Click Try Again.")
        #expect(model.loadErrorDetail == "internal-error: boom")
    }

    @Test("a file that can't be read or isn't in the site points back to the sidebar, not to a retry")
    func deterministicToolFailures() {
        for reason in ["read-failed", "invalid-input"] {
            let failure = ComponentEditorFailure.load(
                ComponentModelClient.ModelError.toolFailed(reason: reason, detail: "ENOENT"))
            #expect(failure.summary
                == "Anglesite couldn't open this component. Your site is unchanged. The component's file may have been moved or deleted. Open it again from Components in the sidebar.")
            #expect(failure.detail == "\(reason): ENOENT")
        }
    }

    @Test("an unknown failure with no text shows just the reason under Show Details")
    func emptyToolDetail() {
        let failure = ComponentEditorFailure.load(
            ComponentModelClient.ModelError.toolFailed(reason: "unknown", detail: ""))
        #expect(failure.summary.hasSuffix("Click Try Again."))
        #expect(failure.detail == "unknown")
    }

    @Test("a thrown error keeps its text out of the summary")
    func thrownError() async {
        let model = await loadedModel { _, _ in throw Boom() }
        #expect(model.loadErrorReason == .other)
        #expect(model.loadError?.contains("Card.astro") == false)
        #expect(model.loadErrorDetail?.contains("Card.astro") == true)
    }

    @Test("a model the app can't read points at updating Anglesite, not at a retry")
    func decodeFailure() {
        let failure = ComponentEditorFailure.load(ComponentModelClient.ModelError.decodeFailed("keyNotFound(version)"))
        #expect(failure.summary
            == "Anglesite couldn't open this component. Your site is unchanged. Update Anglesite, then try again.")
        #expect(failure.detail == "decode-failed: keyNotFound(version)")
    }

    @Test("a parse failure still carries the compiler diagnostic, with no Show Details text")
    func parseFailureUnchanged() async {
        let model = await loadedModel { _, _ in
            MCPClient.ToolCallResult(
                content: [.init(type: "text", text: #"{"reason":"parse-failed","detail":"parse Card.astro: Unexpected token"}"#)],
                isError: true)
        }
        #expect(model.loadErrorReason == .unparseable)
        #expect(model.loadError == "parse Card.astro: Unexpected token")
        #expect(model.loadErrorDetail == nil)
    }

    @Test("Effects gallery failures point at reinstalling, with the reason under Show Details")
    func effectsCopy() {
        let missing = EffectsGalleryFailure.templateMissing(detail: "bundle: Resources/Template not found")
        #expect(missing.summary
            == "Anglesite can't show its effects because part of the app is missing. Your site is unchanged. Reinstall Anglesite, then try again.")
        #expect(missing.detail == "bundle: Resources/Template not found")

        let catalog = EffectsGalleryFailure.catalog(Boom())
        #expect(catalog.summary
            == "Anglesite couldn't load its list of effects. Your site is unchanged. Reinstall Anglesite, then try again.")
        #expect(catalog.detail?.contains("Card.astro") == true)
    }
}
