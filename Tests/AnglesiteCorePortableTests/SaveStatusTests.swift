import Testing
import Foundation
@testable import AnglesiteCore

/// `SaveStatus` and `SaveStatusPresenter` (#2289): what the site window's toolbar says about
/// whether the owner's work is saved, and when that changes.
@Suite("SaveStatus")
struct SaveStatusTests {
    private static let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func status(edited: Bool = false, saving: Bool = false, failure: String? = nil) -> SaveStatus {
        SaveStatus(hasUnsavedEdits: edited, isSaving: saving, failure: failure)
    }

    @Test("each input maps to one status, with saving first and failure before edits")
    func mapsInputs() {
        #expect(status() == .saved)
        #expect(status(edited: true) == .edited)
        #expect(status(edited: true, saving: true) == .saving)
        #expect(status(edited: true, failure: "disk full") == .failed(reason: "disk full"))
        #expect(status(edited: true, saving: true, failure: "disk full") == .saving)
    }

    @Test("only a failed save is a problem and offers Try Again")
    func onlyFailureIsAProblem() {
        #expect(SaveStatus.failed(reason: "x").isProblem)
        #expect(SaveStatus.failed(reason: "x").offersRetry)
        for calm in [SaveStatus.saved, .edited, .saving] {
            #expect(!calm.isProblem)
            #expect(!calm.offersRetry)
        }
    }

    @Test("VoiceOver hears failures when they begin, and Saved when it ends work, never typing")
    func announcements() {
        let announce = SaveStatus.shouldAnnounce
        #expect(announce(.edited, .failed(reason: "x")))
        #expect(!announce(.failed(reason: "x"), .failed(reason: "y")))
        #expect(announce(.edited, .saved))
        #expect(announce(.saving, .saved))
        #expect(announce(.failed(reason: "x"), .saved))
        #expect(!announce(.saved, .saved))
        #expect(!announce(.saved, .edited))
        #expect(!announce(.edited, .saving))
    }

    @Test("a save under a second never shows Saving…")
    func quickSaveStaysQuiet() {
        var presenter = SaveStatusPresenter(.edited, at: Self.t0)
        presenter.receive(.saving, at: Self.t0)
        #expect(presenter.displayed == .edited)
        #expect(presenter.nextDeadline == Self.t0.addingTimeInterval(1))
        presenter.receive(.saved, at: Self.t0.addingTimeInterval(0.4))
        #expect(presenter.displayed == .saved)
        #expect(presenter.nextDeadline == nil)
    }

    @Test("a long save shows Saving… after a second and holds it before Saved")
    func longSaveShowsAndHolds() {
        var presenter = SaveStatusPresenter(.saved, at: Self.t0)
        presenter.receive(.saving, at: Self.t0)
        presenter.advance(to: Self.t0.addingTimeInterval(0.9))
        #expect(presenter.displayed == .saved)
        presenter.advance(to: Self.t0.addingTimeInterval(1))
        #expect(presenter.displayed == .saving)
        #expect(presenter.nextDeadline == nil)

        presenter.receive(.saved, at: Self.t0.addingTimeInterval(1.2))
        #expect(presenter.displayed == .saving)
        #expect(presenter.nextDeadline == Self.t0.addingTimeInterval(2))
        presenter.advance(to: Self.t0.addingTimeInterval(2))
        #expect(presenter.displayed == .saved)
        #expect(presenter.nextDeadline == nil)
    }

    @Test("a status that follows a held Saving… shows the latest one")
    func holdShowsLatest() {
        var presenter = SaveStatusPresenter(.saving, at: Self.t0)
        #expect(presenter.displayed == .saving)
        presenter.receive(.saved, at: Self.t0.addingTimeInterval(0.2))
        presenter.receive(.failed(reason: "disk full"), at: Self.t0.addingTimeInterval(0.5))
        #expect(presenter.displayed == .saving)
        presenter.advance(to: Self.t0.addingTimeInterval(1))
        #expect(presenter.displayed == .failed(reason: "disk full"))
    }

    @Test("edits and failures show at once")
    func otherChangesAreImmediate() {
        var presenter = SaveStatusPresenter(.saved, at: Self.t0)
        presenter.receive(.edited, at: Self.t0)
        #expect(presenter.displayed == .edited)
        presenter.receive(.failed(reason: "x"), at: Self.t0)
        #expect(presenter.displayed == .failed(reason: "x"))
        presenter.receive(.saved, at: Self.t0)
        #expect(presenter.displayed == .saved)
    }

    @Test("a second save that starts while Saving… shows keeps showing it")
    func backToBackSaves() {
        var presenter = SaveStatusPresenter(.edited, at: Self.t0)
        presenter.receive(.saving, at: Self.t0)
        presenter.advance(to: Self.t0.addingTimeInterval(1.5))
        #expect(presenter.displayed == .saving)
        presenter.receive(.edited, at: Self.t0.addingTimeInterval(1.6))
        presenter.receive(.saving, at: Self.t0.addingTimeInterval(1.7))
        presenter.advance(to: Self.t0.addingTimeInterval(3))
        #expect(presenter.displayed == .saving)
    }
}
