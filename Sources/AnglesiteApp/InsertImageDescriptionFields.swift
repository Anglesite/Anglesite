import AppKit
import AnglesiteCore

/// The description fields in the panel of Insert ▸ Image…: what the image shows, or that it is
/// decoration. Both can stay empty. The image then goes in with no `alt`, and has a note on the page
/// until the owner answers.
@MainActor
final class InsertImageDescriptionFields: NSObject {
    private static let width: CGFloat = 304

    private let field = NSTextField(string: "")
    private let decoration = NSButton(
        checkboxWithTitle: String(localized: "This image is decoration"), target: nil, action: nil)
    private(set) lazy var view = makeView()

    private func makeView() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 76))
        let label = NSTextField(labelWithString: String(localized: "What does the image show?"))
        label.frame = NSRect(x: 12, y: 54, width: 280, height: 16)
        field.frame = NSRect(x: 12, y: 28, width: 280, height: 22)
        field.placeholderString = String(localized: "A short description, for people who can’t see it")
        field.setAccessibilityLabel(label.stringValue)
        decoration.frame = NSRect(x: 12, y: 2, width: 280, height: 20)
        decoration.toolTip = String(localized: "Screen readers skip a decoration. Use this only for an image that says nothing.")
        decoration.target = self
        decoration.action = #selector(decorationChanged)
        for subview in [label, field, decoration] { view.addSubview(subview) }
        return view
    }

    /// What the owner said about the image.
    var answer: ImageDescription {
        decoration.state == .on ? .decoration : ImageDescription(typed: field.stringValue)
    }

    @objc private func decorationChanged() {
        field.isEnabled = decoration.state != .on
    }

    /// One view with `top` above `bottom`, for a panel that has more than one thing to ask.
    static func stack(_ top: NSView, above bottom: NSView) -> NSView {
        let both = NSView(frame: NSRect(x: 0, y: 0, width: width, height: top.frame.height + bottom.frame.height))
        bottom.setFrameOrigin(.zero)
        top.setFrameOrigin(NSPoint(x: 0, y: bottom.frame.height))
        both.addSubview(top)
        both.addSubview(bottom)
        return both
    }
}
