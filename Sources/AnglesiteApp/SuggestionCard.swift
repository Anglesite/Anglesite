import SwiftUI
import AnglesiteCore

/// A proposal from the assistant, kept visibly separate from the page until the owner decides
/// (#2287; Meridian "Working with the assistant", ATAG 2.0 B.2.3.2). Shows a label, where the
/// suggestion came from, the suggestion itself, and **Use Suggestion / Edit / Dismiss** in that
/// order. Nothing here writes to the page: `onUse` gets the text to apply (the suggestion, or the
/// owner's edit of it) and the caller turns it into one undoable change.
struct SuggestionCard: View {
    /// A secondary action shown after Dismiss, e.g. copy review's "Save as Annotation".
    struct ExtraAction: Identifiable {
        let title: String
        var isDisabled = false
        let perform: () -> Void
        var id: String { title }
    }

    /// The source line for every suggestion today: all model requests run on this Mac
    /// (`FoundationModelTier.servingTier` is always `.onDevice`).
    static var onDeviceSource: String { String(localized: "Apple Intelligence · on this Mac") }

    /// What the suggestion is, e.g. "Suggested image description".
    let label: String
    /// Where it came from, e.g. "Apple Intelligence · on this Mac".
    let source: String
    /// Optional context above the suggestion, e.g. why the assistant suggests it and what it
    /// replaces.
    let detail: String?
    /// The suggested text. Empty means "leave it empty" (a decorative image).
    let suggestion: String
    /// Shown instead of the text when `suggestion` is empty.
    let emptyExplanation: String
    /// The editor's placeholder and accessibility label while editing.
    let fieldLabel: String
    /// True while an accept is in flight; the buttons are disabled so it can't be sent twice.
    let isBusy: Bool
    /// False when the suggestion can no longer be applied (e.g. the page text it replaces has
    /// changed). Disables Use Suggestion and Edit only; Dismiss and the extra actions still work.
    let canUse: Bool
    /// False when the suggestion only summarizes the change (a theme, a plan), so there is no
    /// text to edit: the card hides Edit.
    let canEdit: Bool
    /// Set when the owner's accept did not land (#2330). Shown under the suggestion; Use
    /// Suggestion becomes Try Again.
    let failureMessage: String?
    /// Whether an empty suggestion means "keep it as it is" (true: the image is decoration already, so the
    /// card offers Keep Empty / Describe…) or "make it empty" (false: Use Suggestion clears the
    /// current value).
    let emptyIsCurrent: Bool
    /// The button that makes it empty, where Use Suggestion doesn't say enough.
    let emptyTitle: LocalizedStringKey?
    /// Secondary actions after Dismiss.
    let extraActions: [ExtraAction]
    let onUse: (String) -> Void
    let onDismiss: () -> Void

    init(
        label: String, source: String, detail: String? = nil, suggestion: String,
        emptyExplanation: String = "", fieldLabel: String, isBusy: Bool = false, canUse: Bool = true,
        canEdit: Bool = true, failureMessage: String? = nil,
        emptyIsCurrent: Bool = true, emptyTitle: LocalizedStringKey? = nil, extraActions: [ExtraAction] = [],
        onUse: @escaping (String) -> Void, onDismiss: @escaping () -> Void
    ) {
        self.label = label
        self.source = source
        self.detail = detail
        self.suggestion = suggestion
        self.emptyExplanation = emptyExplanation
        self.fieldLabel = fieldLabel
        self.isBusy = isBusy
        self.canUse = canUse
        self.canEdit = canEdit
        self.failureMessage = failureMessage
        self.emptyIsCurrent = emptyIsCurrent
        self.emptyTitle = emptyTitle
        self.extraActions = extraActions
        self.onUse = onUse
        self.onDismiss = onDismiss
    }

    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(label, systemImage: "sparkles")
                    .font(.headline)
                Spacer()
            }
            Text(source)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isEditing {
                TextField(fieldLabel, text: $draft, axis: .vertical)
                    .lineLimit(2...5)
                    .focused($fieldFocused)
                    .onSubmit { if !isBusy && canUse { onUse(draft) } }
            } else if suggestion.isEmpty {
                Text(emptyExplanation)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(suggestion)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let failureMessage {
                Label(failureMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if suggestion.isEmpty && emptyIsCurrent && !isEditing && failureMessage == nil {
                    // Decorative: the description is already empty, so "using" the suggestion
                    // would change nothing. Offer what the owner can actually decide instead.
                    Button("Keep Empty") { onDismiss() }
                        .buttonStyle(.borderedProminent)
                    Button("Describe…") { startEditing() }
                } else {
                    Group {
                        Button(useTitle) {
                            onUse(isEditing ? draft : suggestion)
                        }
                        .buttonStyle(.borderedProminent)
                        if !isEditing && canEdit {
                            Button("Edit") { startEditing() }
                        }
                    }
                    .disabled(!canUse)
                    Button("Dismiss", role: .cancel) { onDismiss() }
                }
                ForEach(extraActions) { action in
                    Button(action.title, action: action.perform)
                        .disabled(action.isDisabled)
                }
            }
            .controlSize(.small)
            .disabled(isBusy)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(label))
    }

    private var useTitle: LocalizedStringKey {
        if failureMessage != nil { return "Try Again" }
        if suggestion.isEmpty, !emptyIsCurrent, !isEditing, let emptyTitle { return emptyTitle }
        return suggestion.isEmpty && emptyIsCurrent ? "Use Description" : "Use Suggestion"
    }

    private func startEditing() {
        draft = suggestion
        isEditing = true
        fieldFocused = true
    }
}

extension SuggestionCard {
    /// The card for an image-description suggestion on a WYSIWYG image block.
    init(
        imageDescription suggestion: AssistantSuggestion, isBusy: Bool = false,
        onUse: @escaping (String) -> Void, onDismiss: @escaping () -> Void
    ) {
        let isDecoration = ImageDescription(alt: suggestion.baseline) == .decoration
        self.init(
            label: String(localized: "Suggested image description"),
            source: Self.onDeviceSource,
            suggestion: suggestion.text,
            emptyExplanation: isDecoration
                ? String(localized: "This image looks decorative. It is marked as decoration, so screen readers skip it.")
                : String(localized: "This image looks decorative. If it says nothing to your visitors, mark it as decoration, so that screen readers skip it."),
            fieldLabel: String(localized: "Image description"),
            isBusy: isBusy,
            emptyIsCurrent: isDecoration,
            emptyTitle: "Mark as Decoration",
            onUse: onUse,
            onDismiss: onDismiss)
    }
}
