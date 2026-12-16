import SwiftUI
import AppKit
import AnglesiteCore

/// The New Site template chooser (#1071) — the iWork model: one question (which template),
/// then the site scaffolds as "Untitled" into the default location and opens in the preview.
/// Presented from SitesLauncherView; calls `onComplete(siteID)` when the site is scaffolded
/// and registered.
struct NewSiteWizard: View {
    @Bindable var model: NewSiteWizardModel
    /// The Cloudflare sign-in behind connecting an existing EmDash site (#2308).
    let emdashSignIn: EmDashSignInModel
    let scaffolder: SiteScaffolder
    let templateURL: URL
    let onComplete: (String) -> Void
    let onCancel: () -> Void

    /// The EmDash site to connect, while the owner confirms what connecting does (#2106).
    @State private var confirmingConnect: EmDashInstall?

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            footer
        }
        .frame(width: 720, height: 480)
        // The scaffold pipeline isn't cancellable — block Esc/interactive dismissal once it starts.
        .interactiveDismissDisabled(model.step == .building)
        .alert(
            String(localized: "Connect “\(confirmingConnect?.workerName ?? "")”?"),
            isPresented: Binding(get: { confirmingConnect != nil }, set: { if !$0 { confirmingConnect = nil } }),
            presenting: confirmingConnect
        ) { _ in
            Button("Connect") { startBuild() }
            Button("Cancel", role: .cancel) {}
        } message: { install in
            Text(EmDashSetupRow.connectMessage(for: install))
        }
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .chooser:  chooserStep
        case .building: buildingStep
        }
    }

    private var chooserStep: some View {
        HStack(alignment: .top, spacing: 0) {
            categorySidebar
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Text("Choose a Template").font(.title2.bold())
                if model.draft.siteKind == .emdash {
                    // Consequences for the owner's site, not mechanics (decision D1, #2050).
                    if model.connectsExistingEmDash {
                        Text("Your writers keep signing in to your EmDash site as they do now. Its articles stay in EmDash, and the website shows them with the design you choose here, starting the first time you publish it.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Your writers sign in to EmDash in their browser to write, edit, and publish articles. You keep the website's design here, and Anglesite sets up EmDash for you the first time you publish the website.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    EmDashSetupRow(model: model, signIn: emdashSignIn)
                }
                if model.filteredThemes.isEmpty {
                    emptyCategoryState
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))], spacing: 12) {
                            ForEach(model.filteredThemes) { theme in
                                ThemeChooserCard(
                                    theme: theme,
                                    templateURL: templateURL,
                                    isSelected: model.draft.themeID == theme.id,
                                    onSelect: { model.draft.themeID = theme.id },
                                    onCreate: {
                                        model.draft.themeID = theme.id
                                        create()
                                    }
                                )
                            }
                        }
                    }
                }
            }.padding(24)
        }
    }

    /// The six chooser categories (`NewSiteWizardModel.chooserCategories`), presented as a
    /// standard macOS sidebar `List` (matching `IntegrationWizard`'s picker convention) rather
    /// than hand-rolled buttons — `List(selection:)` gives arrow-key navigation, the system
    /// sidebar selection appearance, and VoiceOver container semantics for free, and makes each
    /// row's clickable area and visible highlight the same rect by construction.
    private var categorySidebar: some View {
        List(NewSiteWizardModel.chooserCategories, id: \.self, selection: categorySelection) { category in
            Label(category.label, systemImage: category.symbol)
        }
        .listStyle(.sidebar)
        .frame(width: 160)
    }

    /// Adapts `model.selectedCategory` (non-optional, always has a value) to the
    /// `Binding<SiteType?>` `List(selection:)` requires, routing every change through
    /// `model.selectCategory(_:)` so category switches keep applying the model's pre-selection
    /// rules. `List` only ever sets this to a row's value or `nil` (deselect); a `nil` write is
    /// ignored so the sidebar always shows a selected category, matching this chooser's
    /// always-one-category-active design.
    private var categorySelection: Binding<SiteType?> {
        Binding(
            get: { model.selectedCategory },
            set: { newValue in
                guard let newValue else { return }
                model.selectCategory(newValue)
            }
        )
    }

    /// Shown when a category has no matching themes yet (every non-Blank category, until
    /// #1179 slice 4 ports real themes into it) — an empty grid with no explanation would
    /// read as a bug.
    private var emptyCategoryState: some View {
        VStack {
            Spacer()
            Text("No themes in this category yet").font(.callout).foregroundStyle(.secondary)
            Spacer()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var buildingStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Building your website\u{2026}").font(.title2.bold())
            // One row per problem: a repeated warning adds only to Show Details (#2463 review).
            let rows = ScaffoldProblemCopy.visibleRows(model.progress)
            ForEach(Array(rows.enumerated()), id: \.offset) { index, s in
                ScaffoldStepRow(step: s, text: label(for: s, isLatest: index == rows.count - 1),
                                isLatest: index == rows.count - 1)
            }
            if case .failed(_, let problem, _) = model.fatal {
                let msg = ScaffoldProblemCopy.text(for: problem)
                StatusLabel(msg, tone: .danger).font(.caption).textSelection(.enabled)
                    .accessibilityLabel("Build failed")
                    .accessibilityValue(msg)
            }
            if model.completedSiteID != nil && model.hasWarnings {
                Text("Your website was created, but something above needs attention before it can preview. You can open it anyway and fix it from the website window.")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .accessibilityLabel("Your website was created with warnings. You can open it anyway and fix it from the website window.")
            }
            // The raw text behind each warning or failure row (#2292).
            if let detail = ScaffoldProblemCopy.details(of: model.progress) {
                FailureDetailsView(detail: detail)
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The text of one progress row (#2296): past tense for finished steps, present participle
    /// with an ellipsis for a step still going on. The row's symbol, not this text, says whether
    /// the step warned or failed.
    private func label(for step: SiteScaffolder.ScaffoldStep, isLatest: Bool) -> String {
        switch step {
        case .creatingFolder:    return String(localized: "Created the website file")
        case .copyingTemplate:   return String(localized: "Copied the template")
        case .applyingTheme:     return String(localized: "Applied your theme")
        case .writingContent:    return String(localized: "Prepared the starter content")
        case .installing:        return isLatest ? String(localized: "Installing…") : String(localized: "Started installing")
        case .registering:       return isLatest
            ? String(localized: "Adding the website to your list…")
            : String(localized: "Added the website to your list")
        case .warning(_, let problem, _): return ScaffoldProblemCopy.text(for: problem)
        case .failed(_, let problem, _):  return ScaffoldProblemCopy.text(for: problem)
        case .done:              return String(localized: "Done")
        }
    }

    /// Who writes for the site (#2050): chosen once, at creation — the kind is recorded in the
    /// package and can't be changed later, so it's asked here rather than in Website Settings.
    private var siteKindPicker: some View {
        Picker("Writers:", selection: $model.draft.siteKind) {
            ForEach(NewSiteWizardModel.siteKindChoices, id: \.self) { kind in
                Text(Self.siteKindLabel(kind)).tag(kind)
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .help("Who writes this website's articles. This can't be changed after the website is created.")
        // `.help` isn't reliably announced by VoiceOver, so the can't-change caveat goes here too.
        .accessibilityHint("Who writes this website's articles. This can't be changed after the website is created.")
    }

    private static func siteKindLabel(_ kind: AnglesitePackage.SiteKind) -> String {
        switch kind {
        case .emdash: return String(localized: "A team, in EmDash")
        case .anglesite, .unrecognized: return String(localized: "Me, in Anglesite")
        }
    }

    @ViewBuilder private var footer: some View {
        HStack {
            if model.step != .chooser { Spacer() }
            // No Cancel once building starts: the scaffold pipeline isn't cancellable and
            // always reaches .done or .failed (failure shows Close below), so cancelling
            // mid-build would leak the in-flight work and the MAS security scope.
            if model.step == .chooser {
                siteKindPicker
                Spacer()
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") { create() }
                    .keyboardShortcut(.defaultAction).disabled(!model.canCreate)
            } else if let id = model.completedSiteID, model.hasWarnings {
                Button("Open Website Anyway") { onComplete(id) }.keyboardShortcut(.defaultAction)
            } else if model.completedSiteID == nil && model.fatal != nil {
                Button("Close") { onCancel() }
            }
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func create() {
        guard model.canCreate else { return }
        // Connecting an EmDash site the owner already has changes that site, so they confirm
        // what it does first (#2106).
        if let install = model.emdashInstallToConnect {
            confirmingConnect = install
            return
        }
        startBuild()
    }

    private func startBuild() {
        guard model.canCreate else { return }
        // Auto-open only on a clean build; with warnings, stay put so the owner sees them (#229).
        Task {
            _ = await model.build(using: scaffolder)
            if model.didCompleteCleanly, let id = model.completedSiteID { onComplete(id) }
        }
    }
}

/// One selectable template card in the chooser grid — owns its own hover state so each
/// `ForEach` item tracks the mouse independently rather than sharing one flag across the grid
/// (#677).
private struct ThemeChooserCard: View {
    let theme: Theme
    let templateURL: URL
    let isSelected: Bool
    let onSelect: () -> Void
    let onCreate: () -> Void

    @State private var isHovering = false
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHoverActive: Bool { isHovering && controlActiveState != .inactive && !isSelected }

    var body: some View {
        Button(action: onSelect) {
            ThemePreviewCard(theme: theme, templateURL: templateURL, isSelected: isSelected, isHoverActive: isHoverActive)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Double-click = choose and create, the document-chooser convention.
        .simultaneousGesture(TapGesture(count: 2).onEnded(onCreate))
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: isHoverActive)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(theme.name). \(theme.blurb)")
        .accessibilityValue(isSelected ? "Selected" : "")
    }
}

/// One template card: a miniature page mock (nav bar, hero block, text lines) drawn from the
/// theme's own palette, so each card previews a page rather than a bare swatch strip (#1071).
private struct ThemePreviewCard: View {
    let theme: Theme
    let templateURL: URL
    let isSelected: Bool
    let isHoverActive: Bool

    private var primary: Color { Color(hex: theme.cssVars["color-primary"] ?? "#333333") }
    private var accent: Color { Color(hex: theme.cssVars["color-accent"] ?? "#888888") }

    /// Loaded synchronously — pack thumbnails are small, committed, bundle-local PNGs (same
    /// assumption `WebsiteIconInstaller` makes for site icons), so there's no async/loading
    /// state to model.
    private var thumbnailImage: NSImage? {
        guard let thumbnail = theme.thumbnail else { return nil }
        return NSImage(contentsOf: templateURL.appendingPathComponent(thumbnail))
    }

    private var borderColor: Color {
        if isSelected { return Color.accentColor }
        if isHoverActive { return Color.accentColor.opacity(0.4) }
        return Color.clear
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let thumbnailImage {
                    Image(nsImage: thumbnailImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                } else {
                    syntheticMock
                }
            }
            Text(theme.name).font(.subheadline.bold())
            Text(theme.blurb).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(isHoverActive ? Color.accentColor.opacity(0.08) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderColor, lineWidth: 2))
    }

    /// The two-color miniature page mock for CSS-var themes (#1071) — unchanged from before
    /// thumbnails existed, just extracted so `body` can branch on `thumbnailImage`.
    private var syntheticMock: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Circle().fill(accent).frame(width: 6, height: 6)
                Capsule().fill(Color.white.opacity(0.9)).frame(width: 34, height: 4)
                Spacer()
            }
            .padding(6)
            .background(primary)
            RoundedRectangle(cornerRadius: 2).fill(accent.opacity(0.85)).frame(height: 22)
                .padding(.horizontal, 6)
            Capsule().fill(Color.primary.opacity(0.5)).frame(width: 70, height: 4)
                .padding(.horizontal, 6)
            Capsule().fill(Color.primary.opacity(0.25)).frame(height: 3)
                .padding(.horizontal, 6)
            Capsule().fill(Color.primary.opacity(0.25)).frame(width: 90, height: 3)
                .padding(.horizontal, 6).padding(.bottom, 8)
        }
        .background(Color(NSColor.textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
        .accessibilityHidden(true)
    }
}

/// Minimal hex -> Color for theme cards (#rrggbb). Also used by ThemeApplyWizard — keep it
/// here (module-internal) when refactoring this file.
extension Color {
    init(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var rgb: UInt64 = 0
        Scanner(string: h).scanHexInt64(&rgb)
        self = Color(.sRGB,
                     red: Double((rgb >> 16) & 0xFF) / 255,
                     green: Double((rgb >> 8) & 0xFF) / 255,
                     blue: Double(rgb & 0xFF) / 255)
    }
}
