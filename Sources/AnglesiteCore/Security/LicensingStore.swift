import Foundation

/// A license the site can point at: a canonical URL plus a human-readable label. Mirrors
/// `LicenseRef` in `Resources/Template/src/lib/licensing.ts`.
public struct LicenseRef: Sendable, Equatable, Hashable {
    /// Canonical license URL — the value the template emits into `href`/`rel="license"`, so it
    /// must satisfy ``isSafeLicenseURL(_:)`` to be decoded or persisted.
    public var url: String
    /// Human-readable label. Decoding falls back to `url` when a document omits or empties it.
    public var name: String

    /// Memberwise init. Deliberately unvalidated — the safety guard runs at the trust
    /// boundaries instead (`Codable` decode and ``LicensingStore/validate(_:)``), so in-memory
    /// editing (e.g. a settings field mid-typing) isn't forced through it.
    public init(url: String, name: String) {
        self.url = url
        self.name = name
    }

    /// Whether `url` is safe to emit unguarded into `href`/`rel="license"`. A Swift mirror of
    /// `hasSafeLicenseScheme` in `licensing.ts`: allow-list `http`/`https` so an unanticipated
    /// scheme is rejected by default, and additionally accept a root-relative path for a
    /// site-local license page. A protocol-relative URL is rejected because it hands an
    /// attacker-chosen host to `href`; a bare relative path is rejected because its resolution
    /// depends on which page renders it. `hasSafeLicenseScheme` also requires a non-empty host
    /// (`new URL("http://")` throws in WHATWG parsing — there is no authority to point at), so
    /// this checks `parsed.host` too rather than stopping at the scheme.
    ///
    /// The template checks this too, at read time. This copy exists because the app is now a
    /// *writer* of `licensing.json`, and a write path that can store a `javascript:` URL is a
    /// worse failure than one that renders it — the file outlives the session that wrote it.
    public static func isSafeLicenseURL(_ url: String) -> Bool {
        // The leading-slash fast path must run against the *sanitized* string, not the raw one:
        // browsers strip ASCII tab/CR/LF before parsing a URL, so an unsanitized check on
        // `"/\t/evil.com"` sees a single leading slash and (wrongly) accepts it as root-relative,
        // while a browser resolves the sanitized `"//evil.com"` as protocol-relative — handing an
        // attacker-chosen host to href. Sanitizing first is what makes this guard match the
        // protocol-relative rejection it claims to provide (#991 review finding 2).
        let sanitized = whatwgTrim(url)
        // A backslash right after the leading slash must be rejected exactly like a second
        // slash: WHATWG's relative-slash state treats `\` the same as `/` for special schemes, so
        // `/\evil.com` and `/\/evil.com` both enter "special authority ignore slashes" and parse
        // `evil.com` as the authority once a browser resolves them against an `http(s)` base —
        // the same attacker-chosen-host hazard the `//` check exists for (#991 review finding 2).
        let afterLeadingSlash = sanitized.hasPrefix("/") ? sanitized.dropFirst() : Substring()
        let isUnambiguousRootRelative = sanitized.hasPrefix("/")
            && !afterLeadingSlash.hasPrefix("/") && !afterLeadingSlash.hasPrefix("\\")
        if isUnambiguousRootRelative { return true }
        guard let parsed = URL(string: sanitized), let scheme = parsed.scheme?.lowercased() else { return false }
        guard scheme == "http" || scheme == "https" else { return false }
        guard let host = parsed.host, !host.isEmpty else { return false }
        return true
    }

