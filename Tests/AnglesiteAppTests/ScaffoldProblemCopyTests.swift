// The New Site / New Community wizards' owner copy for scaffold problems (#2292): every problem
// has a sentence with no tool vocabulary, and the raw detail is gathered for Show Details.
import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

@Suite("ScaffoldProblemCopy")
struct ScaffoldProblemCopyTests {
    /// The words a scaffold detail can hold that must never reach a progress row.
    private static let toolWords = ["git", "scaffold.sh", "wrangler", "THIRD-PARTY", ".site-config", "npm", "Worker"]

    @Test("every problem has owner copy with no tool words", arguments: SiteScaffolder.ScaffoldProblem.allCases)
    func everyProblemIsOwnerPhrased(problem: SiteScaffolder.ScaffoldProblem) {
        let text = ScaffoldProblemCopy.text(for: problem)
        #expect(!text.isEmpty)
        for word in Self.toolWords {
            #expect(!text.localizedCaseInsensitiveContains(word), "\(problem): \(text)")
        }
    }

    @Test("Show Details gathers the detail of every warning and the failure, in order")
    func detailsGatherWarningsAndFailure() {
        let progress: [SiteScaffolder.ScaffoldStep] = [
            .creatingFolder,
            .warning(step: "copyingTemplate", problem: .historyNotStarted, detail: "git init skipped: no git"),
            .applyingTheme,
            .failed(step: "registering", problem: .couldNotAddToList, detail: "recents.json: disk full"),
        ]
        #expect(ScaffoldProblemCopy.details(of: progress) == "git init skipped: no git\n\nrecents.json: disk full")
        #expect(ScaffoldProblemCopy.details(of: [.creatingFolder, .copyingTemplate]) == nil)
    }

    @Test("a registry failure doesn't say nothing was created: the site exists on disk")
    func registryFailureSaysTheSiteExists() {
        let text = ScaffoldProblemCopy.text(for: .couldNotAddToList)
        #expect(text.contains("was created"))
        #expect(!text.contains("Nothing was added"))
    }
}
