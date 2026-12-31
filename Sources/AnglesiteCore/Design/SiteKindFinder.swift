import Foundation

/// Finds the kinds of site that fit what an owner wrote, such as "I tune pianos".
///
/// The word search of ``SiteKindCatalog`` answers on each Mac. Where Apple Intelligence is on, the
/// on-device model reads the words too. It can only answer with ids from the catalog, so the owner
/// never sees a kind that doesn't exist. Nothing leaves the Mac.
public struct SiteKindFinder: Sendable {
    /// Picks up to `limit` of `options` that fit `prompt`, best first.
    public typealias Chooser = EffectClosestMatcher.Chooser

    /// The most kinds to show: the pick and two others.
    public static let limit = 3
    /// The most starters that the model looks into, which keeps its second list short.
    static let starterLimit = 3
    /// The most word matches that go into the model's list.
    static let wordMatchLimit = 8
    /// The longest description sent to the model, whose whole window is small.
    static let maximumDescriptionLength = 300

    private let catalog: SiteKindCatalog
    private let choose: Chooser?
    private let log: @Sendable (String) async -> Void

    /// Creates a finder.
    ///
    /// - Parameters:
    ///   - catalog: The kinds to choose from.
    ///   - choose: Asks the model. `nil` leaves the word search on its own.
    ///   - log: Where a swallowed failure leaves a trace. Production passes the Debug pane's log.
    public init(
        catalog: SiteKindCatalog, choose: Chooser?, log: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.catalog = catalog
        self.choose = choose
        self.log = log
    }

    /// Whether a model reads the words too. Without one, the answer is only the word search's.
    public var hasModel: Bool { choose != nil }

    /// The kinds closest to `description`, best first.
    ///
    /// - Returns: At most ``limit`` kinds. Empty when nothing fits, or when the request was cancelled.
    public func kinds(for description: String) async -> [SiteKind] {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let matches = catalog.search(text)
        let found = matches.map(\.kind)
        // The owner wrote the name of a kind, so there is nothing to interpret.
        guard let choose, matches.first?.isWholeName != true else { return Array(found.prefix(Self.limit)) }
        do {
            let picked = try await pick(for: String(text.prefix(Self.maximumDescriptionLength)), found: found, choose: choose)
            return Array(unique(picked + found).prefix(Self.limit))
        } catch is CancellationError {
            return []
        } catch {
            // The framework may wrap a cancellation in an error of its own.
            guard !Task.isCancelled else { return [] }
            await log("couldn't ask the model for the kind of site: \(error)")
            return Array(found.prefix(Self.limit))
        }
    }

    /// Asks twice, because all the kinds together would fill most of the model's window: first for
    /// the starters, then for the kinds in them and the kinds that the word search found.
    private func pick(for text: String, found: [SiteKind], choose: Chooser) async throws -> [SiteKind] {
        let starters = Set(try await choose(starterPrompt(for: text), catalog.starters.map(\.id), Self.starterLimit))
        // The chooser runs to its end when the owner types on, so stop here: requests share one queue.
        try Task.checkCancellation()
        let list = unique(Array(found.prefix(Self.wordMatchLimit)) + catalog.kinds.filter { starters.contains($0.starter) })
        guard !list.isEmpty else { return [] }
        let ids = try await choose(kindPrompt(for: text, kinds: list), list.map(\.id), Self.limit)
        try Task.checkCancellation()
        return ids.compactMap { id in list.first { $0.id == id } }
    }

    private func unique(_ kinds: [SiteKind]) -> [SiteKind] {
        var seen = Set<String>()
        return kinds.filter { seen.insert($0.id).inserted }
    }

    private func starterPrompt(for text: String) -> String {
        let list = catalog.starters.map { starter in
            let names = catalog.kinds.filter { $0.starter == starter.id }.map(\.name)
            return "\(starter.id): \(names.joined(separator: ", "))"
        }
        return """
            An owner says what a new website is for. The text can be in any language. Choose the \
            groups that hold the closest kinds of website, best first.

            Groups:
            \(list.joined(separator: "\n"))

            The owner's text:
            \(text)
            """
    }

    private func kindPrompt(for text: String, kinds: [SiteKind]) -> String {
        let list = kinds.map { kind in
            "\(kind.id): \(kind.name)" + (kind.also.isEmpty ? "" : " (\(kind.also.joined(separator: ", ")))")
        }
        return """
            An owner says what a new website is for. The text can be in any language. Choose the \
            kinds of website whose visitors want the same things, best first. For a trade that is \
            not in the list, choose the kind that works in the most similar way. Choose none if \
            nothing is similar.

            Kinds:
            \(list.joined(separator: "\n"))

            The owner's text:
            \(text)
            """
    }
}

extension SiteKindFinder {
    /// The finder for this Mac: with the on-device model where Apple Intelligence can answer and
    /// the assistant is on, and with the word search alone everywhere else.
    ///
    /// - Parameters:
    ///   - catalog: The kinds to choose from.
    ///   - siteDirectory: The site's source folder, or the folder that a new site goes into.
    ///   - log: Where a swallowed failure leaves a trace.
    public static func onThisMac(
        catalog: SiteKindCatalog, siteDirectory: URL, log: @escaping @Sendable (String) async -> Void
    ) -> SiteKindFinder {
        SiteKindFinder(
            catalog: catalog,
            choose: EffectClosestMatcher.onDeviceChooser(siteID: "new-site", siteDirectory: siteDirectory),
            log: log)
    }
}