    /// Mirrors the input-sanitization step the WHATWG URL parser runs before parsing: strip every
    /// ASCII tab/CR/LF wherever it occurs, then trim leading/trailing C0 control characters or
    /// space. `new URL()` in the TS original tolerates (and silently cleans) `" http://evil.com"`
    /// or a trailing tab; Foundation's `URL(string:)` just fails to parse a string carrying any of
    /// these, so without this step Swift would be *stricter* than the rule it is meant to mirror.
    private static func whatwgTrim(_ url: String) -> String {
        let withoutTabsOrNewlines = url.unicodeScalars.filter { $0 != "\t" && $0 != "\n" && $0 != "\r" }
        var scalars = Array(withoutTabsOrNewlines)
        func isC0OrSpace(_ scalar: Unicode.Scalar) -> Bool { scalar.value <= 0x20 }
        while let first = scalars.first, isC0OrSpace(first) { scalars.removeFirst() }
        while let last = scalars.last, isC0OrSpace(last) { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }
}

/// Custom `Codable` conformance mirrors `toLicenseRef` in `licensing.ts`: `url` is required and
/// must pass `isSafeLicenseURL`, and `name` falls back to `url` when absent or empty. A malformed
/// or unsafe value throws here rather than silently producing an untrustworthy `LicenseRef` —
/// callers (`LicensingPolicy`'s `default` and `collections` decoding) catch the throw and degrade
/// to "assert nothing" instead of propagating it, which is what makes the sanitization apply on
/// every parse (`load()` included), not only on the app's own `save()`/`validate()` write path.
extension LicenseRef: Codable {
    private enum CodingKeys: String, CodingKey {
        case url, name
    }

    /// Decode-and-validate in one step: a missing, empty, or unsafe `url` throws (see the
    /// extension doc for why callers catch and degrade), and an absent or empty `name` falls
    /// back to `url` so a decoded ref always has something displayable.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let url = try container.decode(String.self, forKey: .url)
        guard !url.isEmpty, Self.isSafeLicenseURL(url) else {
            throw DecodingError.dataCorruptedError(
                forKey: .url, in: container, debugDescription: "license url is missing or unsafe")
        }
        let name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? nil
        self.url = url
        self.name = (name?.isEmpty == false) ? name! : url
    }

    /// Always writes both keys — `name` even when it merely mirrors `url` — so the on-disk
    /// document reads unambiguously without knowing the decode-time fallback rule.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        try container.encode(name, forKey: .name)
    }
}

/// A per-purpose AI usage permission. `unset` means the site states no preference; it is never
/// written to `licensing.json`, matching `UsagePermission` in `licensing.ts`.
public enum UsagePermission: String, Sendable, Equatable, CaseIterable, Identifiable {
    /// No preference stated — omitted from `licensing.json` entirely (see the type doc).
    case unset
    /// Usage explicitly permitted.
    case yes
    /// Usage explicitly denied.
    case no
    /// `Identifiable` by case, so SwiftUI pickers can list `allCases` directly.
    public var id: Self { self }
}

/// Who blocks named AI crawlers in `robots.txt`: Anglesite's own hardcoded list
/// (`blockAICrawlers`), or Cloudflare's Bot Preference Sync — a zone-level Cloudflare setting
/// that Anglesite does not read (see
/// docs/superpowers/specs/2026-08-23-bot-preference-sync-design.md). Mirrors
/// `BotBlocklistManager` in `licensing.ts`.
public enum BotBlocklistManager: String, Sendable, Equatable, CaseIterable, Identifiable {
    case anglesite
    case cloudflare
    public var id: Self { self }
}

/// Site-wide AI usage permissions (#991). `robots.txt`'s `Content-Signal` directive and its
/// named-agent blocklist are both derived from this by `scripts/edge-artifacts.ts`, so they cannot
/// disagree with each other.
public struct AIUsage: Sendable, Equatable {
    /// Permission for traditional search indexing.
    public var search: UsagePermission
    /// Permission for using the content as input to AI answers/inference.
    public var aiInput: UsagePermission
    /// Permission for using the content to train AI models.
    public var aiTrain: UsagePermission
    /// Whether the named-agent blocklist is emitted into `robots.txt`. Only honored when
    /// ``mayBlockAICrawlers`` allows it — ``clamped`` enforces that on every load and save.
    public var blockAICrawlers: Bool
    /// Who acts on ``blockAICrawlers``. `.cloudflare` suppresses Anglesite's own blocklist at
    /// build time regardless of ``blockAICrawlers``'s value, deferring to Cloudflare's own
    /// dashboard-managed Bot Preference Sync instead. Defaults to `.anglesite`, matching an
    /// absent key in `licensing.json` — every site created before this field existed behaves
    /// identically to before.
    public var botBlocklistManagedBy: BotBlocklistManager

