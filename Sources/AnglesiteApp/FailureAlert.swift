import AppKit

/// The AppKit counterpart of `FailureDetailsView`/`FailureDetailsSheet` for failures shown in
/// an `NSAlert` (#2292): the owner summary as the informative text, and — when there is a
/// technical detail — a Show Details button that opens it in a second alert, in selectable
/// monospaced text so it can be pasted into a support conversation. The detail is never in the
/// first alert's text.
@MainActor
enum FailureAlert {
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

    private static func presentDetails(_ detail: String) {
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
