import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

// Gated like the type under test — `AltTextGenerator` references `GeneratedAltText` (`@Generable`,
// Apple platforms only). The logic here is model-free: the vision call is injected as a closure.
#if canImport(FoundationModels)

@Suite("AltTextGenerator")
struct AltTextGeneratorTests {

    /// Collects the follow-up edits the generator applies, so tests can assert on them.
    private actor Recorder {
        private(set) var edits: [EditMessage] = []
        func record(_ edit: EditMessage) { edits.append(edit) }
    }

    private let siteDir = URL(fileURLWithPath: "/tmp/my-site", isDirectory: true)

    /// An image-drop reply as `MCPApplyEditRouter` would produce it.
    private func imageDropReply(src: String? = "/images/hero.webp") -> EditReply {
        EditReply(
            id: "drop-1", status: .applied, message: nil, file: "src/pages/index.md",
            commit: "abc123", result: src.map { EditReply.ImageResult(src: $0, srcset: nil) }
        )
    }

    /// The original drop message — its `path`/`selector` must be reused for the follow-up.
    private func imageDropMessage() -> EditMessage {
        EditMessage(
            id: "drop-1", type: .applyEdit, path: "/about/",
            selector: .object(["tag": .string("img"), "index": .int(0)]),
            op: EditMessage.Op.replaceImageSrc, value: nil
        )
    }

    private func makeGenerator(
        enabled: Bool = true,
        landed: Bool = true,
        recorder: Recorder,
        produce: @escaping AltTextGenerator.Producer
    ) -> AltTextGenerator {
        AltTextGenerator(
            siteID: "site-1",
            siteDirectory: siteDir,
            isEnabled: { enabled },
            produce: produce,
            apply: { await recorder.record($0); return landed },
            log: { _ in }
        )
    }

    @Test("applies a single replace-attr alt edit for a non-decorative image")
    func appliesAltEdit() async {
        let recorder = Recorder()
        let gen = makeGenerator(recorder: recorder) { _, _ in
            GeneratedAltText(altText: "A white circle on a blue square", isDecorative: false)
        }
        await gen.postProcess(reply: imageDropReply(), message: imageDropMessage())

        let edits = await recorder.edits
        #expect(edits.count == 1)
        let edit = try? #require(edits.first)
        #expect(edit?.op == EditMessage.Op.replaceAttr)
        #expect(edit?.path == "/about/")
        #expect(edit?.selector == .object(["tag": .string("img"), "index": .int(0)]))
        #expect(edit?.value == .object(["name": .string("alt"), "value": .string("A white circle on a blue square")]))
    }

    @Test("decorative image sets empty alt and role=presentation (two edits)")
    func decorativeAppliesAltAndRole() async {
        let recorder = Recorder()
        let gen = makeGenerator(recorder: recorder) { _, _ in
            GeneratedAltText(altText: "", isDecorative: true)
        }
        await gen.postProcess(reply: imageDropReply(), message: imageDropMessage())

        let edits = await recorder.edits
        #expect(edits.count == 2)
        #expect(edits.first?.value == .object(["name": .string("alt"), "value": .string("")]))
        #expect(edits.last?.value == .object(["name": .string("role"), "value": .string("presentation")]))
    }

    @Test("resolves the site-relative src to a file under public/")
    func resolvesImagePath() async {
        let recorder = Recorder()
        let seenURL = LockedValue<URL?>(nil)
        let gen = makeGenerator(recorder: recorder) { url, _ in
            seenURL.value = url
            return GeneratedAltText(altText: "x", isDecorative: false)
        }
        await gen.postProcess(reply: imageDropReply(src: "/images/hero.webp"), message: imageDropMessage())
        #expect(seenURL.value?.path == "/tmp/my-site/public/images/hero.webp")
    }

    @Test("does nothing when disabled") func disabledNoOp() async {
        let recorder = Recorder()
        let gen = makeGenerator(enabled: false, recorder: recorder) { _, _ in
            GeneratedAltText(altText: "x", isDecorative: false)
        }
        await gen.postProcess(reply: imageDropReply(), message: imageDropMessage())
        #expect(await recorder.edits.isEmpty)
    }

    @Test("ignores non-image-drop edits") func ignoresNonImageOps() async {
        let recorder = Recorder()
        let gen = makeGenerator(recorder: recorder) { _, _ in
            GeneratedAltText(altText: "x", isDecorative: false)
        }
        let textEdit = EditMessage(
            id: "t-1", type: .applyEdit, path: "/about/",
            selector: .object(["tag": .string("h1")]), op: EditMessage.Op.replaceText, value: .string("Hi")
        )
        await gen.postProcess(reply: imageDropReply(), message: textEdit)
        #expect(await recorder.edits.isEmpty)
    }

