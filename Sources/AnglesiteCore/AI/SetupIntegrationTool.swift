import Foundation

/// Pure, non-gated helpers for the FM tool, so the parse/reply logic is unit-testable on CI.
public enum SetupIntegrationArguments {
    /// Parses the model's `key=value,key=value` config string into ``Answers``. Lenient by
    /// design — malformed pairs are skipped rather than failing the call, because the planning
    /// layer already reports missing/invalid fields with a better, user-facing message.
    public static func parseConfig(_ raw: String?) -> Answers {
        guard let raw, !raw.isEmpty else { return [:] }
        var out: Answers = [:]
        for pair in raw.split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2 else { continue }
            out[kv[0].trimmingCharacters(in: .whitespaces)] = kv[1].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    /// Maps the model's free-text integration type onto a known `IntegrationID`, or `nil` for
    /// anything unrecognized — the tool answers that with the menu of valid options instead of
    /// guessing.
    public static func id(for type: String) -> IntegrationID? { IntegrationID(rawValue: type) }

    /// The model-facing tool description. Without a reviewer the tool plans first and applies on
    /// a second call with `apply: true`. With one (#2344), the owner's suggestion card is the
    /// confirmation, so the description drops the confirm step: asking in chat first, then
    /// calling again, would show the owner a second card for the same setup.
    public static func toolDescription(reviewed: Bool) -> String {
        let base = "Set up a website integration (booking, contact form, donations, giscus comments, or newsletter)."
        return reviewed
            ? base + " The owner reviews the setup in a card and applies it there, so don't ask them to confirm first. Call this tool once per setup, and leave apply unset."
            : base + " Returns a plan to confirm before applying."
    }

    /// Turn a plan result into a chat reply: re-prompt on missing field, else a confirm-before-apply summary.
    /// Appends a hint instructing the model to call again with `apply: true` once the user confirms.
    public static func reply(for result: Result<OperationPlan, IntegrationError>,
                             descriptor: IntegrationDescriptor) -> String {
        switch result {
        case .success(let plan):
            return "Here's what I'll set up:\n\(plan.summary)\n\nConfirm to apply, or tell me what to change. When the user confirms, call this tool again with apply: true."
        case .failure(.missingRequiredField(let key)):
            let label = descriptor.fields.first { $0.key == key }?.label ?? key
            return "I need the \(label) to continue."
        case .failure(.providerRequired):
            // The providers that come first, then the others by name only when there are any.
            let first = descriptor.providers.filter { !$0.isAdvanced }.map(\.displayName).joined(separator: ", ")
            let others = descriptor.providers.filter(\.isAdvanced).map(\.displayName).joined(separator: ", ")
            guard !first.isEmpty, !others.isEmpty else {
                return "Which provider would you like? Options: \(first)\(others)."
            }
            return "Which provider would you like? Options: \(first). Other services: \(others)."
        case .failure(.unknownProvider(let p)):
            return "I don't recognize the provider \"\(p)\"."
        case .failure(.invalidValue(let key, let reason)):
            let label = descriptor.fields.first { $0.key == key }?.label ?? key
            return "The \(label) looks off — \(reason)."
        case .failure(.siteNotFound):
            return "I couldn't find that site."
        case .failure(.templateUnavailable):
            return "The site template isn't available right now."
        case .failure(.missingTemplateAsset):
            // The missing path is carried on the error value for logging; keep the user-facing
            // message generic, matching `.templateUnavailable` (this is a packaging failure, not
            // actionable user input).
            return "The site template is incomplete — a required component is missing. Please reinstall Anglesite."
        case .failure(.duplicateLine):
            return "That's already there — nothing to add."
        case .failure(.deployRequired):
            return "This site hasn't been deployed yet, so there's no host to check. Deploy it first, then try again."
        case .failure(.externalCheckFailed(let message)):
            return message
        case .failure(.needsCloudflareWorker):
            return "This site can't receive messages itself, because it doesn't publish with its own Cloudflare Worker. Choose a plain email link or another service."
        case .failure(.editedContactForm(let path)):
            return "You changed this site's contact form (\(path)), so I left it alone. It can't send messages to your site's own Worker. Rename or remove that file, then set up the form again. Or keep the service it uses now."
        case .failure(.cloudflareAccessNeeded):
            return "Your Cloudflare sign-in doesn't allow Anglesite to store messages. Sign in again in Settings ▸ Hosting, then try again."
        }
    }

    /// Reply when the site changed between the card and Use Suggestion, so the setup would now
    /// write files the card did not cover (#2356 review). Nothing was changed.
    public static let siteChangedReply = "The site changed after I suggested this setup, so I didn't apply it. Nothing was changed. Call this tool again to plan the setup for the site as it is now."

    /// Map the terminal apply step to a short user-facing string. A failure says what
    /// happened, what is safe and the next step, and never quotes the step's technical
    /// `detail` (#2292). English, like the rest of this tool's replies and the Siri dialogs that
    /// reuse it; the wizard has its own localized copy (`IntegrationProblemCopy`).
    public static func applyReply(for step: IntegrationScaffolder.SetupStep) -> String {
        switch step {
        case .done(let id): return "Set up \(id)."
        case .failed(_, let problem, _): return failureReply(for: problem)
        default: return "Setup finished."
        }
    }

    /// Owner text for a setup that stopped. Earlier writes stay in place and every step is
    /// idempotent, so running setup again is safe in every case.
    public static func failureReply(for problem: IntegrationScaffolder.SetupProblem) -> String {
        switch problem {
        case .couldNotWriteFiles:
            return "Anglesite couldn't save the files for this integration. Setting it up again is safe. Check that your Mac has free space, then try again."
        case .placeNotFound:
            // The scaffolder checks every place before it writes, so nothing changed. A plain
            // retry fails the same way, so the next step is to undo the hand edit first.
            return "Anglesite couldn't find the place for this integration in your site, so it didn't change anything. This can happen after a page was edited by hand. Undo that edit, then try again."
        case .pageNotFound:
            return "Anglesite couldn't add this to your home page, because your site doesn't have Anglesite's own home page. It didn't change anything. Choose another style, if there is one, then try again."
        case .couldNotSaveSettings:
            return "Anglesite added the integration but couldn't save your site's settings. Setting it up again is safe. Try again."
        case .siteNotFound:
            return "Anglesite couldn't find this site, so it didn't change anything. Open the site in Anglesite, then try again."
        case .noResult:
            return "Anglesite couldn't confirm that setup finished. Setting it up again is safe. Try again."
        }
    }
}

// Gated on canImport: FoundationModels exists only on Apple platforms (cross-platform port
// design §5).
#if canImport(FoundationModels)
import FoundationModels

/// Chat front-door for the integration wizard. Plans first, applies only on a second call with
/// `apply: true` — the plan/confirm/apply split keeps a single model call from mutating the
/// site before the owner has said yes.
public struct SetupIntegrationTool: Tool, Sendable {
    /// Stable wire name, kept as a static so registration/telemetry sites can reference it
    /// without constructing the tool.
    public static let toolName = "setupIntegration"
    /// `Tool` conformance: the name the model calls this tool by.
    public let name = SetupIntegrationTool.toolName
    /// `Tool` conformance: model-facing usage guidance — the confirm-before-apply contract
    /// without a reviewer, or "the card is the confirmation" with one (#2344).
    public var description: String { SetupIntegrationArguments.toolDescription(reviewed: reviewer != nil) }

