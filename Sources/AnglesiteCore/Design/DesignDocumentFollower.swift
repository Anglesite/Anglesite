import Foundation

/// What a `Source/DESIGN.md` edit asks of the site's `global.css` (#2555, two-way): the template
/// values to write, and an account of what was left out.
///
/// Built by ``DesignDocumentFollower/followUp(previous:current:css:)``. Only values the edit
/// changed are here, so a file that merely lists values, or an edit to its prose, never undoes a
/// later change made in Design Settings.
public struct DesignDocumentFollowUp: Sendable, Equatable {
    /// The template values to write, keyed without `--`, ready for ``DesignApplyInput/cssVars``.
    public let cssVars: [String: String]
    /// For each key of ``cssVars`` that came from the file, the token path it came from.
    public let sources: [String: String]
    /// Tokens the edit changed whose new value the checks refused. They are never written.
    public let rejected: [DesignDocumentTokenMapping.Rejection]
    /// Readability findings for the site's colours after ``cssVars`` are written, limited to
    /// pairings that involve a value this edit changes. Advisory only: they never stop a write.
    public let contrastFindings: [DesignTokenContrastFinding]

    /// Creates a follow-up. Public so tests can state expectations directly.
    public init(
        cssVars: [String: String], sources: [String: String],
        rejected: [DesignDocumentTokenMapping.Rejection], contrastFindings: [DesignTokenContrastFinding]
    ) {
        self.cssVars = cssVars
        self.sources = sources
        self.rejected = rejected
        self.contrastFindings = contrastFindings
    }

    /// `true` when the edit changes nothing in `global.css`.
    public var isEmpty: Bool { cssVars.isEmpty }
}

/// Keeps `global.css` following `Source/DESIGN.md` when the file is edited outside Anglesite's
/// design flows — by the owner in a text editor, or by an AI agent (#2555, plan item 2).
///
/// The rule is a diff, not a copy: a value is written only when its mapped value
/// (``DesignDocumentTokenMapping``) changed between the file as last seen and the file now, and
/// `global.css` doesn't already hold it. So:
///
/// - an edit to the prose or the rules writes nothing;
/// - a file that still lists an older value never overwrites a newer one chosen in Design
///   Settings or a theme, because that value didn't change in the file;
/// - Anglesite's own writes (a Design Settings save or a design apply update `global.css` and
///   then `DESIGN.md`) find `global.css` already holding every changed value, so they write
///   nothing either.
///
/// A token the edit removes is left alone in `global.css`: the file no longer says what the
/// value should be, and the template's own default isn't known here.
public enum DesignDocumentFollower {
    /// The `global.css` values `current` asks for, compared with `previous`.
    ///
    /// The heading font a file only gets by falling back to its body font is followed only when
    /// the site's heading and body fonts are the same now, so a site with two fonts doesn't lose
    /// its heading font to a file that names one. Text sizes, shadows and the page width are left
    /// out for a site whose stylesheet has no rule that reads them (see
    /// ``DesignSettingsModel/offersSizes``).
    ///
    /// - Parameters:
    ///   - previous: `DESIGN.md` as last seen, or `nil` when the site had none.
    ///   - current: `DESIGN.md` now.
    ///   - css: The site's `global.css` now.
    /// - Returns: What to write, what was refused, and readability findings.
    public static func followUp(previous: String?, current: String, css: String) -> DesignDocumentFollowUp {
        let before = DesignDocumentParser.parse(previous ?? "")
        let after = DesignDocumentParser.parse(current)
        let old = DesignDocumentTokenMapping.map(before)
        let new = DesignDocumentTokenMapping.map(after)
        let site = DesignApplyService.rootVars(in: css)
        let kinds = Dictionary(DesignDocumentTokenMapping.slots.map { ($0.cssVar, $0.kind) }, uniquingKeysWith: { first, _ in first })
        let sizeKeys = Set(DesignDocumentTokenMapping.sizeSlots.map(\.cssVar))
        let readsSizes = DesignSettingsModel.readsSizeTokens(css)
        let headingFollowsBody = new.sources["font-heading"] != nil && new.sources["font-heading"] == new.sources["font-body"]
        let siteUsesOneFont = same(site["font-heading"], site["font-body"], kind: .fontFamily)

        var cssVars: [String: String] = [:]
        var sources: [String: String] = [:]
        for (key, value) in new.cssVars {
            let kind = kinds[key]
            guard !same(old.cssVars[key], value, kind: kind), !same(site[key], value, kind: kind) else { continue }
            if sizeKeys.contains(key), !readsSizes { continue }
            if key == "font-heading", headingFollowsBody, !siteUsesOneFont { continue }
            cssVars[key] = value
            if let source = new.sources[key] { sources[key] = source }
        }
        // The decoration lightness range only ever follows the page background.
        if cssVars["color-background"] == nil {
            cssVars["ui-lightness-min"] = nil
            cssVars["ui-lightness-max"] = nil
        }

        let rejected = new.rejected.filter { before.tokens[$0.tokenPath] != after.tokens[$0.tokenPath] }
        let findings = cssVars.isEmpty ? [] : DesignTokenContrastAudit.findings(for: site.merging(cssVars) { _, changed in changed })
            .filter { cssVars[$0.pair.foregroundToken] != nil || cssVars[$0.pair.backgroundToken] != nil }
        return DesignDocumentFollowUp(cssVars: cssVars, sources: sources, rejected: rejected, contrastFindings: findings)
    }

