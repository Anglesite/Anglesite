import Foundation

/// What a `Source/DESIGN.md` edit asks of the site's `global.css` (#2555, two-way): the template
/// values to write, and an account of what was left out.
///
/// Built by ``DesignDocumentFollower/followUp(from:current:css:)``. Only values the edit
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
    /// Readability findings for the site's dark palette after ``cssVars`` are written, keyed by
    /// the dark block's names, limited to pairings that involve a dark colour this edit changes.
    /// Advisory only, like ``contrastFindings``.
    public let darkContrastFindings: [DesignTokenContrastFinding]

    /// Creates a follow-up. Public so tests can state expectations directly.
    public init(
        cssVars: [String: String], sources: [String: String],
        rejected: [DesignDocumentTokenMapping.Rejection], contrastFindings: [DesignTokenContrastFinding],
        darkContrastFindings: [DesignTokenContrastFinding] = []
    ) {
        self.cssVars = cssVars
        self.sources = sources
        self.rejected = rejected
        self.contrastFindings = contrastFindings
        self.darkContrastFindings = darkContrastFindings
    }

    /// `true` when the edit changes nothing in `global.css`.
    public var isEmpty: Bool { cssVars.isEmpty }
}

/// What ``DesignDocumentFollower`` remembers of `DESIGN.md` between edits: for each template
/// value, the last valid value the file gave and the token it came from.
///
/// A value is updated only when the file gives a valid one for it. A token that goes missing or
/// is refused — and a file that can't be read or whose front matter breaks for a moment — keeps
/// the last valid value, so when the file comes back its unchanged values don't look new and
/// can't overwrite newer ones in `global.css`.
public struct DesignDocumentFollowState: Sendable, Equatable {
    /// The last valid mapped value for each template value, keyed without `--`. Derived values
    /// (the decoration lightness range) are not kept.
    public internal(set) var values: [String: String]
    /// The token path each of ``values`` came from.
    public internal(set) var sources: [String: String]
    /// The file's tokens as last read, by dot path, refused values included. Kept from the last
    /// read that found any, so a file whose front matter breaks for a moment doesn't forget them.
    var tokens: [String: String]

    /// A state that knows nothing: every value in the next file counts as new.
    public static let empty = DesignDocumentFollowState(values: [:], sources: [:], tokens: [:])

    init(values: [String: String], sources: [String: String], tokens: [String: String]) {
        self.values = values
        self.sources = sources
        self.tokens = tokens
    }

    /// The state for `markdown` read as it is: its valid values and their tokens.
    ///
    /// - Parameter markdown: A `DESIGN.md`, or `nil` when the site has none (the ``empty`` state).
    public init(markdown: String?) {
        guard let markdown else {
            self = .empty
            return
        }
        let document = DesignDocumentParser.parse(markdown)
        let mapping = DesignDocumentTokenMapping.map(document)
        sources = mapping.sources
        values = mapping.cssVars.filter { mapping.sources[$0.key] != nil }
        tokens = document.tokens
    }
}

/// Keeps `global.css` following `Source/DESIGN.md` when the file is edited outside Anglesite's
/// design flows — by the owner in a text editor, or by an AI agent (#2555, plan item 2).
///
/// The rule is a diff, not a copy: a value is written only when its mapped value
/// (``DesignDocumentTokenMapping``) differs from the last valid one the file gave
/// (``DesignDocumentFollowState``), and `global.css` doesn't already hold it. So:
///
/// - an edit to the prose or the rules writes nothing;
/// - a file that still lists an older value never overwrites a newer one chosen in Design
///   Settings or a theme, because that value didn't change in the file — also when the file was
///   gone, unreadable or broken for a while in between;
/// - Anglesite's own writes (a Design Settings save or a design apply update `global.css` and
///   then `DESIGN.md`) find `global.css` already holding every changed value, so they write
///   nothing either.
///
/// A token the edit removes, or whose new value is refused, is left alone in `global.css`: the
/// file no longer says what the value should be. That holds when another token could stand in
/// for it (`secondary` for a broken `accent`): the stand-in is not written. Renaming a token to
/// one the file didn't have (`accent` to `secondary`) is followed.
public enum DesignDocumentFollower {
    /// The `global.css` values `current` asks for, compared with `previous` read as it is.
    ///
    /// A convenience over ``followUp(from:current:css:)`` for two versions of the file.
    ///
    /// - Parameters:
    ///   - previous: `DESIGN.md` as last seen, or `nil` when the site had none.
    ///   - current: `DESIGN.md` now.
    ///   - css: The site's `global.css` now.
    /// - Returns: What to write, what was refused, and readability findings.
    public static func followUp(previous: String?, current: String, css: String) -> DesignDocumentFollowUp {
        followUp(from: DesignDocumentFollowState(markdown: previous), current: current, css: css).followUp
    }