    /// All parameters default to the most conservative state — no preference stated, no
    /// blocklist — so a zero-argument `AIUsage()` equals a document with no `usage` key at all.
    public init(
        search: UsagePermission = .unset,
        aiInput: UsagePermission = .unset,
        aiTrain: UsagePermission = .unset,
        blockAICrawlers: Bool = false,
        botBlocklistManagedBy: BotBlocklistManager = .anglesite
    ) {
        self.search = search
        self.aiInput = aiInput
        self.aiTrain = aiTrain
        self.blockAICrawlers = blockAICrawlers
        self.botBlocklistManagedBy = botBlocklistManagedBy
    }

    /// Whether the blocklist may fire. Blocking is stronger than signalling, not contradictory, so
    /// the only rule is that it never exceed what the permissions deny — and the 17-agent list
    /// covers both AI answers and AI training. Mirrors `mayBlockAICrawlers` in `licensing.ts`.
    public var mayBlockAICrawlers: Bool { aiInput == .no && aiTrain == .no }

    /// This policy with an unpermitted blocklist turned off. Applied on both load and save so
    /// neither a hand-edited document nor a UI race can persist a contradiction.
    public var clamped: AIUsage {
        var copy = self
        copy.blockAICrawlers = blockAICrawlers && mayBlockAICrawlers
        return copy
    }
}

extension AIUsage: Codable {
    private enum CodingKeys: String, CodingKey {
        case search, aiInput, aiTrain, blockAICrawlers, botBlocklistManagedBy
    }

    /// Lenient decode mirroring `normalizeUsage` in `licensing.ts`: an unrecognized or
    /// wrong-typed permission degrades to `unset` rather than failing the document, and the
    /// result is ``clamped`` so a hand-edited contradiction never survives a load.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func permission(_ key: CodingKeys) -> UsagePermission {
            // decodeIfPresent(String:) rather than the enum: an unrecognized value must degrade to
            // `unset` the way normalizeUsage drops it, not fail the whole document.
            let raw = (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil
            return UsagePermission(rawValue: raw ?? "") ?? .unset
        }
        let rawManager = (try? container.decodeIfPresent(String.self, forKey: .botBlocklistManagedBy)) ?? nil
        self.init(
            search: permission(.search),
            aiInput: permission(.aiInput),
            aiTrain: permission(.aiTrain),
            blockAICrawlers: ((try? container.decodeIfPresent(Bool.self, forKey: .blockAICrawlers)) ?? nil) ?? false,
            botBlocklistManagedBy: BotBlocklistManager(rawValue: rawManager ?? "") ?? .anglesite
        )
        self = clamped
    }

    /// Encodes the ``clamped`` value and omits `unset` permissions — an absent key is how
    /// "no preference" is expressed on disk, matching what the template reads back.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let usage = clamped
        if usage.search != .unset { try container.encode(usage.search.rawValue, forKey: .search) }
        if usage.aiInput != .unset { try container.encode(usage.aiInput.rawValue, forKey: .aiInput) }
        if usage.aiTrain != .unset { try container.encode(usage.aiTrain.rawValue, forKey: .aiTrain) }
        try container.encode(usage.blockAICrawlers, forKey: .blockAICrawlers)
        try container.encode(usage.botBlocklistManagedBy.rawValue, forKey: .botBlocklistManagedBy)
    }
}

