// Sources/AnglesiteApp/DesignSettingsView.swift
import SwiftUI
import UniformTypeIdentifiers
import AnglesiteCore

/// Website ▸ Design Settings… (#2555): a form over the site's `DESIGN.md` — name, colours, fonts,
/// text size, corners, shadows, page width and Always/Never rules, the fields a design-system
/// generator asks for. Each color has a value for light mode and one for dark mode, side by side. The logic is in
/// `DesignSettingsModel` (AnglesiteCore), so this view only lays out fields.
struct DesignSettingsView: View {
    @Bindable var model: DesignSettingsModel
    /// Called after a successful save; the caller closes the sheet.
    let onDone: () -> Void
    /// What the last export or import could not do.
    @State private var tokensNote: String?
    @State private var isChoosingTokens = false
    /// What the chosen file changes, for the question before the form takes it.
    @State private var tokensImport: TokensImport?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Design") {
                    TextField("Name", text: $model.name)
                    TextField("Description", text: $model.summary, axis: .vertical)
                        .lineLimit(1...3)
                }
                Section("Colors") {
                    samples
                    if model.offersDarkColors { columnTitles }
                    ForEach(rowTokens, id: \.self) { colorRow($0) }
                    readability
                    themeColors
                }
                Section("Fonts") {
                    TextField("Headings", text: $model.headingFont)
                    TextField("Body text", text: $model.bodyFont)
                    if model.offersSizes, !model.heldBackSizeTokens.contains("font-size-body") {
                        Picker("Text size", selection: $model.textSize) {
                            Text("Small").tag(DesignSettingsModel.TextSize.small)
                            Text("Standard").tag(DesignSettingsModel.TextSize.standard)
                            Text("Large").tag(DesignSettingsModel.TextSize.large)
                            Text("Extra large").tag(DesignSettingsModel.TextSize.extraLarge)
                            if model.offersCustomTextSize {
                                Text("As in your design file").tag(DesignSettingsModel.TextSize.custom)
                            }
                        }
                    }
                }
                Section("Shape") {
                    Picker("Corners", selection: $model.corners) {
                        Text("Square").tag(DesignSettingsModel.Corners.square)
                        Text("Slightly rounded").tag(DesignSettingsModel.Corners.slight)
                        Text("Rounded").tag(DesignSettingsModel.Corners.rounded)
                        Text("Pill buttons").tag(DesignSettingsModel.Corners.pill)
                        if model.offersCustomCorners {
                            Text("As in your design file").tag(DesignSettingsModel.Corners.custom)
                        }
                    }
                    if model.offersSizes, model.heldBackSizeTokens.isDisjoint(with: ["shadow-sm", "shadow-md"]) {
                        Picker("Shadows", selection: $model.shadows) {
                            Text("None").tag(DesignSettingsModel.Shadows.flat)
                            Text("Soft").tag(DesignSettingsModel.Shadows.soft)
                            Text("Strong").tag(DesignSettingsModel.Shadows.strong)
                            if model.offersCustomShadows {
                                Text("As in your design file").tag(DesignSettingsModel.Shadows.custom)
                            }
                        }
                    }
                }
                if model.offersPhotoColors {
                    Section {
                        Toggle("Match photos to the theme", isOn: $model.matchesPhotos)
                    } header: {
                        Text("Photos")
                    } footer: {
                        Text("Turn this off to show your photos in their own colors.")
                    }
                }
                if model.offersSizes {
                    if !model.heldBackSizeTokens.contains("content-width") {
                        Section("Layout") {
                            Picker("Page width", selection: $model.pageWidth) {
                                Text("Narrow").tag(DesignSettingsModel.PageWidth.narrow)
                                Text("Standard").tag(DesignSettingsModel.PageWidth.standard)
                                Text("Wide").tag(DesignSettingsModel.PageWidth.wide)
                                Text("Full window").tag(DesignSettingsModel.PageWidth.full)
                                if model.offersCustomPageWidth {
                                    Text("As in your design file").tag(DesignSettingsModel.PageWidth.custom)
                                }
                            }
                        }
                    }
                } else {
                    olderSiteSizes
                }
                Section {
                    LabeledContent("Always") {
                        if model.alwaysRulesLocked {
                            lockedRulesNote
                        } else {
                            TextEditor(text: $model.alwaysRules).frame(minHeight: 48)
                        }
                    }
                    LabeledContent("Never") {
                        if model.neverRulesLocked {
                            lockedRulesNote
                        } else {
                            TextEditor(text: $model.neverRules).frame(minHeight: 48)
                        }
                    }
                } header: {
                    Text("Rules")
                } footer: {
                    Text("One rule per line. Anglesite's writing help and other tools that edit your website follow them.")
                }
                Section {
                    LabeledContent("Design tokens") {
                        HStack {
                            Button("Import Tokens…") { isChoosingTokens = true }
                            Button("Export Tokens…", action: exportTokens)
                        }
                    }
                    if let tokensNote {
                        Text(verbatim: tokensNote).font(.callout).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Other Design Tools")
                } footer: {
                    Text("A file with colors, fonts and sizes, from and for tools such as Figma and Penpot.")
                }
            }
            .formStyle(.grouped)

            HStack {
                if case .failure(let error)? = model.saveResult {
                    FailureNote(failure: DesignApplyFailure.failure(error, surface: .designSettings), font: .callout)
                }
                Spacer()
                Button("Save") {
                    model.save()
                    if case .success? = model.saveResult { onDone() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.hasChanges)
            }
            .padding(16)
        }
        .frame(width: 640, height: 680)
        .fileImporter(isPresented: $isChoosingTokens, allowedContentTypes: Self.tokenFileTypes, onCompletion: readTokens)
        .sheet(item: $tokensImport) { file in
            TokensImportSheet(file: file) { model.use(file.changes) }
        }
    }

    private static let tokenFileTypes = [UTType.json, UTType(filenameExtension: "tokens")].compactMap { $0 }

    private func readTokens(_ result: Result<URL, Error>) {
        tokensNote = nil
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let found = model.changes(from: try DesignTokensImport(data: Data(contentsOf: url)))
            if found.changes.isEmpty {
                tokensNote = String(localized: "This file has no value that your website can use and doesn't have yet.")
            } else {
                tokensImport = TokensImport(changes: found.changes, unused: found.unused)
            }
        } catch DesignTokensImport.Failure.needsOtherFiles {
            tokensNote = String(localized: "This file only points to other files. Choose one that has the colors and sizes in it.")
        } catch {
            tokensNote = String(localized: "Anglesite can't read this file. Choose a file with design tokens from a design tool or from another website.")
        }
    }

    private func exportTokens() {
        tokensNote = nil
        do {
            let export = try model.tokensExport()
            let panel = NSSavePanel()
            panel.title = String(localized: "Export Tokens")
            panel.nameFieldStringValue = "Design.\(export.fileExtension)"
            panel.allowedContentTypes = [.json]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try export.data.write(to: url, options: .atomic)
            if !export.cssOnly.isEmpty {
                let names = export.cssOnly.map { "--\($0)" }.formatted(.list(type: .and))
                tokensNote = String(localized: "Other tools can't read these values, because the format has no place for them: \(names)")
            }
        } catch {
            tokensNote = String(localized: "Anglesite couldn't save the file. Try again.")
        }
    }

    /// Shown in place of the text size, shadows and page width fields on a site made before the
    /// template read them: a note and a button that adds the rules (`DesignSettingsModel.turnOnSizes()`).
    private var olderSiteSizes: some View {
        Section("Layout") {
            Text("Your website was made before Anglesite could set text size, shadows and page width. To turn them on, Anglesite adds a short, marked block to the end of your website's style sheet.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if case .writeFailed(let message)? = model.sizesFailure {
                Label("Anglesite couldn't change your style sheet: \(message)", systemImage: "exclamationmark.triangle")
                    .font(.callout)
            }
            Button("Turn On Text Size, Shadows and Page Width") {
                model.turnOnSizes()
            }
        }
    }

    /// Shown in place of a rules editor when the file's rules are more than a list of lines.
    private var lockedRulesNote: some View {
        Text("These rules aren't a simple list, so you can change them only in DESIGN.md.")
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    /// A small page in each mode, because the sheet covers the preview.
    @ViewBuilder
    private var samples: some View {
        HStack(alignment: .top, spacing: 12) {
            if model.offersDarkColors {
                DesignSample(title: Text("Light"), colors: model.sampleColors(dark: false))
                DesignSample(title: Text("Dark"), colors: model.sampleColors(dark: true))
            } else {
                DesignSample(title: Text("Your website"), colors: model.sampleColors(dark: false))
            }
        }
        if !model.offersDarkColors {
            Text("Your website's style sheet has no dark mode. Visitors see these colors at all times.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var columnTitles: some View {
        HStack(spacing: 12) {
            Spacer()
            Text("Light").frame(width: ColorCell.width, alignment: .leading)
            Text("Dark").frame(width: ColorCell.width, alignment: .leading)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        // Each field's own label says its mode.
        .accessibilityHidden(true)
    }

    /// One row for each color, and one for links in dark mode when they have a color of their own.
    private var rowTokens: [String] {
        var tokens = model.colors.map(\.token)
        if model.darkColors.contains(where: { $0.token == "color-link-dark" }) {
            tokens.insert("color-link-dark", at: 1)
        }
        return tokens
    }

    @ViewBuilder
    private func colorRow(_ token: String) -> some View {
        let name = Self.colorName(token)
        let light = model.colors.firstIndex { $0.token == token }.map { $model.colors[$0] }
        let dark = model.darkColors.firstIndex { $0.token == token || $0.token == "dark-\(token)" }
            .map { $model.darkColors[$0] }
        let fields = [light, dark].compactMap { $0?.wrappedValue.token }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(name)
                Spacer()
                if let light {
                    ColorCell(
                        field: light, label: Text("Light: \(name)"),
                        siteValue: model.siteValue(of: light.wrappedValue.token), lightValue: nil,
                        isHardToRead: isHardToRead(light.wrappedValue.token))
                } else {
                    Text("Same as main color")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: ColorCell.width, alignment: .leading)
                }
                if let dark {
                    ColorCell(
                        field: dark, label: Text("Dark: \(name)"),
                        siteValue: model.siteValue(of: dark.wrappedValue.token), lightValue: light?.wrappedValue.value,
                        isHardToRead: isHardToRead(dark.wrappedValue.token))
                }
            }
            if !model.invalidColorTokens.isDisjoint(with: fields) {
                Text("Use a color such as #1a2b3c.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let version = model.darkVersion(for: token) {
                HStack {
                    Text("The dark color did not change.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        model.useDarkVersion(for: token)
                    } label: {
                        Label {
                            Text("Use a Dark Version")
                        } icon: {
                            ColorDot(hex: version)
                        }
                    }
                }
            }
        }
    }

    private func isHardToRead(_ token: String) -> Bool {
        model.colorWarnings.contains { $0.token == token }
    }

    static func colorName(_ token: String) -> String {
        switch token {
        case "color-primary": String(localized: "Main color")
        case "color-link-dark": String(localized: "Links")
        case "color-accent": String(localized: "Accent color")
        case "color-background": String(localized: "Page background")
        case "color-surface": String(localized: "Card background")
        case "color-text": String(localized: "Text")
        case "color-text-muted": String(localized: "Secondary text")
        default: token
        }
    }

    /// Advisory readability rows (#2021): never blocks Save.
    @ViewBuilder
    private var readability: some View {
        let warnings = model.colorWarnings
        if !warnings.isEmpty {
            HStack {
                Label("Some text will be hard to read with these colors.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                Spacer()
                if warnings.filter({ $0.suggestedValue != nil }).count > 1 {
                    Button("Fix All") { model.fixAllContrast() }
                }
            }
            ForEach(warnings) { warning in
                HStack(spacing: 8) {
                    ContrastSample(foreground: warning.foreground, background: warning.background)
                    if warning.isDark {
                        Text("Dark: \(Self.place(of: warning))")
                    } else {
                        Text("Light: \(Self.place(of: warning))")
                    }
                    Spacer()
                    if let value = warning.suggestedValue {
                        Button {
                            model.fix(warning)
                        } label: {
                            Label {
                                Text("Fix")
                            } icon: {
                                ColorDot(hex: value)
                            }
                        }
                    } else {
                        Text("Try another background.")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
            }
        }
    }

    /// Whole phrases, so that each one translates as a unit.
    private static func place(of warning: DesignSettingsModel.ColorWarning) -> String {
        switch (warning.subject, warning.ground) {
        case (.text, .page): String(localized: "Text on the page")
        case (.text, .cards): String(localized: "Text on cards")
        case (.text, .pageAndCards): String(localized: "Text on the page and on cards")
        case (.secondaryText, .page): String(localized: "Secondary text on the page")
        case (.secondaryText, .cards): String(localized: "Secondary text on cards")
        case (.secondaryText, .pageAndCards): String(localized: "Secondary text on the page and on cards")
        case (.links, .page): String(localized: "Links on the page")
        case (.links, .cards): String(localized: "Links on cards")
        case (.links, .pageAndCards): String(localized: "Links on the page and on cards")
        case (.buttonLabels, _): String(localized: "Words on buttons")
        }
    }

    /// The way back to the colors of the site's theme. It changes the form only, so Cancel still
    /// leaves the site as it was.
    @ViewBuilder
    private var themeColors: some View {
        if let theme = model.themeName {
            let light = model.hasThemeColors(dark: false)
            let dark = model.hasThemeColors(dark: true)
            LabeledContent {
                Menu("Use the Theme's Colors") {
                    Button("Light Colors") { model.useThemeColors(dark: false) }
                        .disabled(light)
                    Button("Dark Colors") { model.useThemeColors(dark: true) }
                        .disabled(dark)
                    Divider()
                    Button("Light and Dark Colors") {
                        model.useThemeColors(dark: false)
                        model.useThemeColors(dark: true)
                    }
                    .disabled(light || dark)
                }
                .fixedSize()
                .disabled(light && dark)
            } label: {
                Text("Theme: \(theme)")
            }
        }
    }
}

/// What a file with design tokens changes.
private struct TokensImport: Identifiable {
    let id = UUID()
    let changes: [DesignTokensImport.Change]
    /// The tokens that the site has no use for.
    let unused: [String]
}

/// Shows each value that a file changes, before the form takes them.
private struct TokensImportSheet: View {
    let file: TokensImport
    let onUse: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This file changes ^[\(file.changes.count) value](inflect: true)").font(.headline)
            List(file.changes) { change in
                HStack {
                    Text(verbatim: name(of: change.token))
                    Spacer()
                    value(change.before).foregroundStyle(.secondary)
                    Image(systemName: "arrow.forward").accessibilityLabel("changes to")
                    value(change.after)
                }
                .accessibilityElement(children: .combine)
            }
            if !file.unused.isEmpty {
                Text("Your website has no place for ^[\(file.unused.count) other value](inflect: true) in this file.")
                    .font(.callout).foregroundStyle(.secondary)
                    .help(Text(verbatim: file.unused.joined(separator: "\n")))
            }
            Text("Your website changes when you click Save in Design Settings.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Use These Values") {
                    onUse()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 420)
    }

    private func name(of token: String) -> String {
        let light = token.hasPrefix("dark-") ? String(token.dropFirst("dark-".count)) : token
        let name = DesignSettingsView.colorName(light)
        guard name != light else { return "--\(token)" }
        return light == token && token != "color-link-dark" ? String(localized: "Light: \(name)") : String(localized: "Dark: \(name)")
    }

    private func value(_ css: String) -> some View {
        HStack(spacing: 4) {
            if css.hasPrefix("#") { ColorDot(hex: css) }
            Text(verbatim: css).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// One color in one mode: the value as text, which is what `DESIGN.md` and `global.css` hold, a color
/// well, and a sign when text in it or on it is hard to read.
private struct ColorCell: View {
    static let width: CGFloat = 164

    @Binding var field: DesignSettingsModel.ColorField
    let label: Text
    /// What the site has for this field, which stays when the field is empty.
    let siteValue: String?
    /// For a dark field: the light value, which dark mode uses when the site has no dark one.
    let lightValue: String?
    let isHardToRead: Bool

    private var prompt: Text? {
        if let siteValue { return Text(verbatim: siteValue) }
        return lightValue == nil ? nil : Text("As in light")
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField(text: $field.value, prompt: prompt) { label }
                .labelsHidden()
                .frame(width: 88)
            ColorPicker(selection: Binding(
                get: { CSSColor.parse(field.value.isEmpty ? siteValue ?? lightValue ?? "" : field.value) ?? .clear },
                set: { field.value = CSSColor.format($0) }
            ), supportsOpacity: false) { label }
            .labelsHidden()
            if isHardToRead {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Hard to read")
            }
        }
        .frame(width: Self.width, alignment: .leading)
    }
}

/// The color that a button will set.
private struct ColorDot: View {
    let hex: String

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color(hex: hex))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.secondary.opacity(0.4)))
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
    }
}

/// A small page in the site's colors: a heading, quiet text, a link, a button and a card.
private struct DesignSample: View {
    let title: Text
    let colors: DesignSettingsModel.SampleColors

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            title.font(.callout.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text("Heading").font(.title3.bold())
                Text("Secondary text").foregroundStyle(color(colors.secondaryText))
                if let link = colors.link {
                    Text("Link").underline().foregroundStyle(color(link))
                }
                Text("Button")
                    .bold()
                    .foregroundStyle(color(colors.buttonLabel))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(color(colors.button)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Card").bold()
                    Text("Secondary text").foregroundStyle(color(colors.secondaryText))
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(color(colors.card))
                .overlay(alignment: .leading) { color(colors.accent).frame(width: 3) }
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .font(.callout)
            .foregroundStyle(color(colors.text))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(color(colors.page)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3)))
        }
        // The fields say each color, and the warnings say what is hard to read.
        .accessibilityHidden(true)
    }

    /// A value that isn't hex can't be drawn here, and shows as gray.
    private func color(_ value: String) -> Color { CSSColor.parse(value) ?? .gray }
}

/// The Design Settings sheet: the form, a Cancel button, and — when there are unsaved changes —
/// a question before Cancel throws them away.
struct DesignSettingsSheet: View {
    let model: DesignSettingsModel
    /// Closes the sheet.
    let onClose: () -> Void
    @State private var confirmingDiscard = false

    var body: some View {
        NavigationStack {
            DesignSettingsView(model: model, onDone: onClose)
                .navigationTitle("Design Settings")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            if model.hasChanges { confirmingDiscard = true } else { onClose() }
                        }
                    }
                }
                .confirmationDialog(
                    "Discard your changes to the design settings?",
                    isPresented: $confirmingDiscard
                ) {
                    Button("Discard Changes", role: .destructive) { onClose() }
                    Button("Keep Editing", role: .cancel) {}
                }
        }
        .interactiveDismissDisabled(model.hasChanges)
    }
}