    /// The `global.css` values `current` asks for, compared with what `state` remembers, and the
    /// state to keep once they are written.
    ///
    /// The heading font a file only gets by falling back to its body font is followed only when
    /// the site's heading and body fonts are the same now, so a site with two fonts doesn't lose
    /// its heading font to a file that names one. Text sizes, shadows and the page width are left
    /// out for a site whose stylesheet has no rule that reads them (see
    /// ``DesignSettingsModel/offersSizes``).
    ///
    /// - Parameters:
    ///   - state: What the file gave before (``DesignDocumentFollowState/empty`` when the site
    ///     had no `DESIGN.md`).
    ///   - current: `DESIGN.md` now.
    ///   - css: The site's `global.css` now.
    /// - Returns: What to write, what was refused and readability findings; and the state to keep
    ///   once the write succeeds (or when there is nothing to write).
    public static func followUp(
        from state: DesignDocumentFollowState, current: String, css: String
    ) -> (followUp: DesignDocumentFollowUp, state: DesignDocumentFollowState) {
        let after = DesignDocumentParser.parse(current)
        let new = DesignDocumentTokenMapping.map(after)
        // The dark palette counts too, under its `dark-` keys, so Anglesite's own dark applies
        // match what global.css has. A stylesheet with no dark block can't take dark values.
        let site = DesignApplyService.siteVars(in: css)
        let hasDarkPalette = site.keys.contains(where: DesignApplyService.isDarkPaletteKey)
        let kinds = Dictionary(DesignDocumentTokenMapping.slots.map { ($0.cssVar, $0.kind) }, uniquingKeysWith: { first, _ in first })
        let sizeKeys = Set(DesignDocumentTokenMapping.sizeSlots.map(\.cssVar))
        let readsSizes = DesignSettingsModel.readsSizeTokens(css)
        let headingFollowsBody = new.sources["font-heading"] != nil && new.sources["font-heading"] == new.sources["font-body"]
        let siteUsesOneFont = same(site["font-heading"], site["font-body"], kind: .fontFamily)
        let rejectedPaths = Set(new.rejected.map(\.tokenPath))
        let usedPaths = Set(new.sources.values)

        var next = state
        if !after.tokens.isEmpty { next.tokens = after.tokens }
        var cssVars: [String: String] = [:]
        var sources: [String: String] = [:]
        for (key, value) in new.cssVars {
            // Derived values (the decoration lightness range) follow the background below.
            guard let source = new.sources[key] else { continue }
            let kind = kinds[key]
            if let oldSource = state.sources[key], oldSource != source {
                // The token the value came from is gone or refused, and another one the file
                // already had stands in for it: the file no longer says what this value should
                // be, so leave it (and what is remembered of it) alone. A token new to the file
                // is a rename, and is followed.
                let oldGone = !usedPaths.contains(oldSource)
                    && (after.tokens[oldSource] == nil || rejectedPaths.contains(oldSource))
                if oldGone, state.tokens[source] != nil { continue }
            }
            next.values[key] = value
            next.sources[key] = source
            guard !same(state.values[key], value, kind: kind), !same(site[key], value, kind: kind) else { continue }
            if sizeKeys.contains(key), !readsSizes { continue }
            if DesignApplyService.isDarkPaletteKey(key), !hasDarkPalette { continue }
            if key == "font-heading", headingFollowsBody, !siteUsesOneFont { continue }
            cssVars[key] = value
            sources[key] = source
        }
        // The decoration lightness range only ever follows the page background.
        if cssVars["color-background"] != nil {
            for key in ["ui-lightness-min", "ui-lightness-max"] {
                if let value = new.cssVars[key], !same(site[key], value, kind: nil) { cssVars[key] = value }
            }
        }
        // Dark links follow the dark primary when the file names no dark link colour, as an
        // import of the same file does.
        let darkPrimaryKey = DesignDocumentTokenMapping.darkKeyPrefix + "color-primary"
        if cssVars[darkPrimaryKey] != nil, new.sources["color-link-dark"] == nil,
           let link = new.cssVars["color-link-dark"], !same(site["color-link-dark"], link, kind: .color) {
            cssVars["color-link-dark"] = link
        }

        let rejected = new.rejected.filter { state.tokens[$0.tokenPath] != after.tokens[$0.tokenPath] }
        let lightChanged = cssVars.filter { !DesignApplyService.isDarkPaletteKey($0.key) }
        let findings = lightChanged.isEmpty ? [] : DesignTokenContrastAudit.findings(for: site.merging(lightChanged) { _, changed in changed })
            .filter { lightChanged[$0.pair.foregroundToken] != nil || lightChanged[$0.pair.backgroundToken] != nil }
        let followUp = DesignDocumentFollowUp(
            cssVars: cssVars, sources: sources, rejected: rejected, contrastFindings: findings,
            darkContrastFindings: darkFindings(changed: cssVars, css: css))
        return (followUp, next)
    }

