import AppKit

/// An error that carries its own owner-facing alert copy (#2292): a title naming what couldn't be
/// done and the three-part failure. `errorDescription` is the summary only, so even a plain
/// `NSAlert(error:)` never shows the underlying error's text. A caller that shows the error in
/// its own surface should use ``failure`` rather than wrap the error in new copy.
protocol OwnerPresentableError: LocalizedError {
    var title: String { get }
    var failure: OwnerFacingCopy.Failure { get }
}

extension OwnerPresentableError {
    var errorDescription: String? { failure.summary }
}

/// The AppKit counterpart of `FailureDetailsView`/`FailureDetailsSheet` for failures shown in
/// an `NSAlert` (#2292): the owner summary as the informative text, and — when there is a
/// technical detail — a Show Details button that opens it in a second alert, in selectable
/// monospaced text so it can be pasted into a support conversation. The detail is never in the
/// first alert's text.
@MainActor
enum FailureAlert {
    /// Shows an ``OwnerPresentableError`` with its own title and copy.
    static func present(_ error: any OwnerPresentableError) {
        present(title: error.title, failure: error.failure)
    }

    /// Shows an ``OwnerPresentableError`` with its own title and copy. Any other error gets
    /// `fallbackTitle` and `fallback` copy, with the error under Show Details.
    static func present(
        _ error: any Error, fallbackTitle: String, fallback: (any Error) -> OwnerFacingCopy.Failure
    ) {
        if let error = error as? any OwnerPresentableError {
            present(error)
        } else {
            present(title: fallbackTitle, failure: fallback(error))
        }
    }

    /// Runs the alert modally. `title` names what couldn't be done ("Couldn't Insert the Image").
    static func present(title: String, failure: OwnerFacingCopy.Failure) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = failure.summary
        alert.addButton(withTitle: String(localized: "OK"))
        guard let detail = failure.detail else {
            alert.runModal()
            return
        }
        alert.addButton(withTitle: String(localized: "Show Details"))
        if alert.runModal() == .alertSecondButtonReturn {
            presentDetails(detail)
        }
    }

    /// The second alert behind a Show Details button. Internal so an alert that isn't a failure
    /// (the import summary, `ImportSummaryCopy`) can offer the same details.
    static func presentDetails(_ detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Details")
        alert.addButton(withTitle: String(localized: "Done"))

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 140))
        textView.string = detail
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textView.textColor = .secondaryLabelColor
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityIdentifier("failure-details-alert")
        textView.setAccessibilityLabel(String(localized: "Details"))

        let scrollView = NSScrollView(frame: textView.frame)
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        alert.accessoryView = scrollView
        alert.runModal()
    }
}
