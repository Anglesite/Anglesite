import Foundation

/// The steps between a new site and a finished one, for the wizard that the first Publish Site opens.
/// It decides which step comes next from the site's real state, as ``SiteSetupTasks`` does for the
/// setup task list, so closing the wizard at any step loses nothing.
///
/// Copy-free, like ``SiteSetupTasks``: the app puts the steps into words.
public enum SetupWizardStep: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Create a Cloudflare account, or sign in to one.
    case cloudflare
    /// The site's title and language.
    case name
    /// How visitors may reuse the content.
    case license
    /// The first publish, to a free address.
    case publish
    /// An address of the owner's own, or the free one.
    case address
    /// Email at that address.
    case email

    public var id: String { rawValue }

    /// Where a step stands.
    public enum State: Equatable, Sendable {
        case done
        /// The owner has something to do or to answer here.
        case toDo
        /// The owner chose to go on without it. It stays in the setup task list.
        case skipped
        /// Email has nothing to do without an address of the owner's own.
        case needsAddress
    }

    /// The site's state that the steps are read from.
    public struct Facts: Equatable, Sendable {
        /// Whether a Cloudflare sign-in or token is stored.
        public var hasCloudflareAccess: Bool
        /// Whether the owner has chosen a license, All Rights Reserved included.
        public var hasChosenLicense: Bool
        /// The steps that the owner answered with "go on without" or "keep it as it is"
        /// (``SiteSettings/answeredSetupSteps``).
        public var answered: Set<SetupWizardStep>
        /// What the setup task list reads.
        public var tasks: SiteSetupTasks.Facts

        /// - Parameters:
        ///   - hasCloudflareAccess: Whether a Cloudflare sign-in or token is stored.
        ///   - hasChosenLicense: Whether the owner has chosen a license.
        ///   - answered: The steps the owner answered without doing them.
        ///   - tasks: What the setup task list reads.
        public init(
            hasCloudflareAccess: Bool = false, hasChosenLicense: Bool = false,
            answered: Set<SetupWizardStep> = [], tasks: SiteSetupTasks.Facts = .init()
        ) {
            self.hasCloudflareAccess = hasCloudflareAccess
            self.hasChosenLicense = hasChosenLicense
            self.answered = answered
            self.tasks = tasks
        }

        /// Reads the facts from the site's stores, as ``SiteSetupTasks/Facts/init(settings:config:isPublishing:)``
        /// does. A store that can't be read counts as empty.
        ///
        /// - Parameters:
        ///   - settings: The site's `Config/settings.plist`.
        ///   - config: The site's `anglesite.json`.
        ///   - hasCloudflareAccess: Whether a Cloudflare sign-in or token is stored.
        ///   - hasChosenLicense: Whether the owner has chosen a license.
        ///   - isPublishing: Whether a publish runs now.
        public init(
            settings: SiteSettings?, config: DomainConfig?, hasCloudflareAccess: Bool, hasChosenLicense: Bool,
            isPublishing: Bool = false
        ) {
            self.init(
                hasCloudflareAccess: hasCloudflareAccess, hasChosenLicense: hasChosenLicense,
                answered: Set((settings?.answeredSetupSteps ?? []).compactMap(SetupWizardStep.init)),
                tasks: .init(settings: settings, config: config, isPublishing: isPublishing))
        }

        /// Whether the site has been online.
        public var isPublished: Bool { SiteSetupTasks.status(of: .hosting, facts: tasks) == .done }
    }

    /// One step with its state.
    public struct Entry: Equatable, Sendable, Identifiable {
        public let step: SetupWizardStep
        public let state: State
        public var id: SetupWizardStep { step }
    }

    /// Where this step stands for `facts`.
    ///
    /// - Parameter facts: The site's state.
    /// - Returns: The step's state.
    public func state(for facts: Facts) -> State {
        switch self {
        case .cloudflare:
            return facts.hasCloudflareAccess ? .done : .toDo
        case .name:
            // Settings has it later. A site that is online already has a title that visitors know.
            return facts.answered.contains(.name) || facts.isPublished ? .done : .toDo
        case .license:
            return facts.hasChosenLicense ? .done : .toDo
        case .publish:
            return facts.isPublished ? .done : .toDo
        case .address:
            // Chosen but not live yet is done here: the next publish connects it.
            if SiteSetupTasks.status(of: .address, facts: facts.tasks) != .notStarted { return .done }
            return facts.answered.contains(.address) ? .skipped : .toDo
        case .email:
            switch SiteSetupTasks.status(of: .email, facts: facts.tasks) {
            case .cannotStart: return .needsAddress
            case .notStarted: return facts.answered.contains(.email) ? .skipped : .toDo
            case .done, .inProgress: return .done
            }
        }
    }

    /// Every step with its state, in the wizard's order.
    ///
    /// - Parameter facts: The site's state.
    /// - Returns: One entry for each step.
    public static func entries(for facts: Facts) -> [Entry] {
        allCases.map { Entry(step: $0, state: $0.state(for: facts)) }
    }

    /// The step to show next.
    ///
    /// - Parameter facts: The site's state.
    /// - Returns: `nil` when nothing is left.
    public static func next(for facts: Facts) -> SetupWizardStep? {
        entries(for: facts).first { $0.state == .toDo }?.step
    }
}
