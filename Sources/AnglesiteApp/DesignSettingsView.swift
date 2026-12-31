// Sources/AnglesiteApp/DesignSettingsView.swift
import SwiftUI
import AnglesiteCore

/// Website ▸ Design Settings… (#2555): a form over the site's `DESIGN.md` — name, colours, fonts,
/// text size, corners, shadows, page width and Always/Never rules, the fields a design-system
/// generator asks for. The logic is in
/// `DesignSettingsModel` (AnglesiteCore), so this view only lays out fields.
struct DesignSettingsView: View {
    @Bindable var model: DesignSettingsModel
    /// Called after a successful save; the caller closes the sheet.
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Design") {
                    TextField("Name", text: $model.name)
                    TextField("Description", text: $model.summary, axis: .vertical)
                        .lineLimit(1...3)
                }
                Section("Colors") {
                    ForEach($model.colors) { $field in
                        ColorRow(field: $field, isInvalid: model.invalidColorTokens.contains(field.token))
                    }
                    readability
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
        .frame(width: 520, height: 620)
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

    /// Advisory readability rows (#2021): never blocks Save.
    @ViewBuilder
    private var readability: some View {
        if !model.contrastFindings.isEmpty {
            HStack {
                Label("Some text will be hard to read with these colors.", systemImage: "exclamationmark.circle")
                    .font(.callout)
                Spacer()
                if model.contrastFindings.contains(where: { $0.suggestedValue != nil }) {
                    Button("Fix All") { model.fixAllContrast() }
                }
            }
        }
    }
}

/// One colour: a picker and the value as text, which is what `DESIGN.md` and `global.css` hold.
private struct ColorRow: View {
    @Binding var field: DesignSettingsModel.ColorField
    let isInvalid: Bool

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                TextField("Color", text: $field.value)
                    .labelsHidden()
                    .frame(width: 120)
                ColorPicker("Color", selection: Binding(
                    get: { CSSColor.parse(field.value) ?? .clear },
                    set: { field.value = CSSColor.format($0) }
                ), supportsOpacity: false)
                .labelsHidden()
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                label
                if isInvalid {
                    Text("Use a color such as #1a2b3c.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        switch field.token {
        case "color-primary": Text("Main color")
        case "color-accent": Text("Accent color")
        case "color-background": Text("Page background")
        case "color-surface": Text("Card background")
        case "color-text": Text("Text")
        case "color-text-muted": Text("Secondary text")
        default: Text(verbatim: field.token)
        }
    }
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
