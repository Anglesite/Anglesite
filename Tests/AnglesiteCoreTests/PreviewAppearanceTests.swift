import Testing
@testable import AnglesiteCore

struct PreviewAppearanceTests {
    @Test("System comes first, then Light and Dark")
    func order() {
        #expect(PreviewAppearance.allCases == [.system, .light, .dark])
    }

    @Test("each mode has its own symbol, so the toolbar shows which one is in use")
    func symbolsAreDistinct() {
        #expect(Set(PreviewAppearance.allCases.map(\.systemImage)).count == PreviewAppearance.allCases.count)
    }
}