/// Every collection that can carry a license — the routed collections plus `blog`. Mirrors
/// `LicensableCollection` in `licensing.ts`; the order here is the order the settings facet lists.
public enum LicensableCollection: String, Sendable, Equatable, CaseIterable, Identifiable, Codable {
    /// One case per licensable collection; the raw values are the `licensing.json` keys.
    case notes, articles, photos, albums, bookmarks, replies, likes, announcements, events, reviews, blog
    /// `Identifiable` by case, so the settings facet can list `allCases` directly.
    public var id: Self { self }

    /// Collections whose entries are responses to, or quotations of, third-party work. A site
    /// owner cannot license someone else's article by bookmarking it, so these assert nothing
    /// unless explicitly overridden. Mirrors `NON_ASSERTING_COLLECTIONS` in `licensing.ts`.
    public var assertsNothingByDefault: Bool {
        switch self {
        case .bookmarks, .replies, .likes, .reviews: true
        default: false
        }
    }

    /// Best-effort collection for a page route like `/notes/my-slug/` — the route's first
    /// non-empty path segment, when it names a licensable collection. `nil` for routes outside
    /// every collection (the home page, static pages), which should resolve straight to the site
    /// default via `LicensingPolicy.resolvedLicense(for: nil)`.
    public init?(routePath: String) {
        guard let segment = routePath.split(separator: "/", omittingEmptySubsequences: true).first,
              let match = LicensableCollection(rawValue: String(segment)) else {
            return nil
        }
        self = match
    }
}

/// What one collection does about licensing. The three cases are exactly the three states
/// `licensing.json` can express, and the distinction is load-bearing: `inherit` (the key is
/// absent) falls through to the site default or the non-asserting rule, while `assertNothing`
/// (an explicit `null`) beats both.
public enum CollectionLicenseRule: Sendable, Equatable, Hashable {
    /// The key is absent: fall through to the site default (or the non-asserting default for
    /// collections where ``LicensableCollection/assertsNothingByDefault`` is true).
    case inherit
    /// An explicit `null` in `licensing.json`: assert no license, beating both the site
    /// default and the non-asserting rule.
    case assertNothing
    /// An explicit per-collection license.
    case license(LicenseRef)
}

/// The whole content licensing policy: `Source/src/data/licensing.json`.
public struct LicensingPolicy: Sendable, Equatable {
    /// Site-wide default, or nil for "assert nothing" (all rights reserved — the legal default).
    public var defaultLicense: LicenseRef?
    /// Only non-`inherit` rules are stored; an absent key *is* `inherit`.
    public var collections: [LicensableCollection: CollectionLicenseRule]
    /// Site-wide AI usage permissions (#991).
    public var usage: AIUsage
    /// Also emit RSL (#992 — phase 3 of the content licensing work). Off by default: no crawler
    /// is confirmed to honor RSL, so this is a disclosure-style opt-in, not a protection. Mirrors
    /// `publishRSL` on `LicensingPolicy` in `licensing.ts`; `src/lib/rsl.ts` derives every RSL
    /// projection from this same policy, never from a separate signal.
    public var publishRSL: Bool
    /// Whether an explicit license choice has been made — including "All rights reserved" —
    /// distinct from `defaultLicense == nil`, which is also the untouched-scaffold state.
    /// Set by the first-publish license gate (#999); never inferred from the rest of the
    /// policy, so a hand-edited `licensing.json` that merely looks non-empty doesn't count.
    public var licenseChosen: Bool

    /// The all-defaults form is the empty policy — assert nothing, inherit everywhere, no
    /// usage preferences, no RSL — the same state ``LicensingStore/load()`` reports for a site
    /// with no `licensing.json` at all.
    public init(
        defaultLicense: LicenseRef? = nil,
        collections: [LicensableCollection: CollectionLicenseRule] = [:],
        usage: AIUsage = AIUsage(),
        publishRSL: Bool = false,
        licenseChosen: Bool = false
    ) {
        self.defaultLicense = defaultLicense
        self.collections = collections
        self.usage = usage
        self.publishRSL = publishRSL
        self.licenseChosen = licenseChosen
    }

