import AnglesiteCore
import AnglesiteShellCore
import WinUI
import WindowsFoundation

/// Design Settings: the colors and fonts of the whole site, its corners, shadows and sizes. Save writes them,
/// and until then the site stays as it is. What they mean is in `DesignSettingsModel`.
@MainActor
final class DesignDialog {
    private let model: DesignSettingsModel
    private let all = StackPanel()
    private let samples = Grid()
    private let warnings = StackPanel()
    private let themeColors = Button()
    private let problem = TextBlock()
    private let dialog = ContentDialog()
    private var updates: [@MainActor () -> Void] = []

    private init(_ model: DesignSettingsModel) {
        self.model = model
        all.spacing = 12
        all.margin = Thickness(left: 0, top: 0, right: 16, bottom: 0)
        problem.textWrapping = .wrap
        problem.foreground = brush("SystemFillColorCriticalBrush")
        problem.visibility = .collapsed
        colors()
        heading("Fonts")
        text("Headings", \.headingFont)
        text("Body text", \.bodyFont)
        let sizes = StackPanel()
        sizes.spacing = 12
        all.children.append(sizes)
        addSizes(to: sizes)
        if model.offersPhotoColors {
            let photos = CheckBox()
            photos.content = "Match photos to the theme"
            photos.isChecked = model.matchesPhotos
            photos.onClick { [weak self] in
                self?.model.matchesPhotos = photos.isChecked == true
                self?.update()
            }
            all.children.append(photos)
        }
    }

    /// Shows the form until the owner saves or cancels.
    ///
    /// - Parameters:
    ///   - model: The design of the site.
    ///   - window: Where to show it.
    /// - Returns: Whether the site has changed.
    static func show(_ model: DesignSettingsModel, in window: Window) async -> Bool {
        let form = DesignDialog(model)
        return await form.show(in: window)
    }

