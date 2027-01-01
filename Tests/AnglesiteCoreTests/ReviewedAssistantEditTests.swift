import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

/// #2318: with a reviewer, the chat's edit tools and the live-page image description wait for the
/// owner. Nothing runs on Dismiss; Use Suggestion runs the change once, with the owner's text.

@Suite("RewriteBlockReply.dismissed")
struct RewriteBlockReplyDismissedTests {
    @Test("dismissed says the block is unchanged")
    func dismissedExplains() {
        #expect(RewriteBlockReply.confirmation(for: .dismissed).contains("unchanged"))
    }
}

#if canImport(FoundationModels)
import FoundationModels

/// Records the edits that would write. A dry run (#2344: the tool asks where the edit lands
/// before it shows the card) gets a preview naming `landsIn`, and is counted apart.
private actor RecordingRouter: EditRouter {
    private let landsIn: String?
    private let dryRunReply: EditReply.Status
    private(set) var received: [EditMessage] = []
    private(set) var dryRuns = 0
    init(landsIn: String? = nil, dryRunReply: EditReply.Status = .preview) {
        self.landsIn = landsIn
        self.dryRunReply = dryRunReply
    }
    func apply(_ message: EditMessage) async -> EditReply {
        if message.dryRun {
            dryRuns += 1
            guard dryRunReply == .preview else {
                return EditReply(id: message.id, status: dryRunReply, message: "matched 2 elements", reason: "ambiguous")
            }
            return EditReply(id: message.id, status: .preview, message: nil, file: landsIn ?? message.path)
        }
        received.append(message)
        return EditReply(id: message.id, status: .applied, message: "ok", file: landsIn ?? message.path)
    }
}

/// A reviewer that answers every proposal the same way and records what it was shown.
private actor ScriptedReviewer {
    enum Answer { case accept(String?), dismiss }
    private let answer: Answer
    private(set) var shown: [AssistantProposal] = []
    init(_ answer: Answer) { self.answer = answer }

    func review(_ proposal: AssistantProposal, _ apply: @Sendable (String) async -> Bool) async -> AssistantProposalOutcome {
        shown.append(proposal)
        switch answer {
        case .dismiss:
            return .dismissed
        case .accept(let edited):
            let text = edited ?? proposal.text
            return await apply(text) ? .applied(text) : .failed
        }
    }

    nonisolated var reviewer: AssistantProposalReviewer {
        { proposal, apply in await self.review(proposal, apply) }
    }
}

@Suite("ApplyEditTool with a reviewer")
struct ApplyEditToolReviewTests {
    private let element: JSONValue = .object(["tag": .string("h1"), "classes": .array([]), "nthChild": .int(1)])
    private let command = GeneratedEditCommand(
        filePath: "src/pages/about.md", selector: "h1", operation: .replaceText,
        value: "About Us", explanation: "rename heading")

    @Test("Dismiss sends nothing to the site and tells the model the page is unchanged")
    func dismissSendsNothing() async throws {
        let router = RecordingRouter()
        let reviewer = ScriptedReviewer(.dismiss)
        let tool = ApplyEditTool(
            bridge: IntentEditBridge(routerProvider: { _ in router }, makeID: { "id" }),
            siteID: "site1", contextSelector: element, reviewer: reviewer.reviewer)

        let out = try await tool.call(arguments: command)

        #expect(await router.received.isEmpty)
        #expect(out.contains("unchanged"))
        let shown = await reviewer.shown
        #expect(shown.count == 1)
        #expect(shown.first?.text == "About Us")
        #expect(shown.first?.filePaths == ["src/pages/about.md"])
        #expect(shown.first?.kind == .pageEdit(.text))
    }

    @Test("Use Suggestion with an edit sends the owner's text, once")
    func acceptSendsEditedText() async throws {
        let router = RecordingRouter()
        let reviewer = ScriptedReviewer(.accept("About Our Bakery"))
        let tool = ApplyEditTool(
            bridge: IntentEditBridge(routerProvider: { _ in router }, makeID: { "id" }),
            siteID: "site1", contextSelector: element, reviewer: reviewer.reviewer)

        let out = try await tool.call(arguments: command)

        let received = await router.received
        #expect(received.count == 1)
        #expect(received.first?.value == .string("About Our Bakery"))
        #expect(out.contains("Applied"))
    }

