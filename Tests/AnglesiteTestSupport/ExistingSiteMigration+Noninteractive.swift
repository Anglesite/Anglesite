import AnglesiteCore
import Foundation

extension ExistingSiteMigration {
    /// Updates a site as when its window opens, with Preserve as the answer to the one question for
    /// the owner (`security.txt`).
    @discardableResult
    public static func runNoninteractively(
        sourceDirectory: URL,
        configDirectory: URL,
        templateDirectory: URL?,
        source: String,
        logCenter: LogCenter = .shared,
        gitCommitBatch: (@Sendable (URL, [String], String) async -> String?)? = nil
    ) async -> Report {
        await run(
            sourceDirectory: sourceDirectory, configDirectory: configDirectory, templateDirectory: templateDirectory,
            securityTxtDecision: { .preserve }, source: source, logCenter: logCenter, gitCommitBatch: gitCommitBatch)
    }
}
