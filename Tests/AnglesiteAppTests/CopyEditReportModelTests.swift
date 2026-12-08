import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// Regression coverage for a PR #1980 review finding: `ModelTierNoticeView` was gated only on
/// `CopyEditReportModel.unavailable` (the pre-6.4-toolchain case), not on Apple Intelligence going
/// unavailable *at runtime* — which the model itself already surfaces via
/// `report?.unavailableMessage`. `showsModelTierBadge` is the fix: it folds in both signals.
@Suite struct CopyEditReportModelTests {
    private struct StubAuditor: CopyEditAuditing {
        let report: CopyEditReport
        func audit(chunks: [ContentChunk], preamble: String?, siteID: String, siteDirectory: URL) async -> CopyEditReport {
            report
        }
    }

    private func makeConventionsStore() -> ProjectConventionsStore {
        ProjectConventionsStore(configDirectory: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString))
    }

    @MainActor
    @Test("badge is hidden when the toolchain has no auditor at all")
    func hiddenWhenCompileTimeUnavailable() {
        let model = CopyEditReportModel(
            siteID: "s", sourceDirectory: URL(fileURLWithPath: "/tmp"),
            conventionsStore: makeConventionsStore(), auditor: nil)
        #expect(model.unavailable)
        #expect(!model.showsModelTierBadge)
    }

    @MainActor
    @Test("badge shows once a report with findings comes back")
    func showsWhenReportIsUsable() async {
        let report = CopyEditReport(findings: [], auditedCount: 1, skippedRoutes: [])
        let model = CopyEditReportModel(
            siteID: "s", sourceDirectory: URL(fileURLWithPath: "/tmp"),
            conventionsStore: makeConventionsStore(), auditor: StubAuditor(report: report))
        #expect(!model.unavailable)
        await model.run()
        #expect(model.showsModelTierBadge)
    }

    @MainActor
    @Test("badge is hidden when Apple Intelligence is unavailable at runtime")
    func hiddenWhenRuntimeUnavailable() async {
        // `auditor != nil` (a 6.4+ toolchain) but the audit stopped because Apple Intelligence
        // itself was off — the exact case the review finding named.
        let report = CopyEditReport(
            findings: [], auditedCount: 0, skippedRoutes: [],
            unavailableMessage: ContentHelpDialogs.assistantUnavailable(feature: "Copy review"))
        let model = CopyEditReportModel(
            siteID: "s", sourceDirectory: URL(fileURLWithPath: "/tmp"),
            conventionsStore: makeConventionsStore(), auditor: StubAuditor(report: report))
        #expect(!model.unavailable)
        await model.run()
        #expect(model.report?.unavailableMessage != nil)
        #expect(!model.showsModelTierBadge)
    }

    @MainActor
    @Test("badge shows before a report has arrived (nothing contradicts it yet)")
    func showsBeforeReportArrives() {
        let report = CopyEditReport(findings: [], auditedCount: 0, skippedRoutes: [])
        let model = CopyEditReportModel(
            siteID: "s", sourceDirectory: URL(fileURLWithPath: "/tmp"),
            conventionsStore: makeConventionsStore(), auditor: StubAuditor(report: report))
        #expect(model.report == nil)
        #expect(model.showsModelTierBadge)
    }

    // MARK: - Failures (#2292): owner copy in the alert, raw error under Show Details

    private func makeFinding(excerpt: String) -> CopyFinding {
        CopyFinding(id: "f1", route: "/", title: nil, filePath: "src/pages/index.md", category: "clarity",
                    severity: .high, excerpt: excerpt, issue: "Unclear.", suggestedRewrite: "Clear text.")
    }

    private func makeSite(contents: String?) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("CopyEditReportModelTests-\(UUID().uuidString)")
        let pages = root.appendingPathComponent("src/pages")
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        if let contents {
            try contents.write(to: pages.appendingPathComponent("index.md"), atomically: true, encoding: .utf8)
        }
        return root
    }

    @MainActor
    @Test("an excerpt that changed since the review says the page is unchanged, with no details")
    func applyExcerptChanged() throws {
        let root = try makeSite(contents: "Hello world.")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = CopyEditReportModel(siteID: "s", sourceDirectory: root,
                                        conventionsStore: makeConventionsStore(), auditor: nil)

        model.apply(makeFinding(excerpt: "Goodbye world."))

        #expect(model.errorTitle == "Rewrite No Longer Fits")
        #expect(model.errorMessage == "The page text changed after the review, so this rewrite no longer fits. Your page is unchanged. Click Copy Rewrite and paste it in yourself, or click Done and choose Website ▸ Assistant ▸ Review Copy… for a new review.")
        #expect(model.errorMessageDetail == nil)
        #expect(try String(contentsOf: root.appendingPathComponent("src/pages/index.md"), encoding: .utf8) == "Hello world.")
    }

    @MainActor
    @Test("a page that can't be read keeps the path under Show Details only")
    func applyReadFailure() throws {
        let root = try makeSite(contents: nil)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = CopyEditReportModel(siteID: "s", sourceDirectory: root,
                                        conventionsStore: makeConventionsStore(), auditor: nil)

        model.apply(makeFinding(excerpt: "Hello world."))

        #expect(model.errorTitle == "Couldn't Apply the Rewrite")
        #expect(model.errorMessage == "Anglesite couldn't apply this rewrite. Your page is unchanged. Try again, or click Copy Rewrite and paste it in yourself.")
        #expect(model.errorMessage?.contains("index.md") == false)
        #expect(model.errorMessageDetail?.isEmpty == false)
        #expect(!model.appliedFindingIDs.contains("f1"))

        model.dismissError()
        #expect(model.errorMessage == nil)
        #expect(model.errorMessageDetail == nil)
    }

    @Test("the open-annotation limit names the limit and the way out")
    func annotationLimitCopy() {
        let failure = CopyEditFailure.annotationFailed(AnnotationStore.AnnotationStoreError.limitReached(50))
        #expect(failure.summary == "You already have 50 open annotations, the most Anglesite keeps. Your other annotations are kept. Click Resolve on some of them in the chat, then try again.")
        #expect(failure.detail?.isEmpty == false)
    }

    @Test("any other annotation failure says the other annotations are kept")
    func annotationOtherCopy() {
        let failure = CopyEditFailure.annotationFailed(CocoaError(.fileWriteNoPermission))
        #expect(failure.summary == "Anglesite couldn't save the annotation. Your other annotations are kept. Try again.")
        #expect(failure.detail?.isEmpty == false)
    }
}