    @Test("an edit that lands in a component snapshots that file too (#2344)")
    func editInComponentIsSnapshotted() async throws {
        let router = RecordingRouter(landsIn: "src/components/Hero.astro")
        let reviewer = ScriptedReviewer(.dismiss)
        let tool = ApplyEditTool(
            bridge: IntentEditBridge(routerProvider: { _ in router }, makeID: { "id" }),
            siteID: "site1", contextSelector: element, reviewer: reviewer.reviewer)

        _ = try await tool.call(arguments: command)

        #expect(await router.dryRuns == 1)
        #expect(await router.received.isEmpty)
        #expect(await reviewer.shown.first?.filePaths == ["src/pages/about.md", "src/components/Hero.astro"])
    }

    @Test("a dry run that finds several elements shows no card and tells the model (#2358)")
    func ambiguousDryRunShowsNoCard() async throws {
        let router = RecordingRouter(dryRunReply: .ambiguous)
        let reviewer = ScriptedReviewer(.accept(nil))
        let tool = ApplyEditTool(
            bridge: IntentEditBridge(routerProvider: { _ in router }, makeID: { "id" }),
            siteID: "site1", contextSelector: element, reviewer: reviewer.reviewer)

        let out = try await tool.call(arguments: command)

        #expect(await reviewer.shown.isEmpty)
        #expect(await router.received.isEmpty)
        #expect(out.contains("more than one element"))
    }
}

@Suite("RewriteBlockTool with a reviewer")
struct RewriteBlockToolReviewTests {
    private actor Access: WYSIWYGBlockTextAccess {
        private(set) var submitted: [String] = []
        func blockText(_ id: String) async -> String? { "Original paragraph." }
        func submitRewrite(blockId: String, newText: String) async -> Bool {
            submitted.append(newText)
            return true
        }
        func selectedBlockId() async -> String? { nil }
    }

    private struct WritingHelp: WritingHelpAssisting {
        func rewrite(text: String, instruction: String, preamble: String?, siteID: String, siteDirectory: URL) async -> WritingHelpOutcome {
            .rewritten("Punchier paragraph.")
        }
    }

    @Test("Dismiss leaves the block unchanged")
    func dismissLeavesBlock() async throws {
        let access = Access()
        let tool = RewriteBlockTool(
            accessProvider: { access }, writingHelp: WritingHelp(),
            siteID: "s", siteDirectory: URL(fileURLWithPath: "/tmp/site"),
            reviewer: ScriptedReviewer(.dismiss).reviewer)

        let reply = try await tool.call(arguments: .init(blockId: "b1", instruction: "punchier"))

        #expect(await access.submitted.isEmpty)
        #expect(reply == RewriteBlockReply.confirmation(for: .dismissed))
    }

    @Test("Use Suggestion submits the rewrite once")
    func acceptSubmits() async throws {
        let access = Access()
        let tool = RewriteBlockTool(
            accessProvider: { access }, writingHelp: WritingHelp(),
            siteID: "s", siteDirectory: URL(fileURLWithPath: "/tmp/site"),
            reviewer: ScriptedReviewer(.accept(nil)).reviewer)

        let reply = try await tool.call(arguments: .init(blockId: "b1", instruction: "punchier"))

        #expect(await access.submitted == ["Punchier paragraph."])
        #expect(reply == RewriteBlockReply.confirmation(for: .success))
    }
}

// MARK: - #2330: the tools that used to change the site directly

private func makeTempSite() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

@Suite("SetupThemeTool with a reviewer")
struct SetupThemeToolReviewTests {
    private let catalog = ThemeCatalog(themes: [
        Theme(id: "warm", name: "Warm", blurb: "Soft and friendly.", swatch: [], cssVars: ["--color-primary": "#aa3300"]),
    ])

