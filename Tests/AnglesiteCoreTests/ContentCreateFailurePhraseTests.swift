import Testing
@testable import AnglesiteCore

@Suite("ContentCreateFailurePhrase")
struct ContentCreateFailurePhraseTests {
    @Test("each kind gives a sentence with a next step or a fact, never a path")
    func causes() {
        #expect(ContentCreateFailurePhrase.cause(.alreadyExists)
            == "Something with that name already exists. Give it a different name, then try again.")
        #expect(ContentCreateFailurePhrase.cause(.notFound) == "The item is no longer in your site.")
        #expect(ContentCreateFailurePhrase.cause(.savedButNotCommitted).hasSuffix("Try again in a moment."))
        #expect(ContentCreateFailurePhrase.cause(.other) == "Your other content is unchanged. Try again.")
    }
}
