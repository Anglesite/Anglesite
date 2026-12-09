import Testing
@testable import AnglesiteCore

@Suite("ContentCreateFailurePhrase")
struct ContentCreateFailurePhraseTests {
    @Test("each kind gives a create-safe sentence, never a path")
    func causes() {
        #expect(ContentCreateFailurePhrase.cause(.alreadyExists)
            == "Something with that name already exists. Give it a different name, then try again.")
        #expect(ContentCreateFailurePhrase.cause(.alreadyExists, field: "slug")
            == "Something with that slug already exists. Give it a different slug, then try again.")
        #expect(ContentCreateFailurePhrase.cause(.other) == "Your other content is unchanged. Try again.")
        // No create returns these today; after a "Couldn’t add" opener only the generic sentence
        // stays true (#2451 review).
        #expect(ContentCreateFailurePhrase.cause(.notFound) == ContentCreateFailurePhrase.cause(.other))
        #expect(ContentCreateFailurePhrase.cause(.savedButNotCommitted) == ContentCreateFailurePhrase.cause(.other))
    }
}