    private func makeSite() throws -> URL {
        let root = try makeTempSite()
        let styles = root.appendingPathComponent("src/styles")
        try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
        try ":root {\n  --color-primary: #000000;\n}\n".write(
            to: styles.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)
        return root
    }

    @Test("Dismiss leaves the stylesheet unchanged")
    func dismissLeavesSite() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let reviewer = ScriptedReviewer(.dismiss)
        let tool = SetupThemeTool(
            request: ThemeRequest(catalog: catalog, finder: nil, sourceDirectory: root), sourceDirectory: root,
            reviewer: reviewer.reviewer)

        let reply = try await tool.call(arguments: .init(look: "warm"))

        #expect(reply == AssistantProposalReply.themeDismissed)
        let css = try String(contentsOf: root.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(!css.contains("#aa3300"))
        let shown = await reviewer.shown
        #expect(shown.first?.kind == .theme(name: "Warm"))
        #expect(shown.first?.filePaths.contains("src/styles/global.css") == true)
    }

    @Test("Use Suggestion applies the theme")
    func acceptApplies() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let tool = SetupThemeTool(
            request: ThemeRequest(catalog: catalog, finder: nil, sourceDirectory: root), sourceDirectory: root,
            reviewer: ScriptedReviewer(.accept(nil)).reviewer)

        let reply = try await tool.call(arguments: .init(look: "warm"))

        #expect(reply.contains("Warm"))
        let css = try String(contentsOf: root.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(css.contains("#aa3300"))
    }

    /// Committed by the time the reviewer hears the theme landed: that is when the undo step is
    /// made, and undoing a file the theme created needs the file in the site's history.
    @Test("an applied theme is committed, with and without a reviewer (#2679)", arguments: [true, false])
    func applyCommits(reviewed: Bool) async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        try CommittedFiles.start(in: root)
        let tool = SetupThemeTool(
            request: ThemeRequest(catalog: catalog, finder: nil, sourceDirectory: root), sourceDirectory: root,
            reviewer: reviewed ? ScriptedReviewer(.accept(nil)).reviewer : nil)

        _ = try await tool.call(arguments: .init(look: "warm"))

        #expect(try CommittedFiles.contents(of: "src/styles/global.css", in: root).contains("#aa3300"))
        #expect(try CommittedFiles.uncommitted(in: root) == "")
    }
}

@Suite("SetupIntegrationTool with a reviewer")
struct SetupIntegrationToolReviewTests {
    private actor Service: IntegrationOperationsService {
        private(set) var applied = 0
        private(set) var planned = 0
        /// When true, every plan after the first also creates a file (the site changed).
        private let laterPlansGrow: Bool
        init(laterPlansGrow: Bool = false) { self.laterPlansGrow = laterPlansGrow }
        nonisolated func descriptors() -> [IntegrationDescriptor] { IntegrationCatalog.all }
        func plan(integrationID: IntegrationID, answers: Answers, siteID: String) async -> Result<OperationPlan, IntegrationError> {
            planned += 1
            var steps: [PlannedStep] = [.addCSP(["x"])]
            if laterPlansGrow, planned > 1 { steps.append(.createFile(relativePath: "src/components/New.astro", contents: "")) }
            return .success(OperationPlan(integrationID: integrationID, steps: steps, warnings: [PlanWarning("Check your inbox.")]))
        }
        func apply(_ plan: OperationPlan, siteID: String) async -> IntegrationScaffolder.SetupStep {
            applied += 1
            return .done(integrationID: plan.integrationID.rawValue)
        }
    }

    @Test("a ready plan waits for the owner even without apply: true; Dismiss applies nothing")
    func dismissAppliesNothing() async throws {
        let service = Service()
        let reviewer = ScriptedReviewer(.dismiss)
        let tool = SetupIntegrationTool(service: service, siteID: "s", reviewer: reviewer.reviewer)

        let reply = try await tool.call(arguments: .init(integrationType: "giscus", provider: nil, config: nil, apply: nil))

        #expect(reply == AssistantProposalReply.integrationDismissed)
        #expect(await service.applied == 0)
        let shown = await reviewer.shown
        // Only the owner-worded warnings are shown, never the file steps. The files the plan
        // writes are snapshotted for ⌘Z (#2344): the security-policy step writes `.site-config`.
        #expect(shown.first?.text == "Check your inbox.")
        #expect(shown.first?.filePaths == [".site-config"])
    }

