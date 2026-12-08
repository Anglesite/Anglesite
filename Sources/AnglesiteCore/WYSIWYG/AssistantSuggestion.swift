import Foundation

/// A proposal from the on-device assistant that the owner reviews before it changes the page
/// (#2287). Nothing in here writes to the document: the app shows it as a SuggestionCard, and only
/// **Use Suggestion** turns it into an op, through ``acceptOp(text:in:)``.
///
/// Meridian ("Working with the assistant") and ATAG 2.0 B.2.3.2 set the rule: an image description
/// is never inserted until the owner accepts or edits it, and accepting is one ⌘Z step in the
/// document's own undo history. One accept is therefore always **one** `setProp` op.
public struct AssistantSuggestion: Identifiable, Equatable, Sendable {
    /// What the suggestion is for. Only image descriptions today; copy edit is a follow-up.
    public enum Kind: Equatable, Sendable {
        /// Alt text for an image block. `isDecorative` means the model judged the image purely
        /// decorative, so the suggestion is to keep its description empty.
        case imageDescription(isDecorative: Bool)
    }

    public let id: UUID
    public let kind: Kind
    /// The block this suggestion is for.
    public let blockId: BlockId
    /// The prop that accepting writes.
    public let propName: String
    /// The suggested value. Empty for a decorative image description.
    public let text: String
    /// The prop's value when the suggestion was made. If the owner changes the prop before they
    /// decide, the suggestion is out of date and stops showing (see ``isCurrent(in:)``).
    public let baseline: PropValue?

    public init(id: UUID = UUID(), kind: Kind, blockId: BlockId, propName: String, text: String, baseline: PropValue?) {
        self.id = id
        self.kind = kind
        self.blockId = blockId
        self.propName = propName
        self.text = text
        self.baseline = baseline
    }

    /// An image-description suggestion for `blockId`, made against the block as it is in `model`.
    /// A decorative image gets an empty suggestion: in HTML, `alt=""` already tells screen readers
    /// to skip the image, so no separate `role` prop (and no second undo step) is needed.
    public static func imageDescription(
        blockId: BlockId, altText: String, isDecorative: Bool, in model: BlockModel
    ) -> AssistantSuggestion {
        AssistantSuggestion(
            kind: .imageDescription(isDecorative: isDecorative),
            blockId: blockId,
            propName: "alt",
            text: isDecorative ? "" : altText.trimmingCharacters(in: .whitespacesAndNewlines),
            baseline: model.blocks[blockId]?.props["alt"])
    }

    public var isDecorative: Bool {
        if case .imageDescription(let isDecorative) = kind { return isDecorative }
        return false
    }

    /// Whether the suggestion still applies to `model`: its block exists and the owner has not
    /// changed the prop since the suggestion was made.
    public func isCurrent(in model: BlockModel) -> Bool {
        guard let node = model.blocks[blockId] else { return false }
        return node.props[propName] == baseline
    }

    /// The single op that accepting `text` writes — the suggestion's own text, or the owner's
    /// edit of it. `nil` when the suggestion is out of date, or when the prop already holds that
    /// value (accepting a decorative suggestion for an image whose description is already empty):
    /// then there is nothing to change and nothing to undo.
    public func acceptOp(text: String, in model: BlockModel) -> Op? {
        guard isCurrent(in: model) else { return nil }
        let value = PropValue.string(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard value != baseline else { return nil }
        return .setProp(blockId: blockId, propName: propName, value: value, previousValue: baseline ?? .null)
    }
}

/// The suggestions waiting for the owner's decision on one canvas, at most one per block (#2287).
/// A newer suggestion for the same block replaces the older one.
public struct AssistantSuggestionQueue: Equatable, Sendable {
    private var byBlock: [BlockId: AssistantSuggestion] = [:]

    public init() {}

    public mutating func offer(_ suggestion: AssistantSuggestion) {
        byBlock[suggestion.blockId] = suggestion
    }

    /// Removes the suggestion with `id`, if it is still the one waiting for its block.
    public mutating func remove(id: UUID) {
        guard let entry = byBlock.first(where: { $0.value.id == id }) else { return }
        byBlock[entry.key] = nil
    }

    /// The suggestion waiting for `blockId`, if it still applies to `model`.
    public func suggestion(for blockId: BlockId, in model: BlockModel) -> AssistantSuggestion? {
        guard let suggestion = byBlock[blockId], suggestion.isCurrent(in: model) else { return nil }
        return suggestion
    }

    /// Drops every suggestion that no longer applies to `model` (its block is gone, or the owner
    /// changed the prop themselves).
    public mutating func prune(against model: BlockModel) {
        byBlock = byBlock.filter { $0.value.isCurrent(in: model) }
    }

    public var isEmpty: Bool { byBlock.isEmpty }
}
