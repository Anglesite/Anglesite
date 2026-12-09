import Foundation
import Testing
@testable import AnglesiteCore

/// #2344: which files a reviewed assistant change snapshots for ⌘Z, and the tool descriptions
/// that drop the chat confirm step once the suggestion card is the confirmation.
@Suite("Assistant review paths and descriptions")
struct AssistantReviewPathsTests {
    // MARK: - Edit target (item 3)

    @Test("an edit that lands in a component snapshots that file too")
    func editInAnotherFile() {
        let preview = EditReply(id: "1", status: .preview, message: nil, file: "src/components/Hero.astro")
        #expect(ApplyEditSnapshot.paths(named: "src/pages/index.astro", preview: preview)
            == ["src/pages/index.astro", "src/components/Hero.astro"])
    }

    @Test("an edit in the named file, or a dry run that fails, snapshots only the named file")
    func editInNamedFile() {
        let same = EditReply(id: "1", status: .preview, message: nil, file: "src/pages/index.astro")
        let noFile = EditReply(id: "2", status: .preview, message: nil)
        let failed = EditReply(id: "3", status: .failed, message: "no match", file: "src/components/Hero.astro")
        for preview in [same, noFile, failed] {
            #expect(ApplyEditSnapshot.paths(named: "src/pages/index.astro", preview: preview) == ["src/pages/index.astro"])
        }
    }

    @Test("a dry-run file that is not relative to Source keeps the named file's snapshot")
    func unsafeTargetDropped() {
        for target in ["/workspace/src/components/Hero.astro", "../outside.astro", "src/../../x.astro"] {
            let preview = EditReply(id: "1", status: .preview, message: nil, file: target)
            #expect(ApplyEditSnapshot.paths(named: "src/pages/index.astro", preview: preview) == ["src/pages/index.astro"])
        }
    }

    // MARK: - Dry-run refusal (#2358)

    @Test("an ambiguous or refused dry run shows no card; an unexplained failure still does")
    func dryRunRefusal() {
        let replace = EditMessage.Op.replaceText
        #expect(ApplyEditSnapshot.refuses(EditReply(id: "1", status: .ambiguous, message: "2 matches"), op: replace))
        #expect(ApplyEditSnapshot.refuses(
            EditReply(id: "2", status: .failed, message: "not found", reason: "no-match"), op: replace))
        #expect(!ApplyEditSnapshot.refuses(EditReply(id: "3", status: .failed, message: "timed out"), op: replace))
        #expect(!ApplyEditSnapshot.refuses(EditReply(id: "4", status: .preview, message: nil), op: replace))
        // The site reads an instruction only when it applies it, so its card always shows.
        #expect(!ApplyEditSnapshot.refuses(
            EditReply(id: "5", status: .ambiguous, message: nil), op: EditMessage.Op.applyInstruction))
    }

    @Test("only refusals the real edit would also give hide the card (#2398)",
          arguments: ["no-match", "ambiguous", "dynamic-expression", "parse-failed"])
    func refusingReason(reason: String) {
        let reply = EditReply(id: "1", status: .failed, message: "x", reason: reason)
        for op in [EditMessage.Op.replaceText, EditMessage.Op.replaceAttr] {
            #expect(ApplyEditSnapshot.refuses(reply, op: op))
        }
    }

    @Test("other refusals keep the card (#2398)",
          arguments: ["not-implemented", "needs-agent", "write-failed", "internal-error", "invalid-input", "stale"])
    func keepingReason(reason: String) {
        let reply = EditReply(id: "1", status: .failed, message: "x", reason: reason)
        #expect(!ApplyEditSnapshot.refuses(reply, op: EditMessage.Op.replaceText))
        // #2407: the card that stays warns that the change may not work as written.
        #expect(ApplyEditSnapshot.mayNotApply(reply, op: EditMessage.Op.replaceText))
    }

    @Test("only a dry-run failure with a reason the card keeps gets the warning (#2407)")
    func mayNotApply() {
        let replace = EditMessage.Op.replaceText
        // The dry run cleared it, or couldn't check (no reason): no warning.
        #expect(!ApplyEditSnapshot.mayNotApply(EditReply(id: "1", status: .preview, message: nil), op: replace))
        #expect(!ApplyEditSnapshot.mayNotApply(EditReply(id: "2", status: .failed, message: "timed out"), op: replace))
        // A refusal hides the card, so there is nothing to warn on.
        #expect(!ApplyEditSnapshot.mayNotApply(
            EditReply(id: "3", status: .failed, message: "x", reason: "no-match"), op: replace))
        // An op with no dry run never warns, whatever reply reaches it.
        #expect(!ApplyEditSnapshot.mayNotApply(
            EditReply(id: "4", status: .failed, message: "x", reason: "stale"), op: EditMessage.Op.applyInstruction))
        // Tagging the proposal with its chat turn keeps the warning.
        #expect(AssistantProposal(kind: .pageEdit(.text), text: "x", mayNotApply: true)
            .tagged(chatTurn: UUID()).mayNotApply)
    }

    @Test("an image edit is refused before it is sent; other edits go ahead (#2407)")
    func refusalBeforeSending() {
        #expect(ApplyEditSnapshot.refusalBeforeSending(op: EditMessage.Op.replaceImageSrc) != nil)
        for op in [EditMessage.Op.replaceText, EditMessage.Op.replaceAttr, EditMessage.Op.applyInstruction] {
            #expect(ApplyEditSnapshot.refusalBeforeSending(op: op) == nil)
        }
    }

    @Test("the sidecar can't preview an image edit or an instruction, so no dry run is sent (#2398)")
    func dryRunSupport() {
        #expect(ApplyEditSnapshot.canDryRun(op: EditMessage.Op.replaceText))
        #expect(ApplyEditSnapshot.canDryRun(op: EditMessage.Op.replaceAttr))
        #expect(!ApplyEditSnapshot.canDryRun(op: EditMessage.Op.replaceImageSrc))
        #expect(!ApplyEditSnapshot.canDryRun(op: EditMessage.Op.applyInstruction))
        // Allow-list: an op the sidecar isn't checked for gets no dry run (#2403 review).
        #expect(!ApplyEditSnapshot.canDryRun(op: "insert-image"))
        #expect(!ApplyEditSnapshot.canDryRun(op: "extract-component"))
        // Even an image edit's "no match" (it can't come from a dry run) never hides a card.
        #expect(!ApplyEditSnapshot.refuses(
            EditReply(id: "1", status: .failed, message: "x", reason: "no-match"), op: EditMessage.Op.replaceImageSrc))
    }

    // MARK: - Integration files (item 4)

    @Test("an integration plan names every file it writes, once, with config steps as .site-config")
    func integrationPlanPaths() {
        let plan = OperationPlan(
            integrationID: .giscus,
            steps: [
                .createFile(relativePath: "src/components/Comments.astro", contents: ""),
                .upsertConfig([ConfigKV(key: "GISCUS_REPO", value: "a/b")]),
                .injectAnchor(relativeFile: "src/layouts/Post.astro", anchor: "comments", id: "giscus",
                              snippet: "<Comments />", style: .html),
                .addCSP(["giscus.app"]),
                .appendLine(relativePath: "public/_headers", line: "x"),
            ],
            warnings: [])
        #expect(plan.writtenRelativePaths == [
            "src/components/Comments.astro", ".site-config", "src/layouts/Post.astro", "public/_headers",
        ])
    }

    // MARK: - Descriptions (item 1)

    @Test("with a reviewer, the tool descriptions drop the confirm step")
    func reviewedDescriptions() {
        for reviewed in [
            SetupIntegrationArguments.toolDescription(reviewed: true),
            PlanSocialMediaReply.toolDescription(reviewed: true),
        ] {
            #expect(reviewed.contains("don't ask them to confirm"))
            #expect(!reviewed.contains("to confirm before"))
        }
        #expect(SetupIntegrationArguments.toolDescription(reviewed: false).contains("Returns a plan to confirm before applying."))
        #expect(PlanSocialMediaReply.toolDescription(reviewed: false).contains("Returns a preview to confirm before saving."))
    }
}
