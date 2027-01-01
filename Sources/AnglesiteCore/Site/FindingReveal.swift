import Foundation

/// What "Show the Page" asks the opened page to find and mark (#2306): the kind of value and the
/// scan's masked excerpt. The scan never gives the app the value itself, so the page searches its
/// own text (`window.anglesite._revealFinding` in `JS/wysiwyg-engine/src/host/reveal-finding.ts`)
/// and keeps the match whose mask equals ``excerpt``. Only the block that holds it comes back.
public struct FindingReveal: Equatable, Sendable {
    /// The kinds the page can search for: values that appear as page text. A secret is usually in
    /// a script, not text, so it has no kind here.
    public enum Kind: String, Sendable {
        case email, phone, ssn
    }

    public let kind: Kind
    public let excerpt: String

    public init(kind: Kind, excerpt: String) {
        self.kind = kind
        self.excerpt = excerpt
    }

    /// The reveal for a blocker, or `nil` when its category isn't page text or the scan reported
    /// no location.
    public init?(category: PreDeployCheck.ScanFailure.Category, location: PreDeployCheck.Location?) {
        guard let location else { return nil }
        switch category {
        case .piiEmail: kind = .email
        case .piiPhone: kind = .phone
        case .piiSSN: kind = .ssn
        default: return nil
        }
        excerpt = location.excerpt
    }

    /// The JavaScript the app evaluates in the page. It returns a JSON string (or `"null"` when
    /// the page bridge isn't there), decoded with ``Result/decode(_:)``. Both arguments are
    /// JSON-encoded, so an excerpt can't break out of the string literal.
    public var script: String {
        "JSON.stringify(window.anglesite?._revealFinding?.(\(Self.jsonString(kind.rawValue)), \(Self.jsonString(excerpt))) ?? null)"
    }

    /// What the page reported. Never the value: only whether it found a match, whether the match's
    /// mask equals the excerpt, and the block that holds it.
    public struct Result: Equatable, Sendable, Decodable {
        public let found: Bool
        public let exact: Bool
        public let blockId: String?

        public init(found: Bool, exact: Bool, blockId: String?) {
            self.found = found
            self.exact = exact
            self.blockId = blockId
        }

        /// Decodes the string ``FindingReveal/script`` evaluates to. `nil` for `"null"` (no page
        /// bridge) or anything malformed.
        public static func decode(_ json: String) -> Result? {
            guard let data = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(Result.self, from: data)
        }
    }

    fileprivate static func jsonString(_ value: String) -> String {
        // A top-level JSON string is valid input for JSONEncoder on every supported platform.
        guard let data = try? JSONEncoder().encode(value), let encoded = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return encoded
    }
}

/// A "Show the Page" request from the blocked-publish sheet: the page address, and what to mark
/// on it when the finding is page text (#2306). With `makeLink` ("Make It a Link"), the page first
/// makes the email a `mailto:` link, then marks it.
public struct BlockedFindingTarget: Equatable, Sendable {
    public let page: String
    public let reveal: FindingReveal?
    public let makeLink: Bool
    /// What to mark when an audit found it, instead of ``reveal``.
    public let element: AuditReport.Finding.Element?

    public init(page: String, reveal: FindingReveal?, makeLink: Bool = false) {
        self.page = page
        self.reveal = reveal
        self.makeLink = makeLink && reveal?.kind == .email
        element = nil
    }

    /// "Show on the Page" on an audit finding.
    public init(element: AuditReport.Finding.Element) {
        page = element.page
        reveal = nil
        makeLink = false
        self.element = element
    }

    /// Whether there is something to mark once the page shows.
    public var hasMark: Bool { reveal != nil || element != nil }
}

extension AuditReport.Finding.Element {
    /// The JavaScript that marks the element (`window.anglesite._revealElement` in
    /// `JS/wysiwyg-engine/src/host/reveal-element.ts`). It gives back JSON for ``FindingReveal/Result``,
    /// or `"null"` without the page bridge.
    public var script: String {
        "JSON.stringify(window.anglesite?._revealElement?.(\(FindingReveal.jsonString(selector))) ?? null)"
    }
}

extension FindingReveal {
    /// The JavaScript for "Make It a Link" (#2306): `window.anglesite._linkFinding` in
    /// `reveal-finding.ts` links the email whose mask equals ``excerpt`` through the block editor.
    /// It returns a JSON string (or `"null"` without the page bridge), decoded with
    /// ``LinkResult/decode(_:)``.
    public var linkScript: String {
        "JSON.stringify(window.anglesite?._linkFinding?.(\(Self.jsonString(excerpt))) ?? null)"
    }

    /// What the page reported for "Make It a Link". Never the address.
    public struct LinkResult: Equatable, Sendable, Decodable {
        public enum Reason: String, Sendable, Decodable {
            /// No email on the page has the excerpt's mask.
            case notFound = "not-found"
            /// The address is already the text of a link (to another address, or the scan
            /// wouldn't have reported it).
            case alreadyLinked = "already-linked"
            /// The address isn't in a block the editor can change (a layout or a component).
            case notEditable = "not-editable"
            /// The editor ran, but no `mailto:` link holds the address afterwards.
            case notApplied = "not-applied"
        }

