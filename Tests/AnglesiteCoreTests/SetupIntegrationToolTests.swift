// Tests/AnglesiteCoreTests/SetupIntegrationToolTests.swift
import Testing
@testable import AnglesiteCore

@Suite struct SetupIntegrationToolTests {
    @Test func parsesConfigString() {
        let a = SetupIntegrationArguments.parseConfig("username=jane, style=inline ,empty=")
        #expect(a["username"] == "jane")
        #expect(a["style"] == "inline")
        #expect(a["empty"] == "")
    }

    @Test func mapsIntegrationTypeToID() {
        #expect(SetupIntegrationArguments.id(for: "booking") == .booking)
        #expect(SetupIntegrationArguments.id(for: "Comments") == nil)  // only exact ids
    }

    @Test func describesMissingFieldAsPrompt() {
        // Given a planner failure, the tool turns it into a user-facing re-prompt string.
        let s = SetupIntegrationArguments.reply(for: .failure(.missingRequiredField(key: "username")),
                                                descriptor: IntegrationCatalog.descriptor(for: .booking))
        #expect(s.contains("Username"))
    }

    @Test func providerQuestionNamesOtherServicesLast() {
        let contact = SetupIntegrationArguments.reply(for: .failure(.providerRequired),
                                                      descriptor: IntegrationCatalog.descriptor(for: .contact))
        #expect(contact.hasSuffix("Options: Your site (Cloudflare), Plain email link. Other services: Formspree."))
        let booking = SetupIntegrationArguments.reply(for: .failure(.providerRequired),
                                                      descriptor: IntegrationCatalog.descriptor(for: .booking))
        #expect(booking.hasSuffix("Options: Cal.com, Calendly."))
    }

    @Test func describesDuplicateLineAsAlreadyThere() {
        let s = SetupIntegrationArguments.reply(for: .failure(.duplicateLine(file: "public/_redirects")),
                                                descriptor: IntegrationCatalog.descriptor(for: .redirects))
        #expect(s.contains("already there"))
    }

    @Test func describesPlanAsConfirmation() {
        let plan = OperationPlan(integrationID: .giscus, steps: [.addCSP(["giscus.app"])], warnings: [])
        let s = SetupIntegrationArguments.reply(for: .success(plan),
                                                descriptor: IntegrationCatalog.descriptor(for: .giscus))
        #expect(s.contains("Allow 1 domain"))
        #expect(s.lowercased().contains("confirm") || s.lowercased().contains("apply"))
    }

    @Test func applyReplyMapsDoneToSuccessString() {
        let s = SetupIntegrationArguments.applyReply(for: .done(integrationID: "booking"))
        #expect(s == "Set up booking.")
    }

    @Test func applyReplyMapsFailedToOwnerCopyWithoutTheDetail() {
        let s = SetupIntegrationArguments.applyReply(
            for: .failed(step: "configuring", problem: .couldNotSaveSettings, detail: ".site-config: disk full"))
        #expect(s == SetupIntegrationArguments.failureReply(for: .couldNotSaveSettings))
        #expect(!s.contains("disk full"))
        #expect(!s.contains(".site-config"))
    }

    @Test(arguments: IntegrationScaffolder.SetupProblem.allCases)
    func everyFailureReplyNamesNoFileOrTool(problem: IntegrationScaffolder.SetupProblem) {
        let s = SetupIntegrationArguments.failureReply(for: problem)
        #expect(!s.isEmpty)
        for word in [".site-config", ".astro", "src/", "anchor", "marker", "Source"] {
            #expect(!s.contains(word), "\(problem): \(s)")
        }
    }

    @Test func aMissingPlaceSaysNothingChangedAndUndoComesBeforeARetry() {
        // A plain retry fails the same way, so the retry must follow the undo step.
        let s = SetupIntegrationArguments.failureReply(for: .placeNotFound)
        #expect(s.contains("didn't change anything"))
        let undo = s.range(of: "Undo that edit")
        let retry = s.range(of: "try again", options: .caseInsensitive)
        #expect(undo != nil && retry != nil && undo!.lowerBound < retry!.lowerBound)
        #expect(s.components(separatedBy: "ry again").count == 2, "exactly one retry, after the undo: \(s)")
    }
}
