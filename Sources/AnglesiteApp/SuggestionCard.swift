import SwiftUI
import AnglesiteCore

/// A proposal from the assistant, kept visibly separate from the page until the owner decides
/// (#2287; Meridian "Working with the assistant", ATAG 2.0 B.2.3.2). Shows a label, where the
/// suggestion came from, the suggestion itself, and **Use Suggestion / Edit / Dismiss** in that
/// order. Nothing here writes to the page: `onUse` gets the text to apply (the suggestion, or the
/// owner's edit of it) and the caller turns it into one undoable change.
struct SuggestionCard: View {
    /// What the suggestion is, e.g. "Suggested image description".
    let label: String
    /// Where it came from, e.g. "Apple Intelligence · on this Mac".
    let source: String
    /// The suggested text. Empty means "leave it empty" (a decorative image).
    let suggestion: String
    /// Shown instead of the text when `suggestion` is empty.
    let emptyExplanation: String
    /// The editor's placeholder and accessibility label while editing.
    let fieldLabel: String
    let onUse: (String) -> Void
    let onDismiss: () -> Void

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

            if isEditing {
                TextField(fieldLabel, text: $draft, axis: .vertical)
                    .lineLimit(2...5)
                    .focused($fieldFocused)
                    .onSubmit { onUse(draft) }
            } else if suggestion.isEmpty {
                Text(emptyExplanation)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(suggestion)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Use Suggestion") { onUse(isEditing ? draft : suggestion) }
                    .buttonStyle(.borderedProminent)
                if !isEditing {
                    Button("Edit") {
                        draft = suggestion
                        isEditing = true
                        fieldFocused = true
                    }
                }
                Button("Dismiss", role: .cancel) { onDismiss() }
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(label))
    }
}

extension SuggestionCard {
    /// The card for an image-description suggestion on a WYSIWYG image block.
    init(imageDescription suggestion: AssistantSuggestion, onUse: @escaping (String) -> Void, onDismiss: @escaping () -> Void) {
        self.init(
            label: String(localized: "Suggested image description"),
            source: String(localized: "Apple Intelligence · on this Mac"),
            suggestion: suggestion.text,
            emptyExplanation: String(localized: "This image looks decorative. Leave its description empty so screen readers skip it."),
            fieldLabel: String(localized: "Image description"),
            onUse: onUse,
            onDismiss: onDismiss)
    }
}