        public let linked: Bool
        public let reason: Reason?
        public let blockId: String?

        public init(linked: Bool, reason: Reason? = nil, blockId: String?) {
            self.linked = linked
            self.reason = reason
            self.blockId = blockId
        }

        public static func decode(_ json: String) -> LinkResult? {
            guard let data = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(LinkResult.self, from: data)
        }
    }
}

/// A repair the blocked-publish sheet offers for a finding (#2306; owner decision 2026-12-08), or
/// the safety-check popover for an advisory (#2557).
/// Built only from what the scan said it may repair (`fix`), so the app never guesses.
public enum FindingRepair: Equatable, Sendable {
    /// "Remove It": keep the environment file at `path` (`Source/`-relative) out of git with
    /// ``IgnoreFileRepair``. The file stays on this Mac.
    case ignoreFile(path: String)
    /// "Make It a Link": open the page and make the email a `mailto:` link.
    case linkEmail(BlockedFindingTarget)
    /// "Back Up Current Files Only" / "Publish Current Files Only": a snapshot, which sends the
    /// current files as one new commit and none of the local history (#2350).
    case snapshotBackup
    /// "Fix Punctuation": typeset the Markdown file at `path` (`Source/`-relative, under `src/`)
    /// with ``TypesetSourceRepair`` (#2557).
    case typesetSource(path: String)
    /// "Allow This Number": let a phone number be published. `excerpt` is the check's masked copy of
    /// it, for ``PublicPhoneNumbers/candidates(excerpt:)``.
    case allowPhone(excerpt: String?)

    public init?(fix: PreDeployCheck.Fix?, file: String?, page: String?, reveal: FindingReveal?) {
        switch fix {
        case .ignoreFile:
            guard let path = file.flatMap(IgnoreFileRepair.validatedPath) else { return nil }
            self = .ignoreFile(path: path)
        case .mailtoLink:
            guard let page, let reveal, reveal.kind == .email else { return nil }
            self = .linkEmail(BlockedFindingTarget(page: page, reveal: reveal, makeLink: true))
        case .snapshotBackup:
            self = .snapshotBackup
        case .typesetSource:
            guard let path = file.flatMap(TypesetSourceRepair.validatedPath) else { return nil }
            self = .typesetSource(path: path)
        case .allowPhone:
            self = .allowPhone(excerpt: reveal?.excerpt)
        case .unsupported, nil:
            return nil
        }
    }
}

extension BlockedFindingDestination {
    /// Whether the preview's `path` is the page at `address`, ignoring a trailing slash
    /// (`/contact` and `/contact/` are the same page).
    public static func isSamePage(path: String, address: String) -> Bool {
        func normalized(_ value: String) -> String {
            var trimmed = value
            while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
            return trimmed.isEmpty ? "/" : trimmed
        }
        return normalized(path) == normalized(address)
    }
}

/// When a "Show the Page" reveal runs (#2306, #2328 review). The app records the preview's
/// `displayURL` before it decides where to go, and holds the reveal as pending. Two moments
/// then decide it:
///
/// - ``afterNavigation(displayBefore:displayAfter:shownPath:page:)``, once the decision is final
///   (the navigator or preview task has finished, including its block-selection reset). A changed
///   `displayURL` means the web view will load it, so the load takes the reveal. An unchanged one
///   means no load follows: reveal now if the page is showing, else drop it (the switch was
///   cancelled, or the owner had moved the preview elsewhere).
/// - ``onLoad(loadedPath:headingToPath:page:)``, for each finished load while one is pending.
///
/// The web view's own URL can't stand in for "a load will follow": after the owner clicks a link
/// inside the preview, it shows a page the app's route doesn't name, and the route change still
/// reloads it, which would throw away an early mark.
public enum FindingRevealTiming {
    public enum Step: Equatable, Sendable {
        /// Leave it pending: a load is coming.
        case wait
        /// Run it now, and clear it.
        case reveal
        /// Clear it without running.
        case drop
    }

    public static func afterNavigation(displayBefore: URL?, displayAfter: URL?, shownPath: String?, page: String) -> Step {
        guard displayBefore == displayAfter else { return .wait }
        guard let shownPath, BlockedFindingDestination.isSamePage(path: shownPath, address: page) else { return .drop }
        return .reveal
    }

    /// A load finished at `loadedPath` while the app is heading to `headingToPath` (the path of
    /// `displayURL`). The finding's page reveals. Another page keeps the reveal only while the app
    /// is still heading to the finding's page (an earlier load finishing first); otherwise the
    /// owner went elsewhere, so a later visit never marks a stale finding.
    public static func onLoad(loadedPath: String?, headingToPath: String?, page: String) -> Step {
        if let loadedPath, BlockedFindingDestination.isSamePage(path: loadedPath, address: page) { return .reveal }
        if let headingToPath, BlockedFindingDestination.isSamePage(path: headingToPath, address: page) { return .wait }
        return .drop
    }
}
