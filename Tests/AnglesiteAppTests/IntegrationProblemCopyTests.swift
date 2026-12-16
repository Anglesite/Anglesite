import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// `IntegrationProblemCopy` (#2292): the wizard's localized copy for a stopped integration
/// setup. It must stay word for word with `SetupIntegrationArguments.failureReply(for:)`, the
/// English text the chat tool and Siri use (#2465 review).
@Suite("IntegrationProblemCopy")
struct IntegrationProblemCopyTests {
    private static let toolWords = [".site-config", ".astro", "src/", "anchor", "marker", "Source", "anglesite:"]

    @Test("every problem has owner copy with no tool words", arguments: IntegrationScaffolder.SetupProblem.allCases)
    func everyProblemIsOwnerPhrased(problem: IntegrationScaffolder.SetupProblem) {
        let text = IntegrationProblemCopy.text(for: problem)
        #expect(!text.isEmpty)
        for word in Self.toolWords {
            #expect(!text.contains(word), "\(problem): \(text)")
        }
    }

    @Test("the wizard text equals the chat and Siri text in the development language",
          arguments: IntegrationScaffolder.SetupProblem.allCases)
    func matchesTheEnglishReply(problem: IntegrationScaffolder.SetupProblem) {
        // The test host runs in the development language, so `String(localized:)` returns the key.
        #expect(IntegrationProblemCopy.text(for: problem) == SetupIntegrationArguments.failureReply(for: problem))
    }
}
