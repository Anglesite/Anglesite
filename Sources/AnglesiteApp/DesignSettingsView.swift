// Sources/AnglesiteApp/DesignSettingsView.swift
import SwiftUI
import AnglesiteCore

/// Website ▸ Design Settings… (#2555): a form over the site's `DESIGN.md` — name, colours, fonts,
/// corners and Always/Never rules, the fields a design-system generator asks for. The logic is in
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
                }
                Section("Shape") {
                    Picker("Corners", selection: $model.corners) {
                        Text("Square").tag(DesignSettingsModel.Corners.square)
                        Text("Slightly rounded").tag(DesignSettingsModel.Corners.slight)
                        Text("Rounded").tag(DesignSettingsModel.Corners.rounded)
                        Text("Pill buttons").tag(DesignSettingsModel.Corners.pill)
                        if model.corners == .custom {
                            Text("As in your design file").tag(DesignSettingsModel.Corners.custom)
                        }
                    }
                }
                Section {
                    LabeledContent("Always") {
                        TextEditor(text: $model.alwaysRules).frame(minHeight: 48)
                    }
                    LabeledContent("Never") {
                        TextEditor(text: $model.neverRules).frame(minHeight: 48)
                    }
                } header: {
                    Text("Rules")
                } footer: {
                    Text("One rule per line. Anglesite's writing help and other tools that edit your website follow them.")
                }
            }
            .formStyle(.grouped)

            HStack {
                if case .failure? = model.saveResult {
                    Label("Anglesite couldn't save the design settings. Your changes are still here, so you can click Save to try again.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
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
