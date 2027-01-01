// Tests/AnglesiteCoreTests/IntegrationWizardModelTests.swift
import Testing
import Foundation
@testable import AnglesiteCore

@MainActor @Suite struct IntegrationWizardModelTests {
    /// Fake service: returns a fixed plan and terminal step without touching disk.
    struct FakeService: IntegrationOperationsService {
        func descriptors() -> [IntegrationDescriptor] { IntegrationCatalog.all }
        func plan(integrationID: IntegrationID, answers: Answers, siteID: String) async -> Result<OperationPlan, IntegrationError> {
            .success(OperationPlan(integrationID: integrationID, steps: [.addCSP(["x.com"])], warnings: []))
        }
        func apply(_ plan: OperationPlan, siteID: String) async -> IntegrationScaffolder.SetupStep {
            .done(integrationID: plan.integrationID.rawValue)
        }
    }

    @Test func visibleFieldsHonorConditions() {
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.selectedID = .booking
        m.answers = ["provider": "cal", "style": "inline"]
        #expect(!m.visibleFields.contains { $0.key == "buttonText" })  // floating-only
        m.answers["style"] = "floating"
        #expect(m.visibleFields.contains { $0.key == "buttonText" })
    }

    @Test func advanceToReviewComputesPlan() async {
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.selectedID = .booking
        m.step = .fields
        m.answers = ["provider": "cal", "username": "jane", "style": "inline"]
        await m.advance()  // fields -> review
        #expect(m.step == .review)
        #expect(m.plan != nil)
    }

    @Test func applyRecordsTerminalStep() async {
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.selectedID = .giscus
        m.plan = OperationPlan(integrationID: .giscus, steps: [], warnings: [])
        await m.apply()
        #expect(m.progress.contains(.done(integrationID: "giscus")))
    }

    @Test func advanceSurfacesPlanFailure() async {
        struct FailingService: IntegrationOperationsService {
            func descriptors() -> [IntegrationDescriptor] { IntegrationCatalog.all }
            func plan(integrationID: IntegrationID, answers: Answers, siteID: String) async -> Result<OperationPlan, IntegrationError> {
                .failure(.missingRequiredField(key: "username"))
            }
            func apply(_ plan: OperationPlan, siteID: String) async -> IntegrationScaffolder.SetupStep {
                .done(integrationID: plan.integrationID.rawValue)
            }
        }
        let m = IntegrationWizardModel(service: FailingService(), siteID: "s")
        m.selectedID = .booking
        m.step = .fields
        await m.advance()  // fields -> review (plan fails)
        #expect(m.step == .review)
        #expect(m.plan == nil)
        #expect(m.planError != nil)
    }

    /// Advancing to review with a service that fails planning must leave `plan == nil`,
    /// proving no stale success survives the cleared-then-refailed path.
    @Test func advanceClearsStalePlanBeforeRecomputing() async {
        struct FailingService: IntegrationOperationsService {
            func descriptors() -> [IntegrationDescriptor] { IntegrationCatalog.all }
            func plan(integrationID: IntegrationID, answers: Answers, siteID: String) async -> Result<OperationPlan, IntegrationError> {
                .failure(.siteNotFound)
            }
            func apply(_ plan: OperationPlan, siteID: String) async -> IntegrationScaffolder.SetupStep {
                .done(integrationID: plan.integrationID.rawValue)
            }
        }
        let m = IntegrationWizardModel(service: FailingService(), siteID: "s")
        m.selectedID = .booking
        m.step = .fields
        // Seed a stale success plan to prove it gets cleared.
        m.plan = OperationPlan(integrationID: .booking, steps: [], warnings: [])
        await m.advance()  // advance to review; plan() fails → plan must be nil
        #expect(m.plan == nil, "Stale plan must not survive a failed re-plan")
        #expect(m.planError != nil)
    }

    @Test func backSkipsProviderStepForProviderlessIntegration() {
        // giscus has no providers; advance() skips pickProvider going forward, so back() out of
        // .fields must hop straight to .pickIntegration — never stranding on an empty .pickProvider.
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.selectedID = .giscus
        m.step = .fields
        m.back()
        #expect(m.step == .pickIntegration)
    }

    @Test func backGoesToProviderStepForProviderBackedIntegration() {
        // booking HAS providers; backing out of .fields lands on .pickProvider as usual.
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.selectedID = .booking
        m.step = .fields
        m.back()
        #expect(m.step == .pickProvider)
    }

    @Test func contactStartsOnTheFreeProviderAndKeepsTheOwnersChoice() async {
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.selectedID = .contact
        await m.advance()
        #expect(m.step == .pickProvider)
        #expect(m.answers["provider"] == "cloudflare")
        m.answers["provider"] = "formspree"
        m.back()
        await m.advance()
        #expect(m.answers["provider"] == "formspree")
    }

    @Test func aProviderOfAnotherIntegrationIsDropped() async {
        // Booking has no advanced providers, so nothing is chosen for the owner.
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.selectedID = .contact
        await m.advance()
        m.back()
        m.selectedID = .booking
        await m.advance()
        #expect(m.answers["provider"] == nil)
        #expect(!m.canContinue)
    }

    @Test func thePickerPutsReplaceableIntegrationsApart() {
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        #expect(m.advancedDescriptorsForPicker.map(\.id) == [.giscus, .tracking])
        #expect(m.descriptorsForPicker.count + m.advancedDescriptorsForPicker.count == IntegrationCatalog.all.count - 1)
        // Website Settings has the menu (#2945).
        #expect(!m.descriptorsForPicker.contains { $0.id == .menu })
        #expect(!m.descriptorsForPicker.contains { $0.isAdvanced })
    }

    @Test func startFromRouterWithPresetProviderJumpsToFields() {
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.startFromRouter(AddStoreRouter.Route(integrationID: .buyButton, presetProvider: "stripe"))
        #expect(m.selectedID == .buyButton)
        #expect(m.answers["provider"] == "stripe")
        #expect(m.step == .fields)
    }

    @Test func startFromRouterWithNoProvidersJumpsToFields() {
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.startFromRouter(AddStoreRouter.Route(integrationID: .snipcart, presetProvider: nil))
        #expect(m.selectedID == .snipcart)
        #expect(m.step == .fields)
    }

    @Test func startFromRouterWithUnresolvedProviderGoesToPickProvider() {
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.startFromRouter(AddStoreRouter.Route(integrationID: .donations, presetProvider: nil))
        #expect(m.selectedID == .donations)
        #expect(m.answers["provider"] == nil)
        #expect(m.step == .pickProvider)
    }

    @Test func startFromRouterClearsStaleAnswersFromAPriorAttempt() {
        // Regression: the model persists for the whole wizard session (one instance per open
        // sheet), so a second "Add a Store" attempt after backing out of a first must not carry
        // over the prior attempt's answers — a stale "provider" could satisfy .pickProvider's
        // canContinue without the user choosing one, and buyButton/lemonSqueezy share the
        // checkoutUrl/buttonText field keys, so stale field values could leak across categories.
        let m = IntegrationWizardModel(service: FakeService(), siteID: "s")
        m.startFromRouter(AddStoreRouter.Route(integrationID: .buyButton, presetProvider: "stripe"))
        m.answers["checkoutUrl"] = "https://buy.stripe.com/test"
        m.startFromRouter(AddStoreRouter.Route(integrationID: .donations, presetProvider: nil))
        #expect(m.answers["provider"] == nil)
        #expect(m.answers["checkoutUrl"] == nil)
    }
}
