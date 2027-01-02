import AnglesiteCore
import UWP
import WinUI

/// A button that shows a color and its value, and opens Windows' own color picker.
@MainActor
final class ColorButton {
    let view = Button()
    /// Shows another color while the owner looks for one.
    var preview: (String) -> Void = { _ in }
    /// Takes the color that the owner has chosen, or `nil` when it stays the same.
    var choose: (String?) -> Void = { _ in }

    private let swatch = Border()
    private let text = TextBlock()
    private let name: String
    private var color = ""

    /// - Parameter name: What the color is for, which a screen reader says.
    init(name: String) {
        self.name = name
        swatch.width = 16
        swatch.height = 16
        swatch.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        swatch.borderBrush = brush("ControlStrongStrokeColorDefaultBrush")
        swatch.cornerRadius = CornerRadius(topLeft: 3, topRight: 3, bottomRight: 3, bottomLeft: 3)
        let parts = StackPanel()
        parts.orientation = .horizontal
        parts.spacing = 8
        parts.children.append(swatch)
        parts.children.append(text)
        view.content = parts
        view.horizontalAlignment = .stretch
        view.horizontalContentAlignment = .left
        view.onClick { [weak self] in self?.open() }
    }

    /// Whether the picker can show a value. It has no alpha, and the other forms of CSS stay text.
    static func canShow(_ css: String) -> Bool { css.hasPrefix("#") && WCAGContrast.hexToRGB(css) != nil }

    /// - Parameters:
    ///   - css: The color, or nothing when there is none.
    ///   - words: What the button says in place of the value.
    func show(_ css: String, words: String? = nil) {
        color = css
        text.text = words ?? css
        swatch.background = Self.color(css).map { SolidColorBrush($0) }
        try? AutomationProperties.setName(view, "\(name): \(text.text)")
    }

    private func open() {
        let (flyout, picker) = (Flyout(), ColorPicker())
        picker.isAlphaEnabled = false
        picker.color = Self.color(color) ?? Color(a: 255, r: 128, g: 128, b: 128)
        var chosen: String?
        picker.colorChanged.addHandler { [weak self] _, _ in
            ui {
                let new = Self.css(picker.color)
                chosen = new
                self?.preview(new)
            }
        }
        // Escape closes the picker with the color from before.
        var isCanceled = false
        picker.previewKeyDown.addHandler { _, args in
            if args?.key == .escape { isCanceled = true }
        }
        flyout.content = picker
        flyout.closed.addHandler { [weak self] _, _ in
            ui {
                guard let self, let chosen else { return }
                self.choose(isCanceled || chosen == self.color.lowercased() ? nil : chosen)
            }
        }
        try? flyout.showAt(view)
    }

    static func color(_ css: String) -> Color? {
        WCAGContrast.hexToRGB(css).map { Color(a: 255, r: UInt8($0.r), g: UInt8($0.g), b: UInt8($0.b)) }
    }

    private static func css(_ color: Color) -> String {
        "#" + [color.r, color.g, color.b].map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}