    /// The apply request for `followUp`: its values only. `DESIGN.md` is not rendered again (it
    /// is the source here), there is no rationale, and no `docs/brand.md` entry, as for a Design
    /// Settings save.
    ///
    /// - Parameter followUp: A non-empty follow-up.
    /// - Returns: The input for ``DesignApplyService``.
    public static func applyInput(for followUp: DesignDocumentFollowUp) -> DesignApplyInput {
        DesignApplyInput(
            cssVars: followUp.cssVars, rationaleMarkdown: nil,
            brandSummary: "Followed an edit to DESIGN.md.", sourceLabel: "DESIGN.md",
            designContextMarkdown: nil, productContextMarkdown: nil, recordsBrandEntry: false)
    }

    /// Whether `a` and `b` give the same value, as the import checks would write it, so `#fff`
    /// and `#ffffff`, or `Inter` and `Inter, system-ui, sans-serif`, count as the same. A missing
    /// value is never the same as a present one.
    static func same(_ a: String?, _ b: String?, kind: DesignDocumentTokenMapping.ValueKind?) -> Bool {
        guard let a, let b else { return false }
        func normal(_ value: String) -> String {
            let written = kind.flatMap { DesignDocumentTokenMapping.checked(value, as: $0) } ?? value
            return written.trimmingCharacters(in: .whitespaces).lowercased()
        }
        return normal(a) == normal(b)
    }
}

/// One edit to `Source/DESIGN.md` that ``DesignDocumentFollowSession`` acted on.
public struct DesignDocumentFollowOutcome: Sendable, Equatable {
    /// What the edit asked of `global.css`.
    public let followUp: DesignDocumentFollowUp
    /// The apply's result; `nil` when nothing was written (the edit only had refused values).
    public let result: Result<AppliedDesign, DesignApplyError>?

    /// Creates an outcome. Public so tests and previews can build one.
    public init(followUp: DesignDocumentFollowUp, result: Result<AppliedDesign, DesignApplyError>?) {
        self.followUp = followUp
        self.result = result
    }

    /// The short, non-blocking notice to show the owner, with the details behind it.
    public var notice: SiteOpenUpdateNotice {
        var details = followUp.cssVars.keys.sorted().map { key in
            let source = followUp.sources[key].map { " (from \($0))" } ?? ""
            return "--\(key): \(followUp.cssVars[key] ?? "")\(source)"
        }
        details += followUp.rejected.map { "Left out \($0.tokenPath): \"\($0.value)\" isn't a value Anglesite can use." }
        switch result {
        case .success?:
            if !followUp.contrastFindings.isEmpty {
                details.append("Website ▸ Design Settings… shows which colors and how to fix them.")
                return SiteOpenUpdateNotice(
                    message: "Updated the site's design from DESIGN.md. Some text may be hard to read with the new colors.",
                    details: details)
            }
            return SiteOpenUpdateNotice(message: "Updated the site's design from DESIGN.md.", details: details)
        case .failure(let error)?:
            details.append(Self.describe(error))
            return SiteOpenUpdateNotice(message: "Couldn't update the site's design from DESIGN.md.", details: details)
        case nil:
            return SiteOpenUpdateNotice(
                message: "DESIGN.md has a value Anglesite can't use, so the site's design didn't change.",
                details: details)
        }
    }

    static func describe(_ error: DesignApplyError) -> String {
        switch error {
        case .missingGlobalCSS: return "The site has no src/styles/global.css."
        case .missingRootBlock: return "src/styles/global.css has no :root block for the design values."
        case .writeFailed(let message, _): return message
        }
    }
}