    /// Model-generated arguments; the `@Guide` text is what steers the model, this is just
    /// its shape.
    @Generable
    public struct Arguments {
        /// Which integration to add, matched against `IntegrationID` raw values.
        @Guide(description: "Integration to add: 'booking', 'contact', 'donations', 'giscus', or 'newsletter'.")
        public var integrationType: String
        /// Provider id for integrations offering a choice; merged into the answers under the
        /// `"provider"` key.
        @Guide(description: "Provider id when the integration needs one (e.g. 'cal', 'calendly', 'stripe'). For a contact form, use 'cloudflare' unless the owner asks for another.")
        public var provider: String?
        /// Field values as comma-separated `key=value` pairs, parsed leniently by
        /// `SetupIntegrationArguments.parseConfig`.
        @Guide(description: "Field values as key=value pairs, comma-separated (e.g. 'username=jane,style=inline').")
        public var config: String?
        /// The confirm-before-apply gate: `true` only after the owner has confirmed the plan;
        /// anything else re-plans without touching the site.
        @Guide(description: "Set to true ONLY when this tool's earlier reply asked for the user's confirmation and the user has confirmed they want these changes applied.")
        public var apply: Bool?
    }

    private let service: any IntegrationOperationsService
    private let siteID: String
    /// With a reviewer (production, #2330), a ready plan waits as a suggestion card — the card is
    /// the owner's confirmation, so `apply` no longer decides — and is applied only on Use
    /// Suggestion. `nil` keeps the plan-then-`apply: true` flow.
    private let reviewer: AssistantProposalReviewer?
    /// Creates the tool over the injected operations service (the seam tests fake) for one site.
    public init(service: any IntegrationOperationsService, siteID: String, reviewer: AssistantProposalReviewer? = nil) {
        self.service = service; self.siteID = siteID; self.reviewer = reviewer
    }