    private func show(in window: Window) async -> Bool {
        let scroll = ScrollViewer()
        scroll.content = all
        let parts = StackPanel()
        parts.spacing = 8
        scroll.maxHeight = max(200, Double(window.content.xamlRoot.size.height) - 260)
        parts.children.append(scroll)
        parts.children.append(problem)
        dialog.xamlRoot = window.content.xamlRoot
        dialog.title = "Design Settings"
        dialog.content = parts
        dialog.primaryButtonText = "Save"
        dialog.closeButtonText = "Cancel"
        dialog.defaultButton = .primary
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            ui {
                guard let self else { return }
                self.model.save()
                guard case .failure(let error)? = self.model.saveResult else { return }
                // The form stays, with all that the owner wrote.
                args?.cancel = true
                let failure = ShellFailureCopy.design(error)
                Task { await LogCenter.shared.append(source: "window", level: .error, text: failure.detail ?? failure.summary) }
                self.problem.text = failure.summary
                self.problem.visibility = .visible
                announce(failure.summary, from: self.problem)
            }
        }
        update()
        return (try? await dialog.showAsync().get()) == .primary
    }

    private func update() {
        for update in updates { update() }
        dialog.isPrimaryButtonEnabled = model.hasChanges
        showSamples()
        showWarnings()
    }

    // MARK: Parts

    private func heading(_ name: String) {
        let text = TextBlock()
        text.text = name
        text.style = style("SubtitleTextBlockStyle")
        text.margin = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        try? AutomationProperties.setHeadingLevel(text, .level2)
        all.children.append(text)
    }

    private func text(_ name: String, _ value: ReferenceWritableKeyPath<DesignSettingsModel, String>) {
        let box = TextBox()
        box.header = name
        box.text = model[keyPath: value]
        try? AutomationProperties.setName(box, name)
        box.textChanged.addHandler { [weak self] _, _ in
            ui {
                guard let self, self.model[keyPath: value] != box.text else { return }
                self.model[keyPath: value] = box.text
                self.update()
            }
        }
        all.children.append(box)
    }

    private func choice<Value: Equatable>(
        _ name: String, _ choices: [(value: Value, title: String)], _ value: ReferenceWritableKeyPath<DesignSettingsModel, Value>, in panel: StackPanel
    ) {
        let box = ComboBox()
        box.header = name
        try? AutomationProperties.setName(box, name)
        box.horizontalAlignment = .stretch
        for choice in choices { box.items.append(choice.title) }
        box.selectedIndex = Int32(choices.firstIndex { $0.value == model[keyPath: value] } ?? -1)
        box.selectionChanged.addHandler { [weak self] _, _ in
            ui {
                guard let self, choices.indices.contains(Int(box.selectedIndex)) else { return }
                self.model[keyPath: value] = choices[Int(box.selectedIndex)].value
                self.update()
            }
        }
        panel.children.append(box)
    }

    /// The sizes, and for a site that is older than these, a button that adds them.
    private func addSizes(to panel: StackPanel) {
        panel.children.clear()
        let held = model.heldBackSizeTokens
        choice("Corners", DesignWords.choices(offersCustom: model.offersCustomCorners), \.corners, in: panel)
        guard model.offersSizes else {
            let text = TextBlock()
            text.textWrapping = .wrap
            text.text = "Your website was made before Anglesite could set text size, shadows and page width. To turn them on, Anglesite adds a short, marked block to the end of your website's style sheet."
            let button = Button()
            button.content = "Turn On Text Size, Shadows and Page Width"
            button.onClick { [weak self] in
                guard let self else { return }
                model.turnOnSizes()
                if case .writeFailed(let message)? = model.sizesFailure {
                    problem.text = "Anglesite couldn't change your style sheet: \(message)"
                    problem.visibility = .visible
                    return
                }
                addSizes(to: panel)
                update()
            }
            panel.children.append(text)
            panel.children.append(button)
            return
        }
        if held.isDisjoint(with: ["shadow-sm", "shadow-md"]) {
            choice("Shadows", DesignWords.choices(offersCustom: model.offersCustomShadows), \.shadows, in: panel)
        }
        if !held.contains("font-size-body") {
            choice("Text size", DesignWords.choices(offersCustom: model.offersCustomTextSize), \.textSize, in: panel)
        }
        if !held.contains("content-width") {
            choice("Page width", DesignWords.choices(offersCustom: model.offersCustomPageWidth), \.pageWidth, in: panel)
        }
    }

    // MARK: Colors

    private func colors() {
        heading("Colors")
        samples.columnSpacing = 12
        for _ in 0..<2 { samples.columnDefinitions.append(ColumnDefinition()) }
        all.children.append(samples)
        if !model.offersDarkColors {
            let note = TextBlock()
            note.text = "Your website's style sheet has no dark mode. Visitors see these colors at all times."
            note.textWrapping = .wrap
            note.style = style("CaptionTextBlockStyle")
            all.children.append(note)
        }
        for token in DesignSettingsModel.colorTokens {
            all.children.append(row(token, [model.colors.firstIndex { $0.token == token }.map { \.colors[$0] },
                                            model.darkColors.firstIndex { $0.token == "dark-\(token)" }.map { \.darkColors[$0] }]))
            // Links in dark mode, when they have a color of their own.
            if token == "color-primary", let link = model.darkColors.firstIndex(where: { $0.token == "color-link-dark" }) {
                all.children.append(row("color-link-dark", [nil, \.darkColors[link]]))
            }
        }
        warnings.spacing = 8
        all.children.append(warnings)
        guard let theme = model.themeName else { return }
        themeColors.content = "Use the Colors of \(theme)"
        themeColors.onClick { [weak self] in
            guard let self else { return }
            let flyout = MenuFlyout()
            let (light, dark) = (model.hasThemeColors(dark: false), model.hasThemeColors(dark: true))
            for (title, isThere, modes) in [
                ("Light Colors", light, [false]), ("Dark Colors", dark, [true]), ("Light and Dark Colors", light || dark, [false, true]),
            ] {
                let item = MenuFlyoutItem()
                item.text = title
                item.isEnabled = !isThere
                item.onClick { [weak self] in
                    for mode in modes { self?.model.useThemeColors(dark: mode) }
                    self?.update()
                }
                flyout.items.append(item)
            }
            try? flyout.showAt(themeColors)
        }
        updates.append { [weak self] in
            guard let self else { return }
            themeColors.isEnabled = !(model.hasThemeColors(dark: false) && model.hasThemeColors(dark: true))
        }
        all.children.append(themeColors)
    }

    /// One color, for light mode and for dark mode.
    private func row(_ token: String, _ fields: [ReferenceWritableKeyPath<DesignSettingsModel, DesignSettingsModel.ColorField>?]) -> StackPanel {
        let (row, title, cells, better) = (StackPanel(), TextBlock(), Grid(), Button())
        let name = DesignWords.name(ofColor: token)
        row.spacing = 4
        title.text = name
        row.children.append(title)
        cells.columnSpacing = 12
        for _ in 0..<2 { cells.columnDefinitions.append(ColumnDefinition()) }
        for (column, field) in fields.enumerated() {
            guard let field else { continue }
            let mode = column == 0 ? "Light" : "Dark"
            let button = ColorButton(name: "\(mode): \(name)")
            button.choose = { [weak self] css in
                guard let self, let css else { return }
                model[keyPath: field].value = css
                update()
            }
            updates.append { [weak self] in
                guard let self else { return }
                let now = model[keyPath: field]
                let shown = now.value.isEmpty ? model.siteValue(of: now.token) ?? "" : now.value
                button.show(shown, words: "\(mode): \(shown.isEmpty ? "as in light" : shown)")
            }
            try? Grid.setColumn(button.view, Int32(column))
            cells.children.append(button.view)
        }
        row.children.append(cells)
        better.onClick { [weak self] in
            self?.model.useDarkVersion(for: token)
            self?.update()
        }
        updates.append { [weak self] in
            let version = self?.model.darkVersion(for: token)
            better.visibility = version == nil ? .collapsed : .visible
            better.content = "The dark color did not change. Use \(version ?? "")"
        }
        row.children.append(better)
        return row
    }

    /// A small page in each mode, because the form is over the preview.
    private func showSamples() {
        samples.children.clear()
        let modes = model.offersDarkColors ? [false, true] : [false]
        for (column, dark) in modes.enumerated() {
            let colors = model.sampleColors(dark: dark)
            func paint(_ css: String) -> Brush? { ColorButton.color(css).map { SolidColorBrush($0) } }
            func words(_ text: String, _ css: String) -> TextBlock {
                let words = TextBlock()
                words.text = text
                words.foreground = paint(css)
                return words
            }
            func box(_ css: String, _ parts: [FrameworkElement]) -> Border {
                let (box, all) = (Border(), StackPanel())
                all.spacing = 4
                for part in parts { all.children.append(part) }
                box.child = all
                box.background = paint(css)
                box.padding = Thickness(left: 8, top: 6, right: 8, bottom: 6)
                box.cornerRadius = CornerRadius(topLeft: 4, topRight: 4, bottomRight: 4, bottomLeft: 4)
                return box
            }
            let card = box(colors.card, [words("Card", colors.text), words("Secondary text", colors.secondaryText)])
            card.borderBrush = paint(colors.accent)
            card.borderThickness = Thickness(left: 3, top: 0, right: 0, bottom: 0)
            let page = box(colors.page, [
                words(model.offersDarkColors ? (dark ? "Dark" : "Light") : "Your website", colors.text),
                words("Link", colors.link ?? colors.text), box(colors.button, [words("Button", colors.buttonLabel)]), card,
            ])
            page.borderBrush = brush("CardStrokeColorDefaultBrush")
            page.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
            // A picture of the page, with nothing to do in it.
            try? AutomationProperties.setAccessibilityView(page, .raw)
            try? Grid.setColumn(page, Int32(column))
            samples.children.append(page)
        }
    }

    /// The text that is hard to read. It is advice, so Save stays.
    private func showWarnings() {
        warnings.children.clear()
        let found = model.colorWarnings
        guard !found.isEmpty else { return }
        let title = TextBlock()
        title.text = "Some text will be hard to read with these colors."
        title.textWrapping = .wrap
        warnings.children.append(title)
        for warning in found {
            let place = DesignWords.place(of: warning)
            guard let better = warning.suggestedValue else {
                let text = TextBlock()
                text.text = "\(place). Try another background."
                text.textWrapping = .wrap
                warnings.children.append(text)
                continue
            }
            let button = Button()
            button.content = "\(place): use \(better)"
            button.onClick { [weak self] in
                self?.model.fix(warning)
                self?.update()
            }
            warnings.children.append(button)
        }
    }
}