    /// The effective stored rule for `collection` — an absent key *is* `.inherit`, which is
    /// why `collections` never stores that case.
    public func rule(for collection: LicensableCollection) -> CollectionLicenseRule {
        collections[collection] ?? .inherit
    }

    /// Stores `rule`, removing the key entirely for `.inherit` so the "only non-`inherit`
    /// rules are stored (and serialized)" invariant holds by construction.
    public mutating func setRule(_ rule: CollectionLicenseRule, for collection: LicensableCollection) {
        if rule == .inherit {
            collections.removeValue(forKey: collection)
        } else {
            collections[collection] = rule
        }
    }

    /// The license that applies to `collection`, or nil when nothing should be asserted.
    /// Mirrors `resolveLicense` in `Resources/Template/src/lib/licensing.ts` exactly — this is
    /// the Swift-side port of the same precedence rule (explicit per-collection entry, including
    /// an explicit null, wins; then the non-asserting default; then the site default) — needed
    /// app-side for the first time by the attach-time license picker (#999), which has to know
    /// what a file's containing collection would resolve to *before* the file is written, not
    /// just at template build time.
    ///
    /// `collection == nil` means a page outside every collection (e.g. a static `.astro` page) —
    /// it resolves straight to the site default, since no per-collection rule can apply.
    public func resolvedLicense(for collection: LicensableCollection?) -> LicenseRef? {
        guard let collection else { return defaultLicense }
        switch rule(for: collection) {
        case .inherit:
            return collection.assertsNothingByDefault ? nil : defaultLicense
        case .assertNothing:
            return nil
        case .license(let ref):
            return ref
        }
    }

    /// Whether a per-file embedding control (the attach-time picker, and later the drop-and-
    /// inspect picker) should be suppressed entirely for `collection` — the owner-locked rule
    /// (#999, 2026-08-13): the four non-asserting collections don't get an embedding choice
    /// offered at all, *unless* the site owner has explicitly overridden that collection with a
    /// real license, in which case the override wins the same way it wins in `resolvedLicense`.
    public func suppressesFileEmbedding(for collection: LicensableCollection?) -> Bool {
        guard let collection else { return false }
        if case .license = rule(for: collection) { return false }
        return collection.assertsNothingByDefault
    }
}

extension LicensingPolicy: Codable {
    private enum CodingKeys: String, CodingKey {
        case `default`, collections, usage, publishRSL, licenseChosen
    }