    /// Plans the integration and replies with a confirm-before-apply summary; applies only when
    /// `apply == true`. Re-planning before every apply is deliberate — the plan is recomputed
    /// from the latest answers, so a stale earlier plan can never be the one applied. Failures
    /// are conversational strings (re-prompts), not thrown errors.
    public func call(arguments: Arguments) async throws -> String {
        guard let id = SetupIntegrationArguments.id(for: arguments.integrationType) else {
            return "I can set up booking, a contact form, donations, giscus comments, or a newsletter. Which one?"
        }
        var answers = SetupIntegrationArguments.parseConfig(arguments.config)
        if let p = arguments.provider { answers["provider"] = p }
        let descriptor = IntegrationCatalog.descriptor(for: id)
        let result = await service.plan(integrationID: id, answers: answers, siteID: siteID)
        guard case .success(let plan) = result else {
            return SetupIntegrationArguments.reply(for: result, descriptor: descriptor)
        }
        if let reviewer {
            // The card shows only the plan's warnings (already in owner words); its steps name
            // site files, which stay out of the owner's view. Setup writes only the files its
            // steps name (and `.site-config`), so the app snapshots them for one ⌘Z step (#2344).
            // Undo deletes a file setup created, but not a folder it made for that file.
            let box = AssistantResultBox<String>()
            let snapshotted = Set(plan.writtenRelativePaths)
            let proposal = AssistantProposal(
                kind: .integration(name: descriptor.displayName),
                text: plan.warnings.map(\.message).joined(separator: "\n"),
                filePaths: plan.writtenRelativePaths)
            let outcome = await reviewer(proposal) { [service, siteID, answers] _ in
                // Re-plan on every attempt: after a failed run left some steps applied, the
                // first plan no longer matches the site (an append step would repeat). Planning
                // again re-runs its checks against the site as it is now.
                let current = await service.plan(integrationID: id, answers: answers, siteID: siteID)
                guard case .success(let currentPlan) = current else {
                    // Nothing to try again: the reply explains why.
                    await box.set(SetupIntegrationArguments.reply(for: current, descriptor: descriptor))
                    return true
                }
                // The card's ⌘Z step covers the first plan's files only. If the site changed so
                // the new plan writes others, applying would leave a partial Undo record: refuse,
                // and let the model plan it fresh (a new card, with the right files).
                guard Set(currentPlan.writtenRelativePaths).isSubset(of: snapshotted) else {
                    await box.set(SetupIntegrationArguments.siteChangedReply)
                    return true
                }
                let terminal = await service.apply(currentPlan, siteID: siteID)
                await box.set(SetupIntegrationArguments.applyReply(for: terminal))
                if case .failed = terminal { return false }
                return true
            }
            guard outcome != .dismissed, let reply = await box.value else {
                return AssistantProposalReply.integrationDismissed
            }
            return reply
        }
        if arguments.apply == true {
            let terminal = await service.apply(plan, siteID: siteID)
            return SetupIntegrationArguments.applyReply(for: terminal)
        }
        return SetupIntegrationArguments.reply(for: .success(plan), descriptor: descriptor)
    }
}
#endif
