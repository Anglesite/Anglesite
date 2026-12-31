import Foundation

/// Finds the effects closest to an owner's own words, for when ``EffectCatalog/search(_:)`` finds
/// nothing (#2171).
///
/// The on-device model only picks from the catalog: it is given the component ids to choose from,
/// and anything else it returns is dropped here, so the owner is never shown an effect that
/// doesn't exist and no code is generated.
///
/// Best effort. Any failure means no matches, and the gallery keeps its ordinary empty state.
public struct EffectClosestMatcher: Sendable {
    /// Picks up to `limit` of `options` that fit `prompt`, best first.
    public typealias Chooser = @Sendable (_ prompt: String, _ options: [String], _ limit: Int) async throws -> [String]

    /// The most matches to show. A long list would read as search results, and these are guesses.
    public static let limit = 3
    /// The longest description sent to the model, whose whole window is small.
    static let maximumDescriptionLength = 300

    private let choose: Chooser
    private let log: @Sendable (String) async -> Void

    /// Creates a matcher.
    ///
    /// - Parameters:
    ///   - choose: Asks the model. Tests pass a fake; production uses
    ///     ``onDevice(siteID:siteDirectory:log:)``.
    ///   - log: Where a swallowed failure leaves a trace. Production passes the Debug pane's log.
    public init(choose: @escaping Chooser, log: @escaping @Sendable (String) async -> Void = { _ in }) {
        self.choose = choose
        self.log = log
    }

    /// The catalog entries closest to `description`, best first.
    ///
    /// - Parameters:
    ///   - description: What the owner typed.
    ///   - catalog: The effects to choose from.
    /// - Returns: At most ``limit`` entries; empty when nothing fits, when the request was
    ///   cancelled, or when the model couldn't answer.
    public func matches(for description: String, in catalog: EffectCatalog) async -> [EffectCatalogEntry] {
        guard !catalog.entries.isEmpty else { return [] }
        let chosen: [String]
        do {
            chosen = try await choose(
                Self.prompt(for: description, catalog: catalog), catalog.entries.map(\.component), Self.limit)
        } catch is CancellationError {
            return []
        } catch {
            // The framework may wrap a cancellation in an error of its own.
            guard !Task.isCancelled else { return [] }
            await log("couldn't look for the closest effects: \(error)")
            return []
        }
        var seen = Set<String>()
        let entries = chosen
            .filter { seen.insert($0).inserted }
            .compactMap { id in catalog.entries.first { $0.component == id } }
        return Array(entries.prefix(Self.limit))
    }

    static func prompt(for description: String, catalog: EffectCatalog) -> String {
        let effects = catalog.entries
            .map { "\($0.component): \($0.ownerDescription)" }
            .joined(separator: "\n")
        return """
            A website owner described an effect they want on their page. Choose the effects from \
            the list whose look is closest to the description, best first. Choose none if nothing \
            on the list looks similar.

            Effects:
            \(effects)

            The owner's description:
            \(description.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maximumDescriptionLength))
            """
    }
}

// Gated on canImport: FoundationModels exists only on Apple platforms (cross-platform port
// design §5).
#if canImport(FoundationModels)
import FoundationModels

extension EffectClosestMatcher {
    /// The matcher that asks Apple Intelligence, or `nil` when this Mac can't or the owner turned
    /// the assistant off, so the gallery doesn't offer a search that is sure to fail.
    ///
    /// - Parameters:
    ///   - siteID: The open site.
    ///   - siteDirectory: Its source folder.
    ///   - log: Where a swallowed failure leaves a trace.
    public static func onDevice(
        siteID: String, siteDirectory: URL, log: @escaping @Sendable (String) async -> Void
    ) -> EffectClosestMatcher? {
        onDeviceChooser(siteID: siteID, siteDirectory: siteDirectory).map { EffectClosestMatcher(choose: $0, log: log) }
    }

    /// Asks Apple Intelligence to pick from a list, or `nil` when this Mac can't or the owner turned
    /// the assistant off.
    ///
    /// - Parameters:
    ///   - siteID: The site that the request is for.
    ///   - siteDirectory: Its source folder.
    ///   - imageURL: A picture that each question is about.
    public static func onDeviceChooser(siteID: String, siteDirectory: URL, imageURL: URL? = nil) -> Chooser? {
        guard AssistantSwitch.isOn(), case .available = SystemLanguageModel.default.availability else { return nil }
        let context = AssistantContext(siteID: siteID, siteDirectory: siteDirectory)
        return { prompt, options, limit in
            // On a task nobody cancels: cancelling a streamed response traps the process
            // (#200/#201), and nothing says a plain one is safe. The gallery cancels on every
            // keystroke, so the request runs to its end and the late answer is dropped.
            try await Task {
                try await FoundationModelAssistant(tier: .onDevice)
                    .choose(from: options, limit: limit, prompt: prompt, imageURL: imageURL, context: context)
            }.value
        }
    }
}
#else
extension EffectClosestMatcher {
    /// Always `nil`: this platform has no on-device model.
    ///
    /// - Parameters:
    ///   - siteID: Unused.
    ///   - siteDirectory: Unused.
    ///   - log: Unused.
    public static func onDevice(
        siteID: String, siteDirectory: URL, log: @escaping @Sendable (String) async -> Void
    ) -> EffectClosestMatcher? { nil }

    /// Always `nil`: this platform has no on-device model.
    ///
    /// - Parameters:
    ///   - siteID: Unused.
    ///   - siteDirectory: Unused.
    ///   - imageURL: Unused.
    public static func onDeviceChooser(siteID: String, siteDirectory: URL, imageURL: URL? = nil) -> Chooser? { nil }
}
#endif