    /// `collections` is a free-form object whose values are either null or a license, so it needs
    /// dynamic keys. `JSONDecoder`'s dictionary support would collapse the null case into an
    /// absent key, losing the distinction `rule(for:)` depends on.
    private struct CollectionKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    /// Lenient decode mirroring `normalizePolicy` in `licensing.ts`: each malformed piece
    /// degrades independently (nil default, empty collections, all-unset usage) instead of
    /// failing the whole document. The inline comments below record each degrade's exact TS
    /// counterpart and rationale — they are the contract, not incidental detail.
    public init(from decoder: any Decoder) throws {
        // A syntactically valid JSON document that isn't an object at the top level (a bare
        // string, number, bool, or array) degrades to the empty policy rather than throwing —
        // matching `normalizePolicy`'s `typeof raw !== "object"` guard (and, for the array case
        // specifically, its natural degrade via destructuring properties that don't exist on an
        // array). Only a `decoder.container(keyedBy:)` failure lands here; a document that isn't
        // JSON at all fails earlier, inside `JSONDecoder`'s own parse, and still throws.
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.init()
            return
        }
        // A malformed `default` (missing `url`, wrong shape, or a URL `LicenseRef`'s own decode
        // rejects as unsafe) degrades to nil instead of failing the whole document — matching
        // `toLicenseRef`'s null return in `normalizePolicy`. This is also what sanitizes a
        // hand-edited unsafe URL at *load* time: `Self.validate`/`save()` cover the write path,
        // this covers the read path, and they are deliberately different guarantees.
        //
        // This degrade is silent by design — no `licensingError`, no `licensingLoadFailed` — and
        // that has a real, if narrow, cost: a hand-edited `licensing.json` with a URL WHATWG's
        // parser accepts but Foundation's `URL(string:)` does not (e.g. a single-slash
        // `"http:/example.com/license"`) still builds and renders correctly on the site, but the
        // app shows "All rights reserved" for it, and the next save of *any* licensing field
        // re-encodes the in-memory (now-nil) `defaultLicense`, permanently dropping the license
        // from the file. This is intentionally left as-is — failing safe (never asserting an
        // unparseable license) matters more than surfacing every parser divergence — but a future
        // reader should not be surprised by it (#991 review finding 5).
        let defaultLicense = (try? container.decodeIfPresent(LicenseRef.self, forKey: .default)) ?? nil
        // A wrong-typed `usage` (a string, number, or array rather than an object) degrades to the
        // all-unset default instead of throwing — matching `normalizeUsage`'s `typeof raw !==
        // "object"` guard (and the array case's equivalent natural degrade via destructuring).
        // `try?` around the whole call is required, not just around the inner decode: the failure
        // happens inside `AIUsage.init(from:)`'s own `decoder.container(keyedBy:)` call.
        let usage = ((try? container.decodeIfPresent(AIUsage.self, forKey: .usage)) ?? nil) ?? AIUsage()
        var collections: [LicensableCollection: CollectionLicenseRule] = [:]
        // `"collections": null` is present-but-null; `normalizePolicy`'s `rawCollections &&
        // typeof rawCollections === "object"` check is falsy for `null` (short-circuiting before
        // `typeof`), so it is treated as empty rather than a decode error.
        if try container.contains(.collections) && !container.decodeNil(forKey: .collections) {
            // A wrong-typed `collections` (a string, number, or array rather than an object)
            // degrades to empty instead of throwing — matching `normalizePolicy`'s `typeof
            // rawCollections === "object"` guard for a string/number, and, for an array, its
            // natural degrade (every numeric-index key fails `isLicensable`).
            if let sub = try? container.nestedContainer(keyedBy: CollectionKey.self, forKey: .collections) {
                for key in sub.allKeys {
                    // Unrecognized collection keys are dropped rather than passed through, matching
                    // normalizePolicy's treatment of a typo'd key.
                    guard let collection = LicensableCollection(rawValue: key.stringValue) else { continue }
                    if try sub.decodeNil(forKey: key) {
                        collections[collection] = .assertNothing
                    } else if let ref = try? sub.decode(LicenseRef.self, forKey: key) {
                        collections[collection] = .license(ref)
                    } else {
                        // A present value that is neither null nor a trustworthy license (garbage
                        // shape, missing url, unsafe scheme) still asserts nothing — exactly like
                        // `toLicenseRef` returning null for a present key in `normalizePolicy`. It
                        // must NOT fall through to `.inherit`: `inherit` resolves to the site default,
                        // which would assert a license this document never actually granted here.
                        collections[collection] = .assertNothing
                    }
                }
            }
        }
        // A non-boolean `publishRSL` (a string, number, or object) degrades to false rather than
        // throwing — matching `normalizePolicy`'s `rawPublishRSL === true` check, which is false
        // for anything but the literal boolean `true`.
        let publishRSL = ((try? container.decodeIfPresent(Bool.self, forKey: .publishRSL)) ?? nil) ?? false
        // Same lenient-decode treatment as publishRSL: a non-boolean or absent value degrades
        // to false — "never asked" — rather than throwing or inferring "asked" from a
        // present-but-garbage value (#999).
        let licenseChosen = ((try? container.decodeIfPresent(Bool.self, forKey: .licenseChosen)) ?? nil) ?? false
        self.init(defaultLicense: defaultLicense, collections: collections, usage: usage.clamped,
                   publishRSL: publishRSL, licenseChosen: licenseChosen)
    }

    /// Template-compatible encoding: `default` is always written (an explicit null states "all
    /// rights reserved" out loud), only non-`inherit` collection rules appear, and collections
    /// are emitted in `allCases` order so a save produces a stable diff in the site's git repo.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Always written, including as an explicit null: `"default": null` is the scaffolded value
        // and says "all rights reserved" out loud rather than by omission.
        try container.encode(defaultLicense, forKey: .default)
        try container.encode(usage.clamped, forKey: .usage)
        try container.encode(publishRSL, forKey: .publishRSL)
        try container.encode(licenseChosen, forKey: .licenseChosen)
        var sub = container.nestedContainer(keyedBy: CollectionKey.self, forKey: .collections)
        // Sorted so a save produces a stable diff in the site's git repo.
        for collection in LicensableCollection.allCases {
            guard let key = CollectionKey(stringValue: collection.rawValue) else { continue }
            switch collections[collection] {
            case .none, .inherit: continue
            case .assertNothing: try sub.encodeNil(forKey: key)
            case .license(let ref): try sub.encode(ref, forKey: key)
            }
        }
    }
}

