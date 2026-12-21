// Tests/AnglesiteIOSTests/ComposerDraftValueTests.swift
import Testing
import Foundation
@testable import AnglesiteIOS
@testable import AnglesiteCore

/// The persisted `ComposerDraft.Value` must keep an optional flag's three states apart across a
/// save and restore: an unset `typography` (site default) must not come back as `false` (#2566).
@Suite("ComposerDraft.Value")
struct ComposerDraftValueTests {
    @Test("an optional flag survives a JSON round trip in all three states")
    func optionalFlagRoundTrips() throws {
        for state: Bool? in [nil, true, false] {
            let value = ComposerDraft.Value(.optionalFlag(state))
            let data = try JSONEncoder().encode(value)
            let decoded = try JSONDecoder().decode(ComposerDraft.Value.self, from: data)
            #expect(decoded == value)
            #expect(decoded.fieldValue == .optionalFlag(state))
        }
    }
}