/// Watches one site's `Source/DESIGN.md` for edits and keeps `global.css` following it (#2555).
///
/// Holds the "last seen" `DESIGN.md` in memory, read when the session is made, so opening a site
/// never restyles it. Each change waits a short ``debounce`` (an editor's save can arrive as
/// several file events), then reads the file again, compares it with the last seen text through
/// ``DesignDocumentFollower``, and applies the changed values through ``DesignApplyService``.
///
/// The file watcher itself is the caller's: hand each ``FileChangeBatch`` to ``handle(_:)``.
public actor DesignDocumentFollowSession {
    /// The site's `Source/` folder.
    public let sourceDirectory: URL
    /// How long to wait after the last relevant change before reading the file.
    public let debounce: Duration
    private let onFollow: @Sendable (DesignDocumentFollowOutcome) async -> Void
    /// `DESIGN.md` as last seen; `nil` when the site had none.
    private var baseline: String?
    private var pending: Task<Void, Never>?

    /// Starts a session for the site at `sourceDirectory`, reading its `DESIGN.md` as the
    /// baseline.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/` folder.
    ///   - debounce: The wait after the last change; half a second by default.
    ///   - onFollow: Called after each edit the session acted on (values written, a write that
    ///     failed, or values refused). Not called for an edit that changes nothing.
    public init(
        sourceDirectory: URL, debounce: Duration = .milliseconds(500),
        onFollow: @escaping @Sendable (DesignDocumentFollowOutcome) async -> Void
    ) {
        self.sourceDirectory = sourceDirectory
        self.debounce = debounce
        self.onFollow = onFollow
        baseline = try? String(contentsOf: Self.designURL(in: sourceDirectory), encoding: .utf8)
    }

    /// Whether `batch` may have changed `DESIGN.md` at the top of `sourceDirectory`. A batch that
    /// lost per-file detail counts, since it may hide one.
    ///
    /// - Parameters:
    ///   - batch: A watcher batch.
    ///   - sourceDirectory: The watched `Source/` folder.
    /// - Returns: `true` when the session should look at the file.
    public static func mayChangeDesignDocument(_ batch: FileChangeBatch, sourceDirectory: URL) -> Bool {
        if batch.needsFullRescan { return true }
        let target = designURL(in: sourceDirectory)
        let file = DesignApplyService.designContextRelativePath
        // A watcher may report the resolved path (`/private/var/…` for `/var/…`), so compare
        // resolved paths too — only for paths that name the file at all, to keep a large batch
        // (a dependency install) cheap.
        return batch.paths.contains { path in
            guard path.lastPathComponent == file else { return false }
            return path.standardizedFileURL.pathComponents == target.standardizedFileURL.pathComponents
                || path.resolvingSymlinksInPath().pathComponents == target.resolvingSymlinksInPath().pathComponents
        }
    }

    /// Takes one watcher batch: when it may touch `DESIGN.md`, (re)starts the debounce, after
    /// which ``followNow()`` runs and its outcome, if any, goes to `onFollow`.
    ///
    /// - Parameter batch: A watcher batch.
    public func handle(_ batch: FileChangeBatch) {
        guard Self.mayChangeDesignDocument(batch, sourceDirectory: sourceDirectory) else { return }
        pending?.cancel()
        pending = Task { [debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            await self.runPending()
        }
    }

    /// Stops any waiting follow. The session does nothing more unless handed another batch.
    public func stop() {
        pending?.cancel()
        pending = nil
    }

    /// Waits for a follow started by ``handle(_:)`` to finish. For tests.
    func waitForPending() async {
        await pending?.value
    }

    private func runPending() async {
        guard let outcome = followNow() else { return }
        await onFollow(outcome)
    }

    /// Reads `DESIGN.md` and `global.css` now and applies what changed since the last seen
    /// `DESIGN.md`. The file read becomes the new baseline.
    ///
    /// Does nothing — and returns `nil` — when the file is unchanged or gone, when the site has
    /// no `global.css` (not a template site), or when the edit changes no value.
    ///
    /// - Returns: What was done, or `nil` when nothing was.
    public func followNow() -> DesignDocumentFollowOutcome? {
        let designURL = Self.designURL(in: sourceDirectory)
        guard let current = try? String(contentsOf: designURL, encoding: .utf8) else {
            baseline = nil
            return nil
        }
        guard current != baseline else { return nil }
        let previous = baseline
        baseline = current
        let cssURL = sourceDirectory.appendingPathComponent(DesignApplyService.globalCSSRelativePath)
        guard let css = try? String(contentsOf: cssURL, encoding: .utf8) else { return nil }

        let followUp = DesignDocumentFollower.followUp(previous: previous, current: current, css: css)
        guard !followUp.isEmpty else {
            return followUp.rejected.isEmpty ? nil : DesignDocumentFollowOutcome(followUp: followUp, result: nil)
        }
        let result = DesignApplyService.apply(DesignDocumentFollower.applyInput(for: followUp), to: sourceDirectory)
        // The apply keeps the tokens DESIGN.md has in step with what it wrote; a file it touched
        // is the new baseline, so that write isn't taken for another edit.
        if case .success(let applied) = result,
           applied.writtenFiles.contains(DesignApplyService.designContextRelativePath),
           let rewritten = try? String(contentsOf: designURL, encoding: .utf8) {
            baseline = rewritten
        }
        return DesignDocumentFollowOutcome(followUp: followUp, result: result)
    }

    private static func designURL(in sourceDirectory: URL) -> URL {
        sourceDirectory.appendingPathComponent(DesignApplyService.designContextRelativePath)
    }
}
