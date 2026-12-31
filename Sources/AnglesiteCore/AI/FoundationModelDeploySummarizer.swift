import Foundation

/// Chooses the deploy-failure summarizer for the current platform. Non-gated so `DeployModel`
/// can default its dependency without importing FoundationModels.
public enum DeploySummarizerFactory {
    /// Returns the best summarizer the current platform can build: the on-device
    /// `FoundationModelDeploySummarizer` on Apple platforms, else a no-op that always
    /// yields `nil` so callers degrade to showing the raw log. The branch is compile-time,
    /// mirroring the `canImport` gate below, which is why the return type is the
    /// non-gated `any DeployFailureSummarizing` rather than a concrete type.
    public static func makeDefault() -> any DeployFailureSummarizing {
        #if canImport(FoundationModels)
        return FoundationModelDeploySummarizer()
        #else
        return NoopDeploySummarizer()
        #endif
    }
}

// Gated on canImport: FoundationModels exists only on Apple platforms (cross-platform port
// design §5).
#if canImport(FoundationModels)
import FoundationModels
import os

/// On-device summarizer: runs the failed step's log through the macOS 27 model via guided
/// generation, then maps the result to the non-gated `DeployFailureSummary`. Any failure —
/// including `AssistantError.unavailable` when Apple Intelligence is off — collapses to `nil`
/// so the caller falls back to showing the raw log.
public struct FoundationModelDeploySummarizer: DeployFailureSummarizing {
    private let logger = Logger(subsystem: "dev.anglesite.app", category: "DeployFailureSummarizer")

    /// Creates a summarizer. Stateless — the assistant session is built per `summarize` call,
    /// so one instance can serve every deploy.
    public init() {}

    /// Summarizes a failed publish for a non-expert owner, or returns `nil` on any
    /// failure (Apple Intelligence off, generation error) — the protocol contract
    /// is best-effort, and the caller's raw-log fallback is always available. Failures are
    /// logged rather than thrown so the deploy UI never blocks on summarization.
    public func summarize(_ request: DeployFailureSummaryRequest, siteID: String, siteDirectory: URL) async -> DeployFailureSummary? {
        let context = AssistantContext(siteID: siteID, siteDirectory: siteDirectory)
        do {
            let generated = try await FoundationModelAssistant(tier: .onDevice).generateStructured(
                prompt: Self.prompt(for: request),
                context: context,
                resultType: GeneratedDeployFailureSummary.self
            )
            return DeployFailureSummary(
                summary: generated.summary,
                likelyCause: generated.likelyCause,
                suggestedFix: generated.suggestedFix
            )
        } catch {
            // Don't swallow silently — surface the failure (the caller still degrades to the raw log).
            logger.warning("Deploy-failure summarization failed: \(error, privacy: .public)")
            return nil
        }
    }

    static func prompt(for request: DeployFailureSummaryRequest) -> String {
        var sections = [
            """
            A website deploy to Cloudflare failed. Explain the failure for a non-expert site owner. \
            Be concise and specific to the log below — do not invent details that are not present in \
            the log.

            The step that failed: \(request.step.name).
            Why it failed, in the app's own words: \(request.reason)

            Say in the summary that this step failed. Every earlier step finished, and no later step \
            started, so never name another step as the one that failed. The log below is only from \
            this step. Name a file, page or feature as the cause only if an error in the log names it.

            Prioritize the failing command's actual terminal error — the last "ERROR" line or \
            the reason the process exited non-zero — over earlier informational build warnings \
            that appear before it. If the terminal error does not clearly point to a cause, say \
            you are not certain rather than asserting a specific fix.
            """
        ]
        if let terminalError = DeployLogDigest.terminalError(in: request.log) {
            sections.append("""
            The failing command's terminal error (weight this as the primary cause):
            \(terminalError)
            """)
        }
        sections.append("""
        Log of the step that failed:
        \(request.log)
        """)
        return sections.joined(separator: "\n\n")
    }
}
#endif
