import Foundation

/// Pure reply strings for `RewriteBlockTool`, non-gated for CI tests.
public enum RewriteBlockReply {
    public enum Outcome: Equatable {
        case success
        case blockNotFound
        case unavailable(String)
        case submitFailed
        case canvasNotOpen
        /// The owner dismissed the suggested rewrite (#2318). Nothing changed.
        case dismissed
        /// The message came with no selected element, or the owner left it out.
        case nothingSelected
        /// The selected element can't be rewritten; the text says why.
        case notRewritable(String)
    }

    public static func confirmation(for outcome: Outcome) -> String {
        switch outcome {
        case .success:
            return "I rewrote that block. Undo (⌘Z) if you don't like it."
        case .blockNotFound:
            return "I couldn't find that block on the page — it may have been deleted or the page may have changed since you last saw it."
        case .unavailable(let message):
            return message
        case .submitFailed:
            return "I generated a rewrite, but couldn't apply it to the page — the document may have changed underneath it. Try again."
        case .canvasNotOpen:
            return "Turn on Site ▸ Edit Page first, then ask me to rewrite a block."
        case .dismissed:
            return "You dismissed the suggested rewrite, so the block is unchanged."
        case .nothingSelected:
            return "Nothing was selected when the message was sent. Ask the owner to select the text on the page, then ask again."
        case .notRewritable(let reason):
            return reason
        }
    }
}

// Gated on canImport: FoundationModels exists only on Apple platforms (cross-platform port
// design §5).
#if canImport(FoundationModels)
import FoundationModels

/// Chat front door for writing help on a whole block (#1227 PR 2, design doc §4) — the
/// `rewriteBlock` counterpart to the canvas selection toolbar (Task 6), operating on a block's
/// full current text rather than a live selection. Applies immediately (with Undo as the safety
/// net) rather than requiring a separate in-chat accept step — chat has no existing
/// "inline-action-in-transcript" affordance to build a preview-then-apply UI on top of (confirmed
/// by inspection of the existing `Tool` call sites), and immediate-apply-with-Undo is the same
/// resolution PR 1's alt-text proposal already uses for a comparable "reviewable, not gated on an
/// extra click" tradeoff.
public struct RewriteBlockTool: Tool, Sendable {
    public static let toolName = "rewriteBlock"
    public let name = RewriteBlockTool.toolName
    public let description = "Rewrite an existing block's text per the owner's instruction (e.g. 'make the hero heading punchier'). It rewrites the block that the owner has selected, so leave blockId out. If nothing is selected, ask the owner to select the text."

    @Generable
    public struct Arguments {
        @Guide(description: "Leave this out: the tool uses the block that the owner has selected.")
        public var blockId: String?
        @Guide(description: "The owner's rewrite instruction, in their own words.")
        public var instruction: String

        public init(blockId: String? = nil, instruction: String) {
            self.blockId = blockId
            self.instruction = instruction
        }
    }

    /// Resolved fresh on every call, at the moment the model actually invokes this tool — not once
    /// per session or per session-rebuild (#1227 PR 2 final review, Finding 2). The live canvas
    /// mounts/unmounts as the owner toggles Site ▸ Edit Page well after the chat session (and its
    /// cached `LanguageModelSession`, reused across turns) was built, so resolving here is the only
    /// point that's correct even mid-cached-session. `nil` means no canvas is currently mounted.
    private let accessProvider: @Sendable () async -> (any WYSIWYGBlockTextAccess)?
    /// Optional so a caller can attach this tool even when `WritingHelpAssistantFactory.makeDefault()`
    /// returned `nil` — `call` degrades to `.unavailable` immediately rather than needing a
    /// non-functional fallback conformer (there is no meaningful non-optional default: any stand-in
    /// would just re-implement the same "always unavailable" behavior `nil` already expresses).
    private let writingHelp: (any WritingHelpAssisting)?
    private let siteID: String
    private let siteDirectory: URL
    /// Shows the rewrite to the owner before it reaches the page (#2318). `nil` applies directly.
    private let reviewer: AssistantProposalReviewer?
    /// The element that the running chat turn is about. `nil` outside chat, where the tool uses the
    /// canvas's selection at the time of the call.
    private let turnSelection: AssistantTurnSelection?

