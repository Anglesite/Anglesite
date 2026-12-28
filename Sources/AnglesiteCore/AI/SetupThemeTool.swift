// Sources/AnglesiteCore/AI/SetupThemeTool.swift
import Foundation

/// Pure, non-gated helpers so parse/reply logic is unit-testable on CI, mirroring
/// `SetupIntegrationArguments`.
public enum SetupThemeArguments {
    /// Maps a ``DesignApplyService`` apply result to the chat reply the FM tool returns.
    ///
    /// Failures are worded for the site owner, not the developer: no error types, no file-system
    /// vocabulary. The partial-write case names the files that were already updated because
    /// ``DesignApplyError/writeFailed(message:partiallyWritten:)`` carries that list precisely so the
    /// reply can warn that the site is in a mixed state until a retry.
    public static func reply(for result: Result<AppliedDesign, DesignApplyError>, themeName: String) -> String {
        switch result {
        case .success:
            return "Applied the \(themeName) theme."
        case .failure(.missingGlobalCSS):
            return "I couldn't find this site's stylesheet, so I couldn't apply \(themeName)."
        case .failure(.missingRootBlock):
            return "This site's stylesheet doesn't have the expected structure, so I couldn't apply \(themeName)."
        case .failure(.writeFailed(let message, let partiallyWritten)):
            guard !partiallyWritten.isEmpty else {
                return "Applying \(themeName) failed: \(message)."
            }
            let files = partiallyWritten.joined(separator: ", ")
            return "Applying \(themeName) failed partway through: \(message). Some files were already updated (\(files)) — the site may be in a mixed state until you try again."
        }
    }
}

#if canImport(FoundationModels)
import FoundationModels

/// FoundationModels tool letting the on-device assistant apply a built-in theme by id.
///
/// Gated on `canImport(FoundationModels)` (see `SetupIntegrationTool` for the rationale), which is
/// why everything unit-testable lives in the non-gated `SetupThemeArguments` /
/// `DesignApplyService` instead of here.
public struct SetupThemeTool: Tool, Sendable {
    /// The tool's wire name — a `static` mirror of `name` so call sites (transcript
    /// inspection, logging) can match tool invocations without constructing the tool.
    public static let toolName = "setupTheme"
    /// `Tool` conformance: the name the model calls this tool by.
    public let name = SetupThemeTool.toolName
    /// `Tool` conformance: the prompt-visible description the model uses to decide when to
    /// call this tool.
    public let description = "Apply one of the built-in visual themes to the current site."

    /// The model-generated argument payload for a `setupTheme` call.
    @Generable
    public struct Arguments {
        /// The name or the catalog id of the theme to apply. One the catalog doesn't recognize is not an
        /// error — ``SetupThemeTool/call(arguments:)`` answers with the list of available
        /// themes so the model can retry.
        @Guide(description: "The theme to apply, e.g. 'Cyberpunk', 'Glassmorphism', 'Friendly'.")
        public var themeID: String
    }

    private let catalog: ThemeCatalog
    /// The site's `Source/` directory — the same value `AssistantContext.siteDirectory` carries,
    /// which `DesignApplyService.apply(_:to:)`'s `URL` overload expects directly. (Not an
    /// `AnglesitePackage`: the package-based overload re-derives `Source/` from a package root,
    /// and the conversation context only ever hands tools the already-resolved source directory.)
    private let sourceDirectory: URL
    /// With a reviewer (production, #2330), the theme waits as a suggestion card and applies only
    /// on Use Suggestion. `nil` applies at once (tests, callers with no inbox).
    private let reviewer: AssistantProposalReviewer?

    /// Creates the tool bound to one site's theme catalog and resolved `Source/` directory
    /// (see the `sourceDirectory` note above for why it's a `URL`, not a package).
    public init(catalog: ThemeCatalog, sourceDirectory: URL, reviewer: AssistantProposalReviewer? = nil) {
        self.catalog = catalog
        self.sourceDirectory = sourceDirectory
        self.reviewer = reviewer
    }

    /// Resolves the requested theme and applies it via `DesignApplyService`, always returning
    /// a user-facing chat reply rather than throwing: an unrecognized id gets a corrective
    /// reply listing the available themes, and apply failures are worded by
    /// `SetupThemeArguments.reply(for:themeName:)`.
    public func call(arguments: Arguments) async throws -> String {
        guard let theme = catalog.themeForExistingSite(named: arguments.themeID) else {
            let names = catalog.offeredForExistingSite.map(\.name).joined(separator: ", ")
            return "I don't recognize that theme. Available themes: \(names)."
        }
        let businessType = SiteBusinessType.read(sourceDirectory: sourceDirectory)
        // A whole design: the dark palette goes back to the template's (#2555).
        let cssVars = DesignApplyService.wholeDesignVars(
            DesignTokenWriter.templateCSSVars(for: theme), sourceDirectory: sourceDirectory, theme: theme)
        let input = DesignApplyInput(
            cssVars: cssVars,
            rationaleMarkdown: nil,
            brandSummary: theme.blurb,
            sourceLabel: "Built-in theme: \(theme.name)",
            designContextMarkdown: DesignContextDocument.render(
                axes: nil, cssVars: DesignApplyService.designContextVars(cssVars, sourceDirectory: sourceDirectory),
                brandVoicePreamble: BrandVoiceGuidance.preamble(conventions: nil, businessType: businessType),
                freedesignmdSystem: nil, appliedThemeOrPackID: theme.id
            ),
            productContextMarkdown: ProductContextDocument.render(
                displayName: SiteConfigValues.siteName(sourceDirectory: sourceDirectory),
                businessType: businessType,
                siteType: SiteConfigValues.siteType(sourceDirectory: sourceDirectory),
                audienceAndIntentNotes: []
            ),
            theme: theme
        )
        guard let reviewer else {
            let result = DesignApplyService.apply(input, to: sourceDirectory)
            await SettingsCommitter.commitDesign(result, in: sourceDirectory).value
            return SetupThemeArguments.reply(for: result, themeName: theme.name)
        }
        // The app snapshots every file the theme writes, so the accept is one ⌘Z step.
        let box = AssistantResultBox<Result<AppliedDesign, DesignApplyError>>()
        let proposal = AssistantProposal(
            kind: .theme(name: theme.name), text: theme.blurb,
            filePaths: DesignApplyService.relativePaths(writtenBy: input))
        let outcome = await reviewer(proposal) { [sourceDirectory] _ in
            let result = DesignApplyService.apply(input, to: sourceDirectory)
            // Committed before this returns, so the undo step that follows starts from a committed
            // theme: undoing a file the theme created needs the file in the site's history (#2679).
            await SettingsCommitter.commitDesign(result, in: sourceDirectory).value
            await box.set(result)
            if case .success = result { return true }
            return false
        }
        guard outcome != .dismissed, let result = await box.value else {
            return AssistantProposalReply.themeDismissed
        }
        return SetupThemeArguments.reply(for: result, themeName: theme.name)
    }
}
#endif