/// Reads/writes `Source/src/data/licensing.json` — the git-tracked content licensing policy the
/// template's `licensing.ts` and `edge-artifacts.ts` consume at build time. Rooted at
/// `sourceDirectory` (the `Source/` git repo), not `Config/`, on the same reasoning as
/// `RedirectsStore`: the policy is site content and travels with the repo.
public struct LicensingStore: Sendable {
    /// Why ``LicensingStore/validate(_:)`` (and therefore ``LicensingStore/save(_:)``) can
    /// refuse to persist a policy.
    public enum ValidationError: Error, Equatable {
        /// A URL the template's own scheme guard would reject at render time. Refusing it here
        /// keeps it out of the file entirely.
        case unsafeLicenseURL(String)
    }

    /// The policy document's path relative to the site's `Source/` directory — public so
    /// callers and tests build the same path instead of duplicating the constant.
    public static let relativePath = "src/data/licensing.json"

    private let store: CodableFileStore<LicensingPolicy>
    private let fileManager: FileManager

    /// `sourceDirectory` is the package's `Source/` git repo (see the type doc for why the
    /// policy lives there, not in `Config/`); `fileManager` is injectable for tests.
    public init(sourceDirectory: URL, fileManager: FileManager = .default) {
        self.store = .json(
            fileURL: sourceDirectory.appendingPathComponent(Self.relativePath),
            fileManager: fileManager)
        self.fileManager = fileManager
    }

    /// An empty policy (not a throw) when the file is absent — the normal state of a site
    /// scaffolded before it had one.
    ///
    /// - Throws: Whatever the underlying decode throws for an existing-but-corrupt file —
    ///   deliberately not ``CodableFileStore/loadOrDefault(_:)``, which would also swallow that
    ///   case.
    public func load() throws -> LicensingPolicy {
        try store.load() ?? LicensingPolicy()
    }

    /// Records the owner's license choice, with the AI usage that goes with it, and keeps the rest of the
    /// policy. Both places that ask before the first publish write it this way.
    ///
    /// - Parameter license: The license, or `nil` for All Rights Reserved.
    /// - Throws: ``ValidationError`` for an address that can't be used, or a file error.
    public func choose(_ license: LicenseRef?) throws {
        var policy = (try? load()) ?? LicensingPolicy()
        policy.defaultLicense = license
        policy.usage = LicenseCatalog.prefilled(policy.usage, for: license)
        policy.licenseChosen = true
        try save(policy)
    }