    public init(
        accessProvider: @escaping @Sendable () async -> (any WYSIWYGBlockTextAccess)?,
        writingHelp: (any WritingHelpAssisting)?, siteID: String, siteDirectory: URL,
        reviewer: AssistantProposalReviewer? = nil,
        turnSelection: AssistantTurnSelection? = nil
    ) {
        self.turnSelection = turnSelection
        self.accessProvider = accessProvider
        self.writingHelp = writingHelp
        self.siteID = siteID
        self.siteDirectory = siteDirectory
        self.reviewer = reviewer
    }

    public func call(arguments: Arguments) async throws -> String {
        guard let access = await accessProvider() else {
            return RewriteBlockReply.confirmation(for: .canvasNotOpen)
        }
        guard let writingHelp else {
            return RewriteBlockReply.confirmation(for: .unavailable(ContentHelpDialogs.assistantUnavailable(feature: "Writing help")))
        }
        let blockId: String
        // The element that this message is about, when that is what the tool rewrites.
        var pinned: SelectedElement?
        if let turnSelection {
            // No block id reaches the chat's model, so an id from it is a made-up one, also when it
            // happens to name a block.
            guard let element = turnSelection.current else {
                return RewriteBlockReply.confirmation(for: .nothingSelected)
            }
            guard element.editor == .page else {
                return RewriteBlockReply.confirmation(for: .notRewritable(SelectedElementReply.inComponentEditor))
            }
            guard turnSelection.isKnown(element, onPage: await access.element(element.id)) else {
                return RewriteBlockReply.confirmation(for: .notRewritable(SelectedElementReply.changed))
            }
            pinned = element
            blockId = element.id
        } else if let given = arguments.blockId {
            blockId = given
        } else if let selected = await access.selectedBlockId() {
            blockId = selected
        } else {
            return RewriteBlockReply.confirmation(for: .blockNotFound)
        }
        guard let text = await access.blockText(blockId) else {
            return RewriteBlockReply.confirmation(
                for: pinned == nil ? .blockNotFound : .notRewritable(SelectedElementReply.noText))
        }
        let submit: @Sendable (String) async -> Bool = { [turnSelection, pinned] chosen in
            if let pinned, let turnSelection,
               !turnSelection.isKnown(pinned, onPage: await access.element(blockId)) { return false }
            let landed = await access.submitRewrite(blockId: blockId, newText: chosen)
            if landed, pinned != nil { turnSelection?.didChange(to: await access.element(blockId)) }
            return landed
        }
        let outcome = await writingHelp.rewrite(
            text: text, instruction: arguments.instruction, preamble: nil,
            siteID: siteID, siteDirectory: siteDirectory)
        switch outcome {
        case .unavailable(let message):
            return RewriteBlockReply.confirmation(for: .unavailable(message))
        case .rewritten(let newText, _):
            PublicPhoneNumbers(sourceDirectory: siteDirectory).noteSuggestion(newText, for: text)
            guard let reviewer else {
                return RewriteBlockReply.confirmation(for: await submit(newText) ? .success : .submitFailed)
            }
            // #2318: the rewrite waits as a suggestion. The canvas submit registers its own ⌘Z
            // step, so no file snapshot is needed (no `filePaths`).
            let proposal = AssistantProposal(kind: .blockRewrite(original: text), text: newText)
            switch await reviewer(proposal, submit) {
            case .applied: return RewriteBlockReply.confirmation(for: .success)
            case .failed: return RewriteBlockReply.confirmation(for: .submitFailed)
            case .dismissed: return RewriteBlockReply.confirmation(for: .dismissed)
            }
        }
    }
}
#endif
