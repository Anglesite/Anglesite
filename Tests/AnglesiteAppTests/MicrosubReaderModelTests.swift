// Tests/AnglesiteAppTests/MicrosubReaderModelTests.swift
import Testing
import Foundation
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// The Reader's owner-facing failure copy (#2292): a specific alert title, a summary that says
/// what to do, and no Show Details when there is no thrown error to show.
@Suite("MicrosubReaderModel")
@MainActor
struct MicrosubReaderModelTests {
    @Test("signing in before the site has a public URL names the next step and has no details")
    func startSignInWithoutSiteURL() {
        let model = MicrosubReaderModel(secretStore: InMemorySecretStore())

        model.startSignIn()

        #expect(model.errorTitle == "Couldn't Start Sign-In")
        #expect(model.errorMessage == "This site has no known public URL yet. Publish it at least once, then try again.")
        #expect(model.errorMessageDetail == nil)
        #expect(model.signInState == .signedOut)

        model.dismissError()
        #expect(model.errorMessage == nil)
    }
}
