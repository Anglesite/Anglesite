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
