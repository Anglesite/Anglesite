// Sources/AnglesiteApp/ThemeApplyWizard.swift
import SwiftUI
import UniformTypeIdentifiers
import AnglesiteCore

struct ThemeApplyWizard: View {
    @Bindable var model: ThemeApplyWizardModel
    /// Called when the owner dismisses a finished wizard (the applying step's "Done" button).
    /// The caller nils its `.sheet(item:)` model, matching every other wizard/sheet in
    /// `SiteWindow` (`IntegrationWizard`'s `onClose`, `EmailSetupSheetView`'s `onDone`) rather
    /// than relying on `@Environment(\.dismiss)` to clear an item-bound sheet's identity.
    let onDone: () -> Void

    private let columns = [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 12)]

    /// Drives the design-file step's open panel (#2555).
    @State private var isChoosingDesignFile = false
    /// Set when the chosen design file could not be read as text.
    @State private var designFileUnreadable = false

    /// Markdown and plain text: a `DESIGN.md` is either, depending on what saved it.
    private static let designFileTypes: [UTType] =
        [UTType("net.daringfireball.markdown"), UTType.plainText].compactMap { $0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                switch model.step {
                case .pickSource: pickSourceStep
                case .pickBuiltIn: pickBuiltInStep
                case .browseFreedesignmd: browseFreedesignmdStep
                case .pickDesignFile: pickDesignFileStep
                case .review: reviewStep
                case .applying: applyingStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack {
                if model.step != .pickSource, model.step != .applying {
                    Button("Back") { model.back() }
                }
                Spacer()
                if model.step == .review {
                    Button("Apply") { Task { await model.apply() } }
                        .buttonStyle(.borderedProminent)
                } else if model.step != .applying {
                    Button("Continue") { Task { await model.advance() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canContinue)
                }
            }
        }
        .padding(20)
        .frame(width: 480, height: 420)
    }

    private var pickSourceStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Source", selection: Binding(get: { model.source }, set: { model.source = $0 })) {
                Text("Built-in themes").tag(ThemeApplyWizardModel.Source?.some(.builtIn))
                Text("Browse freedesignmd.com").tag(ThemeApplyWizardModel.Source?.some(.freedesignmd))
                Text("Use a design file").tag(ThemeApplyWizardModel.Source?.some(.designFile))
            }
            .pickerStyle(.radioGroup)
        }
    }

    private var pickBuiltInStep: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(model.catalog.themes) { theme in
                    ThemeApplyCard(theme: theme, isSelected: model.selectedBuiltInID == theme.id) {
                        model.selectedBuiltInID = theme.id
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var browseFreedesignmdStep: some View {
        Group {
            if let error = model.fetchError {
                FailureNote(failure: DesignApplyFailure.fetchFailure(error), font: .callout)
            } else if model.freedesignmdCandidates.isEmpty {
                ProgressView("Searching freedesignmd.com…")
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    List(model.freedesignmdCandidates, selection: Binding(
                        get: { model.selectedFreedesignmdSlug },
                        set: { model.selectedFreedesignmdSlug = $0 }
                    )) { system in
                        Text(system.name).tag(system.slug)
                    }
                    if model.isReadingFreedesignmdDesign {
                        ProgressView("Reading the design system…")
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    /// The design-file step: the site's own `DESIGN.md` when it has one, or a file the owner
    /// chooses — for example one made with a design-system generator (#2555).
    private var pickDesignFileStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let file = model.designFile {
                Text(verbatim: file.document.name ?? file.fileName).font(.headline)
                if file.isSiteFile {
                    Text("This is the design file already in your website.")
                        .foregroundStyle(.secondary)
                }
                if file.mapping.isEmpty {
                    Text("This file has no colors, fonts or corner sizes that Anglesite can use.")
                        .foregroundStyle(.secondary)
                } else {
                    DesignFileSwatches(cssVars: model.effectiveCSSVars)
                }
            } else {
                Text("Choose a design file, for example one made with a design system generator.")
                    .foregroundStyle(.secondary)
            }
            if designFileUnreadable {
                Text("Anglesite couldn't read that file. Choose a text or Markdown file.")
                    .foregroundStyle(.secondary)
            }
            if model.designFile == nil {
                Button("Choose File…") { isChoosingDesignFile = true }
            } else {
                Button("Choose Another File…") { isChoosingDesignFile = true }
            }
        }
        .fileImporter(isPresented: $isChoosingDesignFile, allowedContentTypes: Self.designFileTypes) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let markdown = try? String(contentsOf: url, encoding: .utf8) {
                designFileUnreadable = false
                model.loadDesignFile(markdown: markdown, fileName: url.lastPathComponent)
            } else {
                designFileUnreadable = true
            }
        }
    }

    private var reviewStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.source {
            case .builtIn:
                if let theme = model.selectedBuiltInTheme {
                    Text(theme.name).font(.headline)
                    Text(theme.blurb).foregroundStyle(.secondary)
                    contrastSection
                }
            case .freedesignmd:
                if let slug = model.selectedFreedesignmdSlug {
                    let name = model.freedesignmdCandidates.first { $0.slug == slug }?.name
                    Text(verbatim: name ?? model.freedesignmdDesign?.document.name ?? slug).font(.headline)
                    if let file = model.freedesignmdDesign, !file.mapping.isEmpty {
                        if let description = file.document.description {
                            Text(verbatim: description).foregroundStyle(.secondary)
                        }
                        DesignFileSwatches(cssVars: model.effectiveCSSVars)
                        if model.importedDesignPrefersDarkMode {
                            Text("This system is designed for dark mode. Your website uses its light colors, and its dark colors in dark mode.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        contrastSection
                    } else {
                        Text("Anglesite couldn't read this design system's colors and fonts. Applying it saves only its description.")
                            .foregroundStyle(.secondary)
                    }
                }
            case .designFile:
                if let file = model.designFile {
                    Text(verbatim: file.document.name ?? file.fileName).font(.headline)
                    if let description = file.document.description {
                        Text(verbatim: description).foregroundStyle(.secondary)
                    }
                    if !file.mapping.unusedTokens.isEmpty || !file.mapping.rejected.isEmpty {
                        Text("Some settings in this file, such as motion or components, aren't used yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    contrastSection
                }
            case nil: EmptyView()
            }
        }
    }

    /// Advisory readability findings for the selected theme's colours (#2021). Never blocks Apply;
    /// each row shows the pairing as it would render and offers a one-click fix, so the owner
    /// judges by eye rather than by a contrast ratio.
    @ViewBuilder
    private var contrastSection: some View {
        let findings = model.contrastFindings
        if !findings.isEmpty {
            Divider().padding(.vertical, 4)
            HStack {
                Text("Readability").font(.subheadline.bold())
                Spacer()
                if findings.contains(where: { $0.suggestedValue != nil }) {
                    Button("Fix All") { model.fixAllContrast() }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(findings) { finding in
                        ContrastFindingRow(finding: finding) { model.fixContrast(finding) }
                    }
                }
            }
            // Up to seven rows; keep Back/Apply on screen in the fixed-size sheet.
            .frame(maxHeight: 140)
            Group {
                if model.source == .designFile {
                    Text("You can still apply this design as it is.")
                } else {
                    Text("You can still apply this theme as it is.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        // Dark-mode findings get one line rather than rows: each row's sample and wording are
        // for the light page. Fix All fixes both palettes.
        let darkFindings = model.darkContrastFindings
        if !darkFindings.isEmpty {
            HStack {
                Text("Some colors are hard to read in dark mode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                // The upper Fix All shows only when a light finding has a fix; this one covers
                // every other case where a dark finding has one, so one of the two always shows.
                if !findings.contains(where: { $0.suggestedValue != nil }),
                   darkFindings.contains(where: { $0.suggestedValue != nil }) {
                    Button("Fix All") { model.fixAllContrast() }
                }
            }
        }
        if !model.uncheckedColorSlots.isEmpty {
            Text("Some colors in this file couldn't be checked for readability.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var applyingStep: some View {
        VStack(spacing: 12) {
            switch model.applyResult {
            case .none:
                ProgressView("Applying…")
            case .success(let applied):
                if model.source == .designFile {
                    Label("Design applied.", systemImage: "checkmark.circle.fill")
                        .labelStyle(.status(.success))
                } else {
                    Label("Theme applied.", systemImage: "checkmark.circle.fill")
                        .labelStyle(.status(.success))
                }
                if model.source == .designFile, !applied.skippedNotices.isEmpty {
                    Group {
                        if applied.writtenFiles.contains("DESIGN.md") {
                            Text("Your website's own design file was kept, with its colors and fonts updated.")
                        } else {
                            Text("Your website's own design file was kept as it is.")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                Button("Done") { onDone() }
            case .failure(let error):
                FailureNote(failure: DesignApplyFailure.failure(error, surface: .themeWizard), font: .callout)
            }
        }
    }
}

/// One readability finding: the pairing as it renders now, what's affected, and — when a
/// readable colour exists — a preview of the fix beside its Fix button.
private struct ContrastFindingRow: View {
    let finding: DesignTokenContrastFinding
    let onFix: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ContrastSample(foreground: finding.foreground, background: finding.background)
            Image(systemName: finding.severity == .error ? "exclamationmark.triangle.fill" : "exclamationmark.circle")
                .foregroundStyle(finding.severity == .error ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            message.font(.callout)
            Spacer()
            if let fixed = fixedColors {
                Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                ContrastSample(foreground: fixed.foreground, background: fixed.background)
                Button("Fix", action: onFix)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The pairing's colours after the fix: the suggestion replaces whichever side the fix adjusts
    /// (the foreground, or the primary fill for button labels).
    private var fixedColors: (foreground: String, background: String)? {
        guard let suggested = finding.suggestedValue else { return nil }
        return finding.pair.adjustedToken == finding.pair.foregroundToken
            ? (suggested, finding.background)
            : (finding.foreground, suggested)
    }

    /// One whole sentence per place and severity, so each translates as a unit. Warnings only
    /// occur for links and button labels.
    @ViewBuilder
    private var message: some View {
        switch (finding.pair.place, finding.severity) {
        case (.bodyText, _): Text("Body text will be hard to read")
        case (.secondaryText, _): Text("Secondary text will be hard to read")
        case (.cardText, _): Text("Text on cards will be hard to read")
        case (.cardSecondaryText, _): Text("Secondary text on cards will be hard to read")
        case (.links, .error): Text("Links will be hard to read")
        case (.links, .warning): Text("Links may be hard to read at small sizes")
        case (.buttonLabels, .error): Text("Button labels will be hard to read")
        case (.buttonLabels, .warning): Text("Button labels may be hard to read at small sizes")
        case (.cardLinks, .error): Text("Links on cards will be hard to read")
        case (.cardLinks, .warning): Text("Links on cards may be hard to read at small sizes")
        }
    }
}

/// The colours a design file sets, as a row of swatches — what the owner is about to apply,
/// seen rather than read as a list of values.
private struct DesignFileSwatches: View {
    let cssVars: [String: String]

    private static let order = ["color-primary", "color-accent", "color-background", "color-surface", "color-text"]

    /// `true` for a `#rrggbb` value, the one form a swatch can draw.
    private static func isSwatch(_ value: String?) -> Bool {
        guard let value else { return false }
        return value.hasPrefix("#") && value.count == 7
    }

    var body: some View {
        HStack(spacing: 4) {
            // Keyed by token name, not colour: two tokens often share one (primary and accent in
            // most freedesignmd systems), and SwiftUI needs unique IDs.
            ForEach(Self.order.filter { Self.isSwatch(cssVars[$0]) }, id: \.self) { token in
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(hex: cssVars[token] ?? ""))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.3)))
                    .frame(width: 24, height: 24)
            }
        }
        .accessibilityHidden(true)
    }
}

/// "Aa" drawn in a pairing's colours — the owner judges readability by eye, not by ratio.
private struct ContrastSample: View {
    let foreground: String
    let background: String

    var body: some View {
        Text(verbatim: "Aa")
            .font(.callout.bold())
            .foregroundStyle(Color(hex: foreground))
            .frame(width: 36, height: 24)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(hex: background)))
            .accessibilityHidden(true)
    }
}

/// One selectable built-in theme card — owns its own hover state so each `ForEach` item tracks
/// the mouse independently rather than sharing one flag across the grid (#677).
private struct ThemeApplyCard: View {
    let theme: Theme
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovering = false
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHoverActive: Bool { isHovering && controlActiveState != .inactive && !isSelected }

    private var fillColor: Color {
        if isSelected { return Color.accentColor.opacity(0.15) }
        if isHoverActive { return Color.accentColor.opacity(0.08) }
        return Color.gray.opacity(0.08)
    }

    private var strokeColor: Color {
        if isSelected { return Color.accentColor }
        if isHoverActive { return Color.accentColor.opacity(0.4) }
        return Color.clear
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(theme.swatch, id: \.self) { hex in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(hex: hex))
                            .frame(width: 24, height: 24)
                    }
                }
                Text(theme.name)
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                Text(theme.blurb)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(fillColor))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(strokeColor, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: isHoverActive)
    }
}