    /// Readability findings for the dark palette once `changed` is written: the site's dark block
    /// with the changed dark colours on top, by the block's names, checked with
    /// ``DesignTokenContrastAudit/darkPairs`` when the block has its own link colour (else with
    /// the light pairings, where links read the dark primary), as the theme wizard checks a
    /// design. Only pairings that use a changed colour are listed.
    static func darkFindings(changed: [String: String], css: String) -> [DesignTokenContrastFinding] {
        let prefix = DesignDocumentTokenMapping.darkKeyPrefix
        var designed: [String: String] = [:]
        for (key, value) in changed where DesignApplyService.isDarkPaletteKey(key) {
            designed[key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : key] = value
        }
        guard !designed.isEmpty else { return [] }
        let palette = DesignApplyService.darkRootVars(in: css).merging(designed) { _, changed in changed }
        let pairs = palette["color-link-dark"] != nil ? DesignTokenContrastAudit.darkPairs : DesignTokenContrastAudit.pairs
        return DesignTokenContrastAudit.findings(for: palette, pairs: pairs).filter {
            designed[$0.pair.foregroundToken] != nil || designed[$0.pair.backgroundToken] != nil
        }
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
            if !followUp.contrastFindings.isEmpty || !followUp.darkContrastFindings.isEmpty {
                if !followUp.contrastFindings.isEmpty {
                    details.append("Website ▸ Design Settings… shows which colors and how to fix them.")
                }
                if !followUp.darkContrastFindings.isEmpty {
                    details.append("Some dark-mode text may be hard to read. Change the colors under colors.dark in DESIGN.md.")
                }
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
/// Holds what it last saw of `DESIGN.md` in memory (a ``DesignDocumentFollowState``), read when
/// the session is made, so opening a site never restyles it. Each change waits a short
/// ``debounce`` (an editor's save can arrive as several file events), then reads the file again,
/// compares it with that state through ``DesignDocumentFollower``, and applies the changed values
/// through ``DesignApplyService``. The state moves on only once the values are written (or there
/// was nothing to write), so a write that failed is tried again on the next look — once the file
/// or `global.css` has changed, so the same failure isn't reported over and over.
///
/// The file watcher itself is the caller's: hand each ``FileChangeBatch`` to ``handle(_:)``.
public actor DesignDocumentFollowSession {
    /// The site's `Source/` folder.
    public let sourceDirectory: URL
    /// How long to wait after the last relevant change before reading the file.
    public let debounce: Duration
    private let onFollow: @Sendable (DesignDocumentFollowOutcome) async -> Void
    /// What the file last gave, for each template value.
    private var state: DesignDocumentFollowState
    /// The `DESIGN.md` text ``state`` already reflects, so an unchanged file is passed over
    /// cheaply; `nil` when the site had none.
    private var seenText: String?
    /// The `DESIGN.md` and `global.css` texts of the last follow whose write failed: the same pair
    /// again is not retried or reported again.
    private var failedTexts: (design: String, css: String)?
    private var pending: Task<Void, Never>?

    /// Starts a session for the site at `sourceDirectory`, reading its `DESIGN.md` as what was
    /// last seen.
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
        let text = try? String(contentsOf: Self.designURL(in: sourceDirectory), encoding: .utf8)
        seenText = text
        state = DesignDocumentFollowState(markdown: text)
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
        // Only the files this wrote: the edit to DESIGN.md itself stays its author's to commit.
        // A publish leaves out what isn't committed (#2679).
        if let result = outcome.result {
            await SettingsCommitter.commitDesign(result, in: sourceDirectory).value
        }
        await onFollow(outcome)
    }

    /// Reads `DESIGN.md` and `global.css` now and applies what changed since the file last gave a
    /// valid value for it. Commits nothing; ``handle(_:)`` does that.
    ///
    /// Does nothing — and returns `nil` — when the file is unchanged or gone, when the site has
    /// no `global.css` (not a template site), when the edit changes no value, or when the same
    /// file and `global.css` already failed to write. A file that is gone, unreadable or broken
    /// leaves what was last seen as it was.
    ///
    /// - Returns: What was done, or `nil` when nothing was.
    public func followNow() -> DesignDocumentFollowOutcome? {
        let designURL = Self.designURL(in: sourceDirectory)
        guard let current = try? String(contentsOf: designURL, encoding: .utf8), current != seenText else { return nil }
        let cssURL = sourceDirectory.appendingPathComponent(DesignApplyService.globalCSSRelativePath)
        // No stylesheet (yet): look again on the next change rather than lose this edit.
        guard let css = try? String(contentsOf: cssURL, encoding: .utf8) else { return nil }
        if let failedTexts, failedTexts.design == current, failedTexts.css == css { return nil }

        let (followUp, next) = DesignDocumentFollower.followUp(from: state, current: current, css: css)
        guard !followUp.isEmpty else {
            state = next
            seenText = current
            failedTexts = nil
            return followUp.rejected.isEmpty ? nil : DesignDocumentFollowOutcome(followUp: followUp, result: nil)
        }
        let result = DesignApplyService.apply(DesignDocumentFollower.applyInput(for: followUp), to: sourceDirectory)
        switch result {
        case .success(let applied):
            state = next
            seenText = current
            failedTexts = nil
            // The apply keeps the tokens DESIGN.md has in step with what it wrote; a file it
            // touched is what was last seen, so that write isn't taken for another edit.
            if applied.writtenFiles.contains(DesignApplyService.designContextRelativePath),
               let rewritten = try? String(contentsOf: designURL, encoding: .utf8), rewritten != current {
                let cssNow = (try? String(contentsOf: cssURL, encoding: .utf8)) ?? css
                state = DesignDocumentFollower.followUp(from: state, current: rewritten, css: cssNow).state
                seenText = rewritten
            }
        case .failure:
            // Nothing is marked as seen, so a later look tries again once something changed.
            failedTexts = (design: current, css: css)
        }
        return DesignDocumentFollowOutcome(followUp: followUp, result: result)
    }

    private static func designURL(in sourceDirectory: URL) -> URL {
        sourceDirectory.appendingPathComponent(DesignApplyService.designContextRelativePath)
    }
}