    @Test("ignores failed replies") func ignoresFailedReplies() async {
        let recorder = Recorder()
        let gen = makeGenerator(recorder: recorder) { _, _ in
            GeneratedAltText(altText: "x", isDecorative: false)
        }
        let failed = EditReply(id: "drop-1", status: .failed, message: "nope")
        await gen.postProcess(reply: failed, message: imageDropMessage())
        #expect(await recorder.edits.isEmpty)
    }

    @Test("ignores replies without an image result") func ignoresMissingResult() async {
        let recorder = Recorder()
        let gen = makeGenerator(recorder: recorder) { _, _ in
            GeneratedAltText(altText: "x", isDecorative: false)
        }
        await gen.postProcess(reply: imageDropReply(src: nil), message: imageDropMessage())
        #expect(await recorder.edits.isEmpty)
    }

    @Test("a failed generation is swallowed, leaving the edit untouched") func generationFailureIsBestEffort() async {
        let recorder = Recorder()
        struct Boom: Error {}
        let gen = makeGenerator(recorder: recorder) { _, _ in throw Boom() }
        await gen.postProcess(reply: imageDropReply(), message: imageDropMessage())
        #expect(await recorder.edits.isEmpty)
    }
    // MARK: - #2318: with a reviewer, the description waits for the owner

    private actor HeldReview {
        private(set) var shown: [AssistantProposal] = []
        private var apply: (@Sendable (String) async -> Bool)?
        func hold(_ p: AssistantProposal, _ a: @escaping @Sendable (String) async -> Bool) {
            shown.append(p); apply = a
        }
        func accept(_ text: String) async -> Bool { await apply?(text) ?? false }
    }

    private func makeReviewedGenerator(
        recorder: Recorder, review: HeldReview, landed: Bool = true,
        produce: @escaping AltTextGenerator.Producer
    ) -> AltTextGenerator {
        AltTextGenerator(
            siteID: "site-1", siteDirectory: siteDir, isEnabled: { true }, produce: produce,
            apply: { await recorder.record($0); return landed },
            reviewer: { proposal, apply in
                await review.hold(proposal, apply)
                return .dismissed
            },
            log: { _ in })
    }

    @Test("with a reviewer, nothing is applied until the owner accepts; then one alt edit with their text")
    func reviewerHoldsUntilAccept() async {
        let recorder = Recorder()
        let review = HeldReview()
        let gen = makeReviewedGenerator(recorder: recorder, review: review) { _, _ in
            GeneratedAltText(altText: "A white circle on a blue square", isDecorative: false)
        }
        await gen.postProcess(reply: imageDropReply(), message: imageDropMessage())

        #expect(await recorder.edits.isEmpty)
        let shown = await review.shown
        #expect(shown.count == 1)
        #expect(shown.first?.text == "A white circle on a blue square")
        #expect(shown.first?.filePaths == ["src/pages/index.md"])

        #expect(await review.accept("A circle logo"))
        let edits = await recorder.edits
        #expect(edits.count == 1)
        #expect(edits.first?.value == .object(["name": .string("alt"), "value": .string("A circle logo")]))
    }

    @Test("with a reviewer, a decorative image proposes an empty description and accept sets only alt")
    func reviewerDecorativeProposesEmpty() async {
        let recorder = Recorder()
        let review = HeldReview()
        let gen = makeReviewedGenerator(recorder: recorder, review: review) { _, _ in
            GeneratedAltText(altText: "divider", isDecorative: true)
        }
        await gen.postProcess(reply: imageDropReply(), message: imageDropMessage())

        #expect(await review.shown.first?.text == "")
        #expect(await review.accept(""))
        let edits = await recorder.edits
        #expect(edits.count == 1)
        #expect(edits.first?.value == .object(["name": .string("alt"), "value": .string("")]))
    }

    @Test("with a reviewer, an edit that fails is reported as failed (#2330)")
    func reviewerReportsFailedApply() async {
        let recorder = Recorder()
        let review = HeldReview()
        let gen = makeReviewedGenerator(recorder: recorder, review: review, landed: false) { _, _ in
            GeneratedAltText(altText: "A red door", isDecorative: false)
        }
        await gen.postProcess(reply: imageDropReply(), message: imageDropMessage())

        #expect(await !review.accept("A red door"))
        #expect(await recorder.edits.count == 1)
    }
}
#endif