    /// Whether `usage.botBlocklistManagedBy` was present as an explicit key in the raw JSON,
    /// as opposed to absent (#1630). `AIUsage.init(from:)` decodes both an absent key and an
    /// explicit `"anglesite"` to the same `.anglesite` default, so `load()`'s decoded
    /// `LicensingPolicy` alone can't tell a site owner's deliberate "Anglesite" choice apart
    /// from a document nobody has ever touched — a distinction the Bot Preference Sync
    /// preselect (`PlistEditorModel.load()`) needs before it overwrites `botBlocklistManagedBy`
    /// with `.cloudflare`. This reads the file as loose JSON rather than through
    /// `LicensingPolicy`'s lenient `Codable` conformance specifically to preserve that
    /// presence/absence distinction, which decoding collapses by design. Returns `false` (never
    /// throws on shape) for a missing file, unparseable JSON, or a document whose top level or
    /// `usage` isn't an object — every one of those is already "no explicit choice was made".
    public func hasExplicitBotBlocklistManagedBy() -> Bool {
        guard fileManager.fileExists(atPath: store.url.path),
              let data = try? Data(contentsOf: store.url),
              let json = try? JSONSerialization.jsonObject(with: data),
              let object = json as? [String: Any],
              let usage = object["usage"] as? [String: Any]
        else { return false }
        return usage["botBlocklistManagedBy"] != nil
    }

    /// `policy` with an empty-URL default license normalized to nil. `ContentLicensingTab`'s
    /// "Custom…" picker choice reveals the URL/name fields without writing a `LicenseRef` into the
    /// model until a URL is actually typed, but this is a second, independent line of defense: no
    /// path through this store — save, validate, or a future caller — can persist or reject on an
    /// empty-URL default, because an empty URL points nowhere and is indistinguishable from
    /// "assert nothing" (#991 review finding 1).
    public static func normalized(_ policy: LicensingPolicy) -> LicensingPolicy {
        var policy = policy
        if policy.defaultLicense?.url.isEmpty == true {
            policy.defaultLicense = nil
        }
        return policy
    }

    /// Normalizes (``normalized(_:)``), validates (``validate(_:)``), then writes atomically
    /// with pretty-printed, key-sorted JSON so successive saves diff cleanly in the site's git
    /// repo. Creates `src/data/` first, for a site scaffolded before the policy existed.
    public func save(_ policy: LicensingPolicy) throws {
        let policy = Self.normalized(policy)
        try Self.validate(policy)
        try store.save(policy)
    }

    /// Refuses any policy carrying a license URL that fails ``LicenseRef/isSafeLicenseURL(_:)``
    /// — the write-path half of the sanitization story (the read path degrades silently in
    /// decode; see `LicensingPolicy.init(from:)`). An empty-URL default is skipped rather than
    /// rejected: it means "no license", which ``save(_:)`` normalizes away anyway.
    /// - Throws: ``ValidationError/unsafeLicenseURL(_:)`` with the offending URL.
    public static func validate(_ policy: LicensingPolicy) throws {
        var refs: [LicenseRef] = []
        // An empty-URL default is "no license", the same as nil — not an unsafe URL to reject.
        // `isSafeLicenseURL("")` already returns false, so without this guard `validate` would
        // throw `unsafeLicenseURL("")` for a policy `save()` was about to normalize away anyway;
        // this keeps that true for any other caller of `validate` too.
        if let defaultLicense = policy.defaultLicense, !defaultLicense.url.isEmpty {
            refs.append(defaultLicense)
        }
        for rule in policy.collections.values {
            if case .license(let ref) = rule { refs.append(ref) }
        }
        for ref in refs where !LicenseRef.isSafeLicenseURL(ref.url) {
            throw ValidationError.unsafeLicenseURL(ref.url)
        }
    }
}
