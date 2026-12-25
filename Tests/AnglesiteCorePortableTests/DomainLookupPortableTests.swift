import Testing
@testable import AnglesiteCore

@Suite("Domain lookup with the system's resolver")
struct DomainLookupPortableTests {
    @Test("resolves a name that needs no network")
    func localhost() async throws {
        #expect(try await SystemDomainResolutionProbe.defaultLookup("localhost"))
    }
}
