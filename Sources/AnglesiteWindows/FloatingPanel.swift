import AnglesiteBridgeCore
import WinUI
import WindowsFoundation

/// A panel over the page. It never takes the keyboard from the page, so the owner can go on typing.
@MainActor
final class FloatingPanel {
    enum Side { case above, below }

    /// The view to put over the page, in the same grid.
    let view = Border()

    init(_ content: FrameworkElement) {
        view.child = content
        view.padding = Thickness(left: 4, top: 4, right: 4, bottom: 4)
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = CornerRadius(topLeft: 8, topRight: 8, bottomRight: 8, bottomLeft: 8)
        view.horizontalAlignment = .left
        view.verticalAlignment = .top
        view.visibility = .collapsed
    }

    /// Shows the panel next to a part of the page, and on the other side of it where there is no space.
    /// Out of sight with that part, it comes back with it.
    func show(_ side: Side, _ rect: WYSIWYGLinkEdit.ViewportRect, in page: FrameworkElement) {
        guard rect.y + rect.height > 0, rect.y < page.actualHeight else { return hide() }
        // Windows can change its colors while the app runs.
        view.background = brush("SolidBackgroundFillColorTertiaryBrush")
        view.borderBrush = brush("SurfaceStrokeColorFlyoutBrush")
        view.visibility = .visible
        view.margin = Thickness()
        try? view.measure(Size(width: Float(page.actualWidth), height: Float(page.actualHeight)))
        let size = (width: Double(view.desiredSize.width), height: Double(view.desiredSize.height))
        let (above, below) = (rect.y - size.height - 6, rect.y + rect.height + 6)
        let fitsBelow = below + size.height <= page.actualHeight
        let top = switch side {
        case .above: above >= 0 || !fitsBelow ? above : below
        case .below: fitsBelow || above < 0 ? below : above
        }
        view.margin = Thickness(
            left: max(0, min(rect.x, page.actualWidth - size.width)), top: max(0, min(top, page.actualHeight - size.height)),
            right: 0, bottom: 0)
    }

    func hide() { view.visibility = .collapsed }
    var isShown: Bool { view.visibility == .visible }
}

/// One of WinUI's own colors, as Windows shows it now.
@MainActor
func brush(_ name: String) -> Brush? { Application.current.resources.lookup(name) as? Brush }

/// A flat button that leaves the keyboard where it is.
@MainActor
func panelButton(_ content: Any, name: String, _ action: @escaping @MainActor () -> Void) -> Button {
    let button = Button()
    button.content = content
    button.background = nil
    button.borderThickness = Thickness()
    button.padding = Thickness(left: 10, top: 6, right: 10, bottom: 6)
    button.allowFocusOnInteraction = false
    button.isTabStop = false
    try? AutomationProperties.setName(button, name)
    button.onClick(action)
    return button
}

/// Shows whether a button of a panel is on, or chosen.
@MainActor
func mark(_ button: Button, _ isOn: Bool) { button.background = isOn ? brush("SubtleFillColorSecondaryBrush") : nil }

/// A symbol of Windows' own font (https://learn.microsoft.com/windows/apps/design/style/segoe-fluent-icons-font).
@MainActor
func symbol(_ glyph: String) -> FontIcon {
    let icon = FontIcon()
    icon.glyph = glyph
    icon.fontSize = 16
    return icon
}
