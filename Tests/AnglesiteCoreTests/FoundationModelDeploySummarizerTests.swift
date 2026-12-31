import Foundation
import Testing
@testable import AnglesiteCore

// Gated like the type under test: FoundationModels exists only on Apple platforms.
#if canImport(FoundationModels)
@Suite struct FoundationModelDeploySummarizerTests {
    /// The prompt for an upload that failed with `log`.
    private func uploadPrompt(_ log: String) throws -> String {
        FoundationModelDeploySummarizer.prompt(for: try #require(DeployFailureSummaryRequest(
            reason: "cf deploy exited with code 1", exitCode: 1,
            log: [.init(id: 1, timestamp: Date(), source: "deploy:s", stream: .stdout, text: log)], siteID: "s")))
    }

    @Test func promptIncludesTheLog() throws {
        let prompt = try uploadPrompt("✘ [ERROR] Could not resolve \"./x\"")
        #expect(prompt.contains("Could not resolve"))
        #expect(prompt.lowercased().contains("deploy"))
    }

    @Test func promptNamesTheStepThatFailedAndItsReason() throws {
        let prompt = try uploadPrompt("✘ [ERROR] Could not resolve \"./x\"")
        #expect(prompt.contains("The step that failed: \(DeployFailureSummaryRequest.Step.uploading.name)."))
        #expect(prompt.contains("cf deploy exited with code 1"))
        #expect(prompt.contains("never name another step"))
    }

    // Regression coverage for #1855: the prompt must call out the terminal error as the
    // authoritative cause, separate from (and ahead of) the full log's earlier warning noise.
    @Test func promptHighlightsTerminalErrorSeparatelyFromEarlierWarnings() throws {
        let log = """
        [WARN] [glob-loader] The base directory "src/content/members/" does not exist.
        ✘ ERROR  Failed to automatically retrieve account IDs for the logged in user.
        """
        let prompt = try uploadPrompt(log)
        #expect(prompt.contains("terminal error"))
        #expect(prompt.contains("Prioritize"))
        #expect(prompt.contains("Failed to automatically retrieve account IDs"))
    }

    @Test func promptHedgesWhenNoTerminalErrorIsFound() throws {
        let prompt = try uploadPrompt("Publishing to Cloudflare...")
        #expect(prompt.contains("not certain"))
    }
}
#endif

@Suite struct DeploySummarizerFactoryTests {
    @Test func makeDefaultPicksThePlatformsSummarizer() {
        #if canImport(FoundationModels)
        #expect(DeploySummarizerFactory.makeDefault() is FoundationModelDeploySummarizer)
        #else
        #expect(DeploySummarizerFactory.makeDefault() is NoopDeploySummarizer)
        #endif
    }
}
