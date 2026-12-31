import Foundation
import Testing
@testable import AnglesiteCore

@Suite struct DeployFailureSummaryTests {
    @Test func noopSummarizerReturnsNil() async throws {
        let request = try #require(DeployFailureSummaryRequest(
            reason: "npm run build failed (exit 1)", exitCode: 1,
            log: [.init(id: 1, timestamp: Date(), source: "deploy:s:build", stream: .stderr, text: "[ERROR] anything")],
            siteID: "s"))
        let result = await NoopDeploySummarizer().summarize(
            request, siteID: "s", siteDirectory: URL(fileURLWithPath: "/tmp/s"))
        #expect(result == nil)
    }

    @Test func valueIsEquatable() {
        let a = DeployFailureSummary(summary: "s", likelyCause: "c", suggestedFix: "f")
        let b = DeployFailureSummary(summary: "s", likelyCause: "c", suggestedFix: "f")
        #expect(a == b)
    }
}