    @Test("Use Suggestion applies the plan once")
    func acceptAppliesOnce() async throws {
        let service = Service()
        let tool = SetupIntegrationTool(service: service, siteID: "s", reviewer: ScriptedReviewer(.accept(nil)).reviewer)

        let reply = try await tool.call(arguments: .init(integrationType: "giscus", provider: nil, config: nil, apply: true))

        #expect(await service.applied == 1)
        // Planned again inside the accept, so a Try Again never runs a plan the site has outgrown.
        #expect(await service.planned == 2)
        #expect(reply.hasPrefix("Set up"))
    }

    @Test("a re-plan that writes files the card didn't cover applies nothing (#2356 review)")
    func grownPlanRefused() async throws {
        let service = Service(laterPlansGrow: true)
        let tool = SetupIntegrationTool(service: service, siteID: "s", reviewer: ScriptedReviewer(.accept(nil)).reviewer)

        let reply = try await tool.call(arguments: .init(integrationType: "giscus", provider: nil, config: nil, apply: nil))

        #expect(await service.applied == 0)
        #expect(reply == SetupIntegrationArguments.siteChangedReply)
    }
}

@Suite("SaveSyndicationTool with a reviewer")
struct SaveSyndicationToolReviewTests {
    private func makeSite() throws -> URL {
        let root = try makeTempSite()
        let blog = root.appendingPathComponent("src/content/blog")
        try FileManager.default.createDirectory(at: blog, withIntermediateDirectories: true)
        try "---\ntitle: Hello\n---\nBody\n".write(
            to: blog.appendingPathComponent("hello.md"), atomically: true, encoding: .utf8)
        return root
    }

    @Test("Dismiss leaves the post unchanged")
    func dismissLeavesPost() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let reviewer = ScriptedReviewer(.dismiss)
        let tool = SaveSyndicationTool(siteDirectory: root, reviewer: reviewer.reviewer)

        let reply = try await tool.call(arguments: .init(slug: "hello", urls: "https://a.example, https://b.example"))

        #expect(reply == AssistantProposalReply.syndicationDismissed)
        let post = try String(contentsOf: root.appendingPathComponent("src/content/blog/hello.md"), encoding: .utf8)
        #expect(!post.contains("a.example"))
        let shown = await reviewer.shown
        #expect(shown.first?.kind == .syndication(postTitle: "Hello"))
        #expect(shown.first?.text == "https://a.example\nhttps://b.example")
        #expect(shown.first?.filePaths == ["src/content/blog/hello.md"])
    }

    @Test("Use Suggestion records the owner's edited links")
    func acceptRecordsEditedLinks() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let tool = SaveSyndicationTool(
            siteDirectory: root, reviewer: ScriptedReviewer(.accept("https://c.example\nhttps://d.example")).reviewer)

        let reply = try await tool.call(arguments: .init(slug: "hello", urls: "https://a.example"))

        #expect(reply.hasPrefix("Recorded 2"))
        let post = try String(contentsOf: root.appendingPathComponent("src/content/blog/hello.md"), encoding: .utf8)
        #expect(post.contains("https://c.example"))
        #expect(post.contains("https://d.example"))
        #expect(!post.contains("a.example"))
    }

    @Test("a line that isn't a web link is left out")
    func dropsNonLinks() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let tool = SaveSyndicationTool(
            siteDirectory: root, reviewer: ScriptedReviewer(.accept("https://c.example\nc.example typo\njavascript:alert(1)")).reviewer)

        let reply = try await tool.call(arguments: .init(slug: "hello", urls: "https://a.example"))

        #expect(reply.hasPrefix("Recorded 1"))
        let post = try String(contentsOf: root.appendingPathComponent("src/content/blog/hello.md"), encoding: .utf8)
        #expect(!post.contains("typo"))
        #expect(!post.contains("javascript"))
    }
}
#endif
