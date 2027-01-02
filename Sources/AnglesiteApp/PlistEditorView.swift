import AppKit
import SwiftUI
import Charts
import AnglesiteCore

/// Website Settings' tab identity (#975 follow-up: internal, not `private`, so
/// `SiteWindowModel.openWebsiteSettings(landOn:)` and `PlistEditorModel.requestedTab` — both in
/// this module — can name a tab to land on from outside this view).
enum SettingsTab: String, CaseIterable, Identifiable {
    case website = "Website"
    case menu = "Menu"
    case analytics = "Analytics"
    case redirects = "Redirects"
    case licensing = "Licensing"
    case emailSecurity = "Email Security"
    case securityReports = "Security Reports"
    case social = "Social"
    case workers = "Workers"
    var id: Self { self }

    var symbolName: String {
        switch self {
        case .website: return "globe"
        case .menu: return "list.bullet.indent"
        case .analytics: return "chart.bar.xaxis"
        case .redirects: return "arrow.triangle.turn.up.right.diamond.fill"
        case .licensing: return "checkmark.seal"
        case .emailSecurity: return "envelope.badge.shield.half.filled"
        case .securityReports: return "doc.text.magnifyingglass"
        case .social: return "at"
        case .workers: return "bolt.fill"
        }
    }
}

struct PlistEditorView: View {
    @Bindable var model: PlistEditorModel
    /// Returns the main pane to the canvas (#714 v2 slice 2's Done chrome).
    var onDone: () -> Void = {}
    /// Opens the Move from Mastodon assistant (#2671). `nil` for a hosted community, which has no
    /// owner's account to move.
    var onMoveFromMastodon: (() -> Void)?
    /// Renames the site in the Sites list after its title saved; returns the error when that
    /// failed, so the field can say so (#2430).
    let onWebsiteTitleSaved: @MainActor (String) async -> (any Error)?

    @Environment(\.controlActiveState) private var controlActiveState
    @State private var selectedTab: SettingsTab = .website
    @State private var showingCustomAnalyticsHelp = false
    @State private var showingUTMCodesSheet = false
    @State private var showingRedirectListSheet = false
    /// Whether the owner opened or closed Other Hosts, which only a site on another host has. `nil`
    /// until they do: the group is then open.
    @State private var showsOtherHosts: Bool?
    /// The same for Other Analytics: open by itself only for a site that already has custom code.
    @State private var showsOtherAnalytics: Bool?
    @State private var isConfirmingEnablePVR = false
    @State private var isConfirmingEnablePVRForConfiguredRepo = false
    @FocusState private var titleFocused: Bool
    @FocusState private var languageFocused: Bool
    @FocusState private var linkArchiveExcludedSitesFocused: Bool
    @FocusState private var activityPubUsernameFocused: Bool
    @FocusState private var inboxForwardEmailFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .task(id: model.file.id) { await model.load() }
        // `initial: true` so this also applies a request already set before this view was ever
        // rendered (`openWebsiteSettings(landOn:)` on a not-yet-open editor) — not just one set
        // while the view is already live (the badge's button clicked while Settings is already
        // showing some other tab). `.onChange` alone would only catch the latter.
        .onChange(of: model.requestedTab, initial: true) { _, requestedTab in
            guard let requestedTab else { return }
            selectedTab = requestedTab
            model.requestedTab = nil
        }
        .onChange(of: titleFocused) { wasFocused, isFocused in
            // Only after an edit: the owner who clicks in Title and out again renames nothing. Return
            // always does, and so repairs a page header that still shows an older name.
            if wasFocused && !isFocused && model.titleAwaitingRename {
                Task { await saveWebsiteTitle() }
            }
        }
        .onChange(of: languageFocused) { wasFocused, isFocused in
            if wasFocused && !isFocused {
                Task { await model.saveLang() }
            }
        }
        .onChange(of: linkArchiveExcludedSitesFocused) { wasFocused, isFocused in
            if wasFocused && !isFocused {
                Task { await model.saveLinkArchiveExcludedSites() }
            }
        }
        .onChange(of: activityPubUsernameFocused) { wasFocused, isFocused in
            if wasFocused && !isFocused {
                model.saveActivityPubUsername(model.activityPubUsername)
            }
        }
        .onChange(of: selectedTab) { oldValue, _ in
            if oldValue == .website {
                Task { await model.saveBusinessDetails() }
            } else if oldValue == .menu {
                Task { await model.siteMenu.save() }
            } else if oldValue == .analytics {
                Task {
                    await model.saveAnalytics()
                    await model.saveUTMCodes()
                }
            } else if oldValue == .redirects {
                Task { await model.saveRedirects() }
            } else if oldValue == .licensing {
                Task { await model.saveLicensing() }
            } else if oldValue == .emailSecurity {
                Task { await model.saveMtaSts() }
            } else if oldValue == .securityReports {
                Task { await model.saveSecurityReporting() }
            }
        }
        .onChange(of: controlActiveState) { _, new in
            if new == .key { Task { await model.checkExternalChange() } }
        }
        .alert("Website details changed on disk", isPresented: conflictBinding) {
            Button("Keep My Changes", role: .cancel) { model.keepMyChanges() }
            Button("Reload from Disk") { Task { await model.reloadFromDisk() } }
        } message: {
            Text("Another tool edited the website details while you had unsaved changes.")
        }
    }

    private var header: some View {
        MainPaneTakeoverHeader(systemImage: "gearshape", onDone: onDone) {
            Text("Settings")
        } accessory: {
            // Whether the edits are saved shows in the toolbar's save status (#2289), not a
            // color-only dot here.
            EmptyView()
        }
    }

    private var tabBar: some View {
        ViewThatFits(in: .horizontal) {
            tabBarButtons(showLabels: true)
            tabBarButtons(showLabels: false)
        }
        .accessibilityRepresentation {
            Picker("Settings", selection: $selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .accessibilityIdentifier(AXID.settingsTabs)
        }
    }

    private func tabBarButtons(showLabels: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(SettingsTab.allCases) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    Group {
                        if showLabels {
                            Label(tab.rawValue, systemImage: tab.symbolName)
                        } else {
                            Image(systemName: tab.symbolName)
                        }
                    }
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(tab == selectedTab ? Color.accentColor : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .foregroundStyle(tab == selectedTab ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .help(tab.rawValue)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let loadError = model.loadError {
            ContentUnavailableView {
                Label("Can't open website details", systemImage: "exclamationmark.triangle")
            } description: {
                Text(loadError)
                if let detail = model.loadErrorDetail { FailureDetailsView(detail: detail) }
            }
        } else if model.isLoading {
            ProgressView().controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.entries.isEmpty {
            ContentUnavailableView {
                Label("No website details", systemImage: "globe")
            } description: {
                Text("There are no editable website details.")
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    tabBar

                    if let validationMessage = model.validationMessage {
                        Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                    }
                    if selectedTab != .analytics, let analyticsError = model.analyticsError {
                        Label(analyticsError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                    }
                    if selectedTab != .analytics, let utmCodesError = model.utmCodesError {
                        Label(utmCodesError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                    }
                    if selectedTab != .website, let langError = model.langError {
                        Label(langError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                    }
                    if selectedTab != .website, let businessDetailsError = model.businessDetailsError {
                        Label(businessDetailsError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                    }
                    if selectedTab != .menu, let menuError = model.siteMenu.failure?.summary {
                        Label(menuError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                    }
                    if selectedTab != .redirects, let redirectsError = model.redirectsError {
                        Label(redirectsError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                    }
                    if selectedTab != .licensing, let licensingError = model.licensingError {
                        Label(licensingError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                    }
                    if selectedTab != .emailSecurity, let mtaStsError = model.mtaStsError {
                        Label(mtaStsError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                    }
                    if selectedTab != .securityReports, let securityReportingError = model.securityReportingError {
                        Label(securityReportingError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                    }

                    switch selectedTab {
                    case .website:
                        inTabError(model.langError, detail: model.langErrorDetail)
                        websiteTab
                    case .menu:
                        inTabError(model.siteMenu.failure?.summary, detail: model.siteMenu.failure?.detail)
                        SiteMenuTab(model: model.siteMenu)
                    case .analytics:
                        analyticsTab
                    case .redirects:
                        inTabError(model.redirectsError, detail: model.redirectsErrorDetail)
                        redirectsTab
                    case .licensing:
                        ContentLicensingTab(model: model)
                    case .emailSecurity:
                        inTabError(model.mtaStsError, detail: model.mtaStsErrorDetail)
                        emailSecurityTab
                    case .securityReports:
                        securityReportsTab
                    case .social:
                        socialTab
                    case .workers:
                        workersTab
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    /// A tab's own error, for the tabs whose error otherwise shows only in the banner on the
    /// other tabs (#2292): the owner summary, with the technical text under Show Details.
    @ViewBuilder
    private func inTabError(_ summary: String?, detail: String?) -> some View {
        if let summary {
            VStack(alignment: .leading, spacing: 4) {
                Label(summary, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.status(.warning))
                    .font(.callout)
                if let detail { FailureDetailsView(detail: detail) }
            }
        }
    }

    private var websiteTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsBox(title: "Site Details") {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("Title")
                            .frame(minWidth: 160, alignment: .leading)
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("Title", text: $model.websiteTitle)
                                .focused($titleFocused)
                                .onSubmit { Task { await saveWebsiteTitle() } }
                                .frame(minWidth: 220)
                            inTabError(model.titleRenameError, detail: model.titleRenameErrorDetail)
                        }
                    }
                    GridRow {
                        Text("Language")
                            .frame(minWidth: 160, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            TextField("en", text: $model.langSettings.lang)
                                .focused($languageFocused)
                                .onSubmit { Task { await model.saveLang() } }
                                .frame(minWidth: 220)
                            Text("A BCP 47 language tag, e.g. \"en\", \"fr-CA\", \"es\". Screen readers and search engines use this to pronounce and index your content correctly.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    GridRow {
                        Text("Icons")
                            .frame(minWidth: 160, alignment: .leading)
                        HStack(spacing: 8) {
                            Image(systemName: model.hasWebsiteIcons ? "checkmark.circle.fill" : "globe")
                                .foregroundStyle(model.hasWebsiteIcons ? .green : .secondary)
                                .frame(width: 18)
                            Text(model.hasWebsiteIcons ? "Installed" : "Not Set")
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 72, alignment: .leading)
                            Button {
                                chooseWebsiteIcon()
                            } label: {
                                Label(model.hasWebsiteIcons ? "Change Image" : "Choose Image",
                                      systemImage: "photo.badge.plus")
                            }
                            .disabled(model.isInstallingIcons)
                            if model.isInstallingIcons {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                }
                .textFieldStyle(.roundedBorder)
            }
            if let iconError = model.iconError {
                Label(iconError, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.status(.warning))
                    .font(.callout)
                if let detail = model.iconErrorDetail { FailureDetailsView(detail: detail) }
            }
            BusinessDetailsBox(model: model)
            publishingSection
            auditsSection
            if model.isLinkArchiveAvailable { linkArchiveSection }
            typographySection
        }
    }

    /// Site audit options (#2001). Off-site link checking lives with the site's other declared
    /// properties because it's per-site and rarely changed; the audit sheet is where its findings
    /// show up.
    private var auditsSection: some View {
        SettingsBox(title: "Audits") {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(
                    "Also check links to other sites during audits",
                    isOn: Binding(
                        get: { model.externalLinkCheckEnabled },
                        set: { newValue in Task { await model.setExternalLinkCheckEnabled(newValue) } }))
                    .toggleStyle(.switch)
                Text("Visits each page your site links to on other sites and reports the ones that are gone. Audits take up to a minute longer, and sites that block automated visitors are reported as not checked rather than broken.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let externalLinkCheckError = model.externalLinkCheckError {
                    StatusLabel(externalLinkCheckError, tone: .danger)
                        .font(.callout)
                    if let detail = model.externalLinkCheckErrorDetail { FailureDetailsView(detail: detail) }
                }
            }
        }
    }

    /// Saved copies for dead links (#2807). The text says who gets the addresses and that the copies
    /// are public, because the owner decides that here.
    private var linkArchiveSection: some View {
        SettingsBox(title: "Links to Other Sites") {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(
                    "Keep links to other sites working",
                    isOn: Binding(
                        get: { model.linkArchiveEnabled },
                        set: { newValue in Task { await model.setLinkArchiveEnabled(newValue) } }))
                    .toggleStyle(.switch)
                    .accessibilityIdentifier(AXID.settingsLinkArchiveToggle)
                Text("Anglesite asks the Internet Archive to save each page you link to on other sites, which makes a public copy. While this site is open, it checks the links every week. When a page is gone, visitors get the saved copy, with a label that says so. This starts with your next publish.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.linkArchiveEnabled {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("Sites to leave out")
                        TextField("example.com, example.org", text: $model.linkArchiveExcludedSites)
                            .textFieldStyle(.roundedBorder)
                            .focused($linkArchiveExcludedSitesFocused)
                            .onSubmit { Task { await model.saveLinkArchiveExcludedSites() } }
                            .accessibilityLabel("Sites to leave out")
                            .accessibilityIdentifier(AXID.settingsLinkArchiveExcludedSites)
                    }
                    .padding(.top, 4)
                    Text("Anglesite never sends links from hidden pages, private addresses or links to shared files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let linkArchiveError = model.linkArchiveError {
                    StatusLabel(linkArchiveError, tone: .danger)
                        .font(.callout)
                    if let detail = model.linkArchiveErrorDetail { FailureDetailsView(detail: detail) }
                }
            }
        }
    }

    /// Automatic typography (#2557): `anglesite.json`'s `typography`, which the template's build
    /// reads to fix punctuation by each page's language (polytypo). Each switch saves the moment
    /// it changes, like the Publishing picker. The build reads the file when it starts, so a change
    /// shows on the next publish; the model restarts the preview after each saved change
    /// (`PreviewModel.requestDevServerRestart()`).
    private var typographySection: some View {
        SettingsBox(title: "Typography") {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(
                    "Fix punctuation when the site builds",
                    isOn: Binding(
                        get: { model.typographyEnabled },
                        set: { model.setTypographyEnabled($0) }))
                    .toggleStyle(.switch)
                    .accessibilityIdentifier(AXID.settingsTypographyToggle)
                    .disabled(model.typographyLoadFailed)
                Text("Curly quotes, the right dashes, ellipses and more, by the rules of each page's language. What you typed stays as you typed it. The preview restarts to show a change; your site changes the next time you publish.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                DisclosureGroup("Rules") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                        ForEach(PlistEditorModel.typographyRuleRows, id: \.self) { row in
                            GridRow {
                                ForEach(row, id: \.self) { rule in
                                    Toggle(Self.typographyRuleName(rule), isOn: typographyRuleBinding(rule))
                                        .accessibilityIdentifier(AXID.settingsTypographyRule(rule))
                                }
                            }
                        }
                    }
                    .disabled(!model.typographyEnabled || model.typographyLoadFailed)
                    .padding(.top, 4)
                }
                Toggle(
                    "Check my writing for plain quotes before publishing",
                    isOn: Binding(
                        get: { model.typographySourceCheckEnabled },
                        set: { model.setTypographySourceCheck($0) }))
                    .disabled(!model.typographyEnabled || model.typographyLoadFailed)
                    .accessibilityIdentifier(AXID.settingsTypographySourceCheck)
                Text("Lists the pages whose own text still has straight quotes or plain dashes, with a button to fix each one. This is the only time Anglesite changes what you typed, and only when you press the button.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let typographyError = model.typographyError {
                    StatusLabel(typographyError, tone: .danger)
                        .font(.callout)
                    if let detail = model.typographyErrorDetail { FailureDetailsView(detail: detail) }
                }
            }
        }
    }

    /// One rule switch, saving through `setTypographyRule(_:enabled:)`.
    private func typographyRuleBinding(_ rule: String) -> Binding<Bool> {
        Binding(
            get: { model.typographyRuleEnabled(rule) },
            set: { model.setTypographyRule(rule, enabled: $0) })
    }

    /// The owner-facing name of a polytypo rule. The rule names themselves are what's persisted
    /// and never shown.
    private static func typographyRuleName(_ rule: String) -> String {
        switch rule {
        case "quotes": return String(localized: "Curly quotes")
        case "apostrophe": return String(localized: "Apostrophes")
        case "dashes": return String(localized: "Dashes")
        case "ranges": return String(localized: "Number ranges, such as 1–5")
        case "hyphen": return String(localized: "Hyphens in Russian and Ukrainian")
        case "ellipsis": return String(localized: "Ellipses")
        case "spaces": return String(localized: "Extra spaces")
        case "nbsp": return String(localized: "No-break spaces")
        case "symbols": return String(localized: "Symbols, such as ©")
        case "quote-punctuation": return String(localized: "Punctuation inside quotes")
        default: return rule
        }
    }

    /// Where this site publishes (#1682) — the first setting that makes `anglesite.json`'s
    /// `deployTarget` a real choice rather than a field only a hand edit could reach. Lives in the
    /// Website tab rather than a tab of its own: it's one declared property of the site, alongside
    /// its title and language, not a workspace of its own.
    private var publishingSection: some View {
        SettingsBox(title: "Publishing") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow(alignment: .top) {
                    Text("Publishes To")
                        .frame(minWidth: 160, alignment: .leading)
                        .padding(.top, 3)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Self.deployTargetName(model.deployTargetID))
                            .padding(.top, 3)
                        // A publish to any other host stops (`PublishSequence.otherHostReason`), so none is
                        // offered. A site that has one already gets the way back to Cloudflare.
                        if model.deployTargetID != CloudflareDeployTarget.id {
                            DisclosureGroup("Other Hosts", isExpanded: otherHostsExpanded) {
                                VStack(alignment: .leading, spacing: 2) {
                                    // `labelsHidden` hides the title visually (the grid's own leading
                                    // cell is the visible label) while keeping it as the control's
                                    // accessibility label, same as the analytics toggle below.
                                    Picker("Publishes To", selection: deployTargetBinding) {
                                        ForEach(DeployTargetSelection.selectableIDs, id: \.self) { id in
                                            Text(Self.deployTargetName(id)).tag(id)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(minWidth: 220, alignment: .leading)
                                    Text("Anglesite can't publish to GitHub Pages yet. To publish this site, choose Cloudflare.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.top, 4)
                            }
                        }
                    }
                }
            }
        }
    }

    private var otherHostsExpanded: Binding<Bool> {
        Binding(
            get: { showsOtherHosts ?? true },
            set: { showsOtherHosts = $0 })
    }

    private var otherAnalyticsExpanded: Binding<Bool> {
        Binding(
            get: { showsOtherAnalytics ?? !model.analyticsSettings.customHeadTag.isEmpty },
            set: { showsOtherAnalytics = $0 })
    }

    private var customHeadTagBinding: Binding<String> {
        Binding(
            get: { model.analyticsSettings.customHeadTag },
            set: {
                // Deleting the code to paste new code must not close the box being typed in.
                showsOtherAnalytics = true
                model.analyticsSettings.customHeadTag = $0
            })
    }

    /// The picker's selection — reads the normalized identifier the model loaded, writes through
    /// `setDeployTarget` so the choice persists to `anglesite.json` the moment it's made.
    private var deployTargetBinding: Binding<String> {
        Binding(
            get: { model.deployTargetID },
            set: {
                // Going back to Cloudflare must not close the group under the pointer.
                showsOtherHosts = true
                model.setDeployTarget($0)
            })
    }

    /// The owner-facing name of a deploy target. Product names, so they read the same in every
    /// localization; the identifiers themselves (`"cloudflare"`, `"githubPages"`) are what's
    /// persisted and never shown.
    private static func deployTargetName(_ id: String) -> String {
        switch id {
        case GitHubPagesDeployTarget.id: return "GitHub Pages"
        default: return "Cloudflare"
        }
    }

    private var analyticsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsBox(title: "Providers") {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("Cloudflare")
                            .frame(minWidth: 160, alignment: .leading)
                        HStack(spacing: 8) {
                            Toggle("Cloudflare", isOn: cloudflareAnalyticsBinding)
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .disabled(model.isConfiguringCloudflareAnalytics)
                            Text(model.cloudflareAnalyticsEnabled ? "On" : "Off")
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 28, alignment: .leading)
                            if model.isConfiguringCloudflareAnalytics {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Link(destination: WebsiteAnalyticsAsset.dashboardURL) {
                                Label("Open Dashboard", systemImage: "arrow.up.right.square")
                            }
                        }
                    }
                }
                DisclosureGroup("Other Analytics", isExpanded: otherAnalyticsExpanded) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow(alignment: .top) {
                            HStack(spacing: 6) {
                                Text("Custom")
                                Button {
                                    showingCustomAnalyticsHelp = true
                                } label: {
                                    Label("About custom analytics", systemImage: "questionmark.circle")
                                        .labelStyle(.iconOnly)
                                        .minimumHitRegion()
                                }
                                .buttonStyle(.plain)
                                .help("About custom analytics")
                            }
                            .frame(minWidth: 160, alignment: .leading)
                            .padding(.top, 4)
                            HTMLSnippetEditor(text: customHeadTagBinding) {
                                Task { await model.saveAnalytics() }
                            }
                                .frame(minWidth: 360, minHeight: 90)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(customAnalyticsMessage == nil ? Color.secondary.opacity(0.25) : Color.orange)
                                }
                        }
                    }
                    .padding(.top, 4)
                }
                .textFieldStyle(.roundedBorder)
            }
            SettingsBox(title: "UTM Codes") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(utmCodesSummary)
                        .foregroundStyle(.secondary)
                    Button("Manage UTM Codes…") {
                        showingUTMCodesSheet = true
                    }
                }
            }
            HStack(spacing: 8) {
                if model.isSavingAnalytics {
                    ProgressView()
                        .controlSize(.small)
                }
                if let customAnalyticsMessage {
                    Label(customAnalyticsMessage, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.status(.warning))
                        .font(.callout)
                    if let detail = model.analyticsErrorDetail { FailureDetailsView(detail: detail) }
                    CloudflareSignInPrompt(message: model.analyticsError) {
                        Task { await model.setCloudflareAnalyticsEnabled(true) }
                    }
                }
            }
            rumSummarySection
        }
        .task(id: model.cloudflareAnalyticsEnabled) { await model.loadRUMSummary() }
        .popover(isPresented: $showingCustomAnalyticsHelp, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Custom Analytics")
                    .font(.headline)
                Text("Paste the HTML code from another analytics provider here, such as Google Analytics, Plausible, Fathom, or a conversion tag.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 280, alignment: .leading)
            }
            .padding()
        }
        .sheet(isPresented: $showingUTMCodesSheet) {
            UTMCodesSheet(model: model)
        }
    }

    @ViewBuilder
    private var rumSummarySection: some View {
        if model.cloudflareAnalyticsEnabled {
            SettingsBox(title: "Traffic") {
                VStack(alignment: .leading, spacing: 8) {
                    if model.isLoadingRUMSummary {
                        ProgressView()
                            .controlSize(.small)
                    } else if let rumSummaryError = model.rumSummaryError {
                        Label(rumSummaryError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                        if let detail = model.rumSummaryErrorDetail { FailureDetailsView(detail: detail) }
                        CloudflareSignInPrompt(message: rumSummaryError, opensByItself: false) {
                            Task { await model.loadRUMSummary() }
                        }
                    } else if let summary = model.rumSummary {
                        if summary.dailyPageviews.isEmpty {
                            Text("No traffic recorded in the last 7 days.")
                                .foregroundStyle(.secondary)
                        } else {
                            let trend = rumTrendDescription(for: summary.dailyPageviews)
                            Text("Last 7 days: \(summary.totalPageviews) pageviews · \(summary.totalVisits) visits")
                            Chart(summary.dailyPageviews, id: \.date) { day in
                                BarMark(
                                    x: .value("Day", day.date, unit: .day),
                                    y: .value("Pageviews", day.pageviews)
                                )
                            }
                            .frame(height: 60)
                            .accessibilityLabel("7-day pageviews trend")
                            .accessibilityValue("\(summary.totalPageviews) total pageviews over the last 7 days, \(trend)")
                        }
                    }
                }
            }
        }
    }

    /// Describes the shape of a 7-day pageviews trend in words, for the sparkline's
    /// `accessibilityValue` — VoiceOver users get no benefit from the bar chart itself, so the totals
    /// line needs to say in words what the bars show. Compares the average of the first half of the
    /// window to the second half (rather than just first-day-vs-last-day) so one noisy day doesn't flip
    /// the description.
    private func rumTrendDescription(for days: [DailyCount]) -> String {
        guard days.count >= 2 else { return String(localized: "holding steady") }
        let midpoint = days.count / 2
        let firstHalf = days[..<midpoint]
        let secondHalf = days[midpoint...]
        let firstAverage = Double(firstHalf.reduce(0) { $0 + $1.pageviews }) / Double(firstHalf.count)
        let secondAverage = Double(secondHalf.reduce(0) { $0 + $1.pageviews }) / Double(secondHalf.count)
        let threshold = max(1.0, firstAverage * 0.1)
        if secondAverage - firstAverage > threshold {
            return String(localized: "trending up")
        } else if firstAverage - secondAverage > threshold {
            return String(localized: "trending down")
        } else {
            return String(localized: "holding steady")
        }
    }

    /// Stable per-row identity for the in-progress editing table below: `RedirectsStore.RedirectEntry.id`
    /// is `source`, which two freshly-added blank rows both share until the user types something, so it
    /// can't be used as SwiftUI row identity here. The array index is stable for the lifetime of a single
    /// render pass and doesn't collide, so every binding and the delete action key off it instead.
    private struct RedirectRow: Identifiable {
        let id: Int
        let entry: RedirectsStore.RedirectEntry
    }

    private var redirectRows: [RedirectRow] {
        model.redirectEntries.enumerated().map { RedirectRow(id: $0.offset, entry: $0.element) }
    }

    private var redirectsTab: some View {
        SettingsBox(title: "Redirects") {
            VStack(alignment: .leading, spacing: 10) {
                if model.redirectEntries.isEmpty {
                    Text("No redirects yet. Add one below.")
                        .foregroundStyle(.secondary)
                } else {
                    Table(redirectRows) {
                        TableColumn("Source") { row in
                            TextField("/old-path", text: sourceBinding(at: row.id))
                        }
                        TableColumn("Destination") { row in
                            TextField("/new-path", text: destinationBinding(at: row.id))
                        }
                        TableColumn("Type") { row in
                            Picker("Type", selection: codeBinding(at: row.id)) {
                                Text("301").tag(RedirectsStore.RedirectEntry.Code.permanent)
                                Text("302").tag(RedirectsStore.RedirectEntry.Code.temporary)
                            }
                            .labelsHidden()
                        }
                        TableColumn("") { row in
                            Button(role: .destructive) {
                                model.redirectEntries.remove(at: row.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(minHeight: 120)
                }
                HStack(spacing: 8) {
                    Button {
                        model.redirectEntries.append(RedirectsStore.RedirectEntry(source: "", destination: "", code: .permanent))
                    } label: {
                        Label("Add Redirect", systemImage: "plus")
                    }
                    Button("Add a List…") { showingRedirectListSheet = true }
                        .disabled(model.redirectsLoadFailed)
                    if model.isSavingRedirects {
                        ProgressView().controlSize(.small)
                    }
                }
            }
        }
        .sheet(isPresented: $showingRedirectListSheet) {
            RedirectListSheet { model.addRedirects(fromList: $0) }
        }
    }

    private func sourceBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { model.redirectEntries.indices.contains(index) ? model.redirectEntries[index].source : "" },
            set: { newValue in
                if model.redirectEntries.indices.contains(index) {
                    model.redirectEntries[index].source = newValue
                }
            })
    }

    private func destinationBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { model.redirectEntries.indices.contains(index) ? model.redirectEntries[index].destination : "" },
            set: { newValue in
                if model.redirectEntries.indices.contains(index) {
                    model.redirectEntries[index].destination = newValue
                }
            })
    }

    private func codeBinding(at index: Int) -> Binding<RedirectsStore.RedirectEntry.Code> {
        Binding(
            get: { model.redirectEntries.indices.contains(index) ? model.redirectEntries[index].code : .permanent },
            set: { newValue in
                if model.redirectEntries.indices.contains(index) {
                    model.redirectEntries[index].code = newValue
                }
            })
    }

    private var emailSecurityTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsBox(title: "MTA-STS") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Require TLS for mail delivered to this domain. Start in testing mode and only switch to enforce after your mail provider is working cleanly.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text("Mode").frame(minWidth: 160, alignment: .leading)
                            Picker("Mode", selection: $model.mtaStsSettings.mode) {
                                Text("Off").tag(MTAStsPolicyAsset.Mode.disabled)
                                Text("Testing").tag(MTAStsPolicyAsset.Mode.testing)
                                Text("Enforce").tag(MTAStsPolicyAsset.Mode.enforce)
                            }
                            .labelsHidden()
                            .frame(width: 160, alignment: .leading)
                        }
                        GridRow {
                            Text("Mail domain").frame(minWidth: 160, alignment: .leading)
                            TextField("example.com", text: $model.mtaStsSettings.domain)
                                .frame(minWidth: 260)
                        }
                        GridRow(alignment: .top) {
                            Text("Allowed MX hosts").frame(minWidth: 160, alignment: .leading).padding(.top, 4)
                            VStack(alignment: .leading, spacing: 6) {
                                TextEditor(text: $model.mtaStsSettings.mxHosts)
                                    .font(.body.monospaced())
                                    .frame(minWidth: 260, minHeight: 72)
                                    .overlay { RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.25)) }
                                    .accessibilityLabel("Allowed MX hosts")
                                Button("Use MX Records from DNS") { Task { await model.detectMtaStsMXHosts() } }
                                    .disabled(MTAStsPolicyAsset.normalizedDomain(model.mtaStsSettings.domain).isEmpty || model.isPublishingMtaStsDNS)
                            }
                        }
                        GridRow {
                            Text("TLS report mailbox").frame(minWidth: 160, alignment: .leading)
                            TextField("Optional: tls-reports@example.com", text: $model.mtaStsSettings.reportMailbox)
                                .frame(minWidth: 260)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                }
            }

            if model.mtaStsSettings.mode != .disabled {
                SettingsBox(title: "Required DNS Records") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Publish DNS Records adds these TXT records and connects mta-sts.\(displayDomain) to this site, so mail servers can read the policy. The MTA-STS ID changes automatically when this policy changes.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if mtaStsDNSRecords.isEmpty {
                            StatusLabel("Enter a valid mail domain and at least one MX host to prepare the DNS records.", tone: .warning)
                                .font(.callout)
                        } else {
                            ForEach(mtaStsDNSRecords, id: \.name) { record in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("TXT \(record.name)").font(.callout.monospaced().weight(.medium))
                                    Text(record.content).font(.callout.monospaced()).textSelection(.enabled)
                                }
                            }
                            Button("Publish DNS Records") { Task { await model.publishMtaStsDNSRecords() } }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isPublishingMtaStsDNS)
                        }
                    }
                }
            }

            if model.isSavingMtaSts || model.isPublishingMtaStsDNS {
                ProgressView().controlSize(.small)
            }
            // This tab's own result. The list above the tabs shows `mtaStsError` only while
            // another tab is selected, so without this a failed publish here said nothing.
            if let mtaStsError = model.mtaStsError {
                Label(mtaStsError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                CloudflareSignInPrompt(message: mtaStsError) { Task { await model.publishMtaStsDNSRecords() } }
            } else if let outcome = model.mtaStsHostOutcome {
                let message = PlistEditorModel.mtaStsHostMessage(outcome)
                Label(message.text, systemImage: message.symbol)
                    .foregroundStyle(message.isProblem ? AnyShapeStyle(Color.orange) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                    .font(.callout)
                CloudflareSignInPrompt(message: message.text) { Task { await model.publishMtaStsDNSRecords() } }
            }
        }
        .alert("Replace the existing mail settings?", isPresented: $model.mtaStsReplaceConfirmationPresented) {
            Button("Replace", role: .destructive) { Task { await model.confirmMtaStsReplacement() } }
            Button("Cancel", role: .cancel) { model.cancelMtaStsReplacement() }
        } message: {
            Text("Your domain already has a different setting at \(model.mtaStsReplacementNames.formatted(.list(type: .and))). Mail servers need only this site's policy there. If another service added the old setting, that service can stop working.")
        }
    }

    private var securityReportsTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsBox(title: "Vulnerability Reports") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Publish where security researchers should report problems with this site. Anglesite writes an RFC 9116 security.txt from these settings; the first contact is the one researchers should try first.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text("Publishing").frame(minWidth: 160, alignment: .leading)
                            Picker("Publishing", selection: $model.securityReportingSettings.mode) {
                                Text("Generated by Anglesite").tag(SecurityReportingAsset.Mode.generated)
                                Text("Hand-authored").tag(SecurityReportingAsset.Mode.manual)
                                Text("Off").tag(SecurityReportingAsset.Mode.disabled)
                            }
                            .labelsHidden()
                            .frame(width: 220, alignment: .leading)
                        }
                        GridRow(alignment: .top) {
                            Text("Contacts").frame(minWidth: 160, alignment: .leading).padding(.top, 4)
                            VStack(alignment: .leading, spacing: 6) {
                                TextEditor(text: $model.securityReportingSettings.contacts)
                                    .font(.body.monospaced())
                                    .frame(minWidth: 260, minHeight: 72)
                                    .overlay { RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.25)) }
                                    .accessibilityLabel("Security contacts")
                                Text("One per line, most preferred first. An email address, or an https:// page where reports are accepted.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            securityReportsGitHubCallout

            openSecurityReportsSection

            if let securityReportingError = model.securityReportingError {
                Label(securityReportingError, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.status(.warning))
                    .font(.callout)
                if let detail = model.securityReportingErrorDetail { FailureDetailsView(detail: detail) }
            }

            if model.isSavingSecurityReporting || model.isCheckingRepoSecurity {
                ProgressView().controlSize(.small)
            }
        }
        .task { await model.refreshRepoSecurityState() }
        .task { await model.refreshSecurityReports() }
    }

    @ViewBuilder
    private var securityReportsGitHubCallout: some View {
        if let repo = model.securityReportingRepo {
            SettingsBox(title: "GitHub") {
                VStack(alignment: .leading, spacing: 6) {
                    if model.securityReportingSettings.mode == .manual {
                        // Manual mode: `planSecurityTxt` never generates security.txt for this site
                        // (the owner hand-maintains it), so offering to route reports here — and
                        // enabling PVR to back a contact Anglesite won't publish — would tell the
                        // owner reports go somewhere they don't. Show the address to copy into their
                        // own file instead, and offer no action.
                        Text("Publishing is set to Hand-authored, so Anglesite isn't generating security.txt for this site. Add this address to your own file if you want to route reports to GitHub:")
                            .font(.callout)
                        Text(SecurityReportingAsset.advisoryURL(for: repo).absoluteString)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                    } else {
                        switch model.securityReportingReadiness {
                        case .alreadyConfigured:
                            Text("Reports go to \(repo.owner)/\(repo.name)'s private advisory form.")
                                .font(.callout)
                            Link("Open the advisory form", destination: SecurityReportingAsset.advisoryURL(for: repo))
                                .font(.callout)
                            if model.securityReportingStateIsKnown {
                                if model.securityReportingRepoIsPrivate {
                                    Label("\(repo.owner)/\(repo.name) is now private, so researchers outside it can't reach this form. Make the repository public, or publish a different contact.", systemImage: "exclamationmark.triangle.fill")
                                        .font(.callout)
                                        .labelStyle(.status(.warning))
                                }
                                if !model.securityReportingPVREnabled {
                                    Label("\(repo.owner)/\(repo.name) has private vulnerability reporting turned off, so this form can't accept reports yet. Turn it on, or publish a different contact.", systemImage: "exclamationmark.triangle.fill")
                                        .font(.callout)
                                        .labelStyle(.status(.warning))
                                    Button("Enable Private Reporting") { isConfirmingEnablePVRForConfiguredRepo = true }
                                        .buttonStyle(.bordered)
                                        .disabled(model.isCheckingRepoSecurity || model.isSavingSecurityReporting || model.isAdoptingAdvisoryForm)
                                }
                            } else {
                                // A check has never succeeded for this repo (first-ever check failed, or
                                // the remote just changed) — `securityReportingRepoIsPrivate`/
                                // `securityReportingPVREnabled` are still unpopulated `false` defaults, so
                                // rendering either warning above would assert state nobody actually
                                // observed. The "couldn't check" error banner below already explains why.
                                Text("Couldn't confirm \(repo.owner)/\(repo.name)'s visibility or private-reporting status on the last check.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        case .ready:
                            Text("\(repo.owner)/\(repo.name) accepts private vulnerability reports. Routing reports there keeps them out of public issues and off your inbox.")
                                .font(.callout)
                            Button("Route Reports to GitHub") { Task { await model.adoptAdvisoryForm() } }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isCheckingRepoSecurity || model.isSavingSecurityReporting || model.isAdoptingAdvisoryForm)
                        case .needsPVR:
                            Text("\(repo.owner)/\(repo.name) has private vulnerability reporting turned off, so its advisory form can't accept reports yet. Anglesite can turn it on for you.")
                                .font(.callout)
                            Button("Enable Private Reporting and Route Reports") { isConfirmingEnablePVR = true }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isCheckingRepoSecurity || model.isSavingSecurityReporting || model.isAdoptingAdvisoryForm)
                        case .repoPrivate:
                            Text("\(repo.owner)/\(repo.name) is a private repository, so its advisory form isn't reachable by anyone outside it. Make the repository public to route reports there.")
                                .font(.callout)
                        case .unknown:
                            // The check hasn't completed, or it failed. `securityReportingError`
                            // (rendered by the tab below) carries the reason; don't offer an action
                            // we can't back up.
                            Text("Checking whether \(repo.owner)/\(repo.name) can accept private vulnerability reports…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        case .notGitHub:
                            EmptyView()
                        }
                    }
                }
            }
            .confirmationDialog(
                "Turn on private vulnerability reporting for \(repo.owner)/\(repo.name)?",
                isPresented: $isConfirmingEnablePVR,
                titleVisibility: .visible
            ) {
                Button("Turn On and Route Reports") { Task { await model.adoptAdvisoryForm() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This changes a setting on the GitHub repository. Anglesite never turns it back off.")
            }
            .confirmationDialog(
                "Turn on private vulnerability reporting for \(repo.owner)/\(repo.name)?",
                isPresented: $isConfirmingEnablePVRForConfiguredRepo,
                titleVisibility: .visible
            ) {
                Button("Turn On") { Task { await model.enablePrivateVulnerabilityReportingForConfiguredRepo() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This changes a setting on the GitHub repository. Anglesite never turns it back off.")
            }
        }
    }

    /// Only rendered for a site with a resolved GitHub remote — the same gate
    /// `securityReportsGitHubCallout` uses, and for the same reason. `SecurityReportsModel.recheck`
    /// deliberately doesn't set `lastCheckedAt` on the no-repo path (nothing was checked), so
    /// without this gate a non-GitHub site would show "Not checked yet." forever and a
    /// "Check for Reports" button that can't change it.
    @ViewBuilder
    private var openSecurityReportsSection: some View {
        if model.securityReportingRepo != nil {
            openReportsBox
        }
    }

    private var openReportsBox: some View {
        SettingsBox(title: "Open Reports") {
            VStack(alignment: .leading, spacing: 10) {
                if model.securityReports.isRunning && model.securityReports.totalCount == 0 {
                    // Covers both the very-first check (`lastCheckedAt == nil`) and a recheck that
                    // starts from a previously-clean "No open reports." result — without the
                    // `isRunning` branch, a recheck of an already-checked, already-empty site fell
                    // through to the static "No open reports." text below with only the small
                    // `ProgressView` in the footer to show anything was happening.
                    Text("Checking for open GitHub security advisories and Dependabot alerts…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if model.securityReports.totalCount == 0 {
                    Text(model.securityReports.lastCheckedAt == nil ? "Not checked yet." : "No open reports.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.securityReports.openAdvisories) { advisory in
                        advisoryRow(advisory)
                    }
                    ForEach(model.securityReports.openAlerts) { alert in
                        alertRow(alert)
                    }
                }

                if let lastError = model.securityReports.lastError {
                    Label(lastError, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .labelStyle(.status(.warning))
                }

                HStack {
                    if model.securityReports.isRunning {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                    Button("Check for Reports") { Task { await model.refreshSecurityReports() } }
                        .controlSize(.small)
                        .disabled(model.securityReports.isRunning)
                }
            }
        }
    }

    // The leading glyph in these two rows distinguishes *kind* (advisory vs. dependency alert),
    // so severity can't ride on its tint: each row states the tier in words next to the title and
    // leads its accessibility label with it (`SecurityAdvisory.Severity.reportLabel`, shared with
    // `SecurityReportsBadgeView`'s popover rows).
    private func advisoryRow(_ advisory: SecurityAdvisory) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(advisory.severity.reportColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(advisory.severity.reportLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(advisory.severity.reportColor)
                        // Already spoken by the summary's label below; announcing it twice would
                        // make every row read its severity out of order.
                        .accessibilityHidden(true)
                    Text(advisory.summary)
                        .font(.callout)
                        .accessibilityLabel(advisory.severity.spokenLabel(for: advisory.summary))
                }
                HStack(spacing: 10) {
                    Link("View on GitHub", destination: advisory.htmlURL)
                        .font(.caption)
                    Button("Forward to Anglesite") { forwardToAnglesite(advisory) }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    private func alertRow(_ alert: DependabotAlert) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "shippingbox.fill")
                .foregroundStyle(alert.severity.reportColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(alert.severity.reportLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(alert.severity.reportColor)
                        .accessibilityHidden(true)
                    Text("\(alert.packageName) (\(alert.ecosystem))")
                        .font(.callout)
                        .accessibilityLabel(alert.severity.spokenLabel(
                            for: "\(alert.packageName) (\(alert.ecosystem))"))
                }
                if let offer = model.fixOffer(for: alert) {
                    Button("Update Available") { model.requestDependencyFix(for: alert) }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    Text("Bumps to \(offer.offeredRange)").font(.caption2).foregroundStyle(.secondary)
                } else {
                    Link("View on GitHub", destination: alert.htmlURL)
                        .font(.caption)
                }
            }
        }
    }

    /// Copies a plain-text summary of `advisory` to the pasteboard and opens
    /// `Anglesite/Anglesite`'s advisory form — never an API call (#975, see
    /// `AdvisoryForwarding`'s doc comment for why). The composition itself lives on
    /// `PlistEditorModel` so it's testable; this wrapper is only the AppKit side effects, and
    /// does nothing when the model can't name the site's repo yet.
    private func forwardToAnglesite(_ advisory: SecurityAdvisory) {
        guard let payload = model.forwardingPayload(for: advisory) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(payload.text, forType: .string)
        NSWorkspace.shared.open(payload.formURL)
    }

    private var socialTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            BlueskyAccountBox(model: model.bluesky)
            SettingsBox(title: "Atmosphere") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Publish posts to the Atmosphere", isOn: publishToAtmosphereBinding)
                        .toggleStyle(.switch)
                        .disabled(!model.blueskyConnected)
                    Text(
                        "When your Bluesky account is connected, Anglesite also publishes each post as a Standard.site record in your own account. That gives your posts richer preview cards on Bluesky and makes them discoverable by independent Atmosphere search tools, without changing where your site is hosted."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if !model.blueskyConnected {
                        Text("Sign in to Bluesky above to turn this on.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let socialError = model.socialError {
                        Label(socialError, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.status(.warning))
                            .font(.callout)
                        if let detail = model.socialErrorDetail { FailureDetailsView(detail: detail) }
                    }
                    Link(destination: URL(string: "https://standard.site/")!) {
                        Label("Learn more about Atmosphere", systemImage: "arrow.up.forward.app")
                    }
                    .font(.caption)
                }
            }
            SiteAddressBox(address: model.siteHomePage)
            if !model.profileLinks.isEmpty {
                ProfileLinksBox(rows: model.profileLinks, homePageHasLinks: model.homePageHasProfileLinks)
            }
        }
        .task {
            await model.loadSocial()
            await model.loadProfileLinks()
        }
    }

    private var publishToAtmosphereBinding: Binding<Bool> {
        Binding(
            get: { model.publishToAtmosphere },
            set: { newValue in
                Task { await model.setPublishToAtmosphere(newValue) }
            }
        )
    }

    /// The Workers tab stays in the tab list on every site, including hosts that can't run
    /// Workers (#1683) — a tab that vanishes teaches the owner nothing, and leaves them hunting
    /// for a feature they read about. Only its *body* changes: the catalog and Inbox Capture are
    /// replaced by the reason they're missing, in the place the owner went looking for them.
    @ViewBuilder
    private var workersTab: some View {
        if model.supportsWorkers {
            workersCatalogTab
        } else {
            workersUnavailableTab
        }
    }

    /// One-time guided step (#2095 slice 3): Cloudflare has no documented API for Workers Issues
    /// automations yet, so the owner creates it in the dashboard with values copied from here.
    private func workerIssuesSetupGuide(_ relay: WorkerIssuesRelayState) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("One more step to start sending error reports")
                    .font(.headline)
                Text("In Cloudflare, open this site's Issues page, choose Automations ▸ Add automation, set it to run after 1 occurrence, and pick Generic Webhook as the destination. Paste the address and secret below, then turn it on.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Open Cloudflare") { NSWorkspace.shared.open(model.workerDashboardIssuesURL) }
                    Button("Copy Address") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(relay.hookURL.absoluteString, forType: .string)
                    }
                    Button("Copy Secret") {
                        guard let secret = model.workerIssuesWebhookSecret() else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(secret, forType: .string)
                    }
                    Spacer()
                    Button("Done") { Task { await model.confirmWorkerIssuesAutomation() } }
                }
            }
            .padding(4)
        }
        .accessibilityIdentifier(AXID.settingsWorkersIssuesSetup)
    }

    private var workersUnavailableTab: some View {
        ContentUnavailableView {
            Label("Features Unavailable", systemImage: "bolt.slash")
        } description: {
            // Already localized by `String(localized:)`, so this takes `Text`'s verbatim
            // `StringProtocol` overload rather than the `LocalizedStringKey` one.
            Text(PlistEditorModel.workersUnavailableExplanation)
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var workersCatalogTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button {
                    NSWorkspace.shared.open(model.workerDashboardLogsURL)
                } label: {
                    Label("Production Logs", systemImage: "text.alignleft")
                }
                .disabled(!model.workerDashboardEnabled)
                .accessibilityIdentifier(AXID.settingsWorkersLogs)
                Button {
                    NSWorkspace.shared.open(model.workerDashboardAnalyticsURL)
                } label: {
                    Label("Analytics", systemImage: "chart.bar.xaxis")
                }
                .disabled(!model.workerDashboardEnabled)
                .accessibilityIdentifier(AXID.settingsWorkersAnalytics)
                if AppSettings.shared.tracksWorkerIssues {
                    Button {
                        NSWorkspace.shared.open(model.workerDashboardIssuesURL)
                    } label: {
                        Label("Issues", systemImage: "exclamationmark.bubble")
                    }
                    .disabled(!model.workerDashboardEnabled)
                    .accessibilityIdentifier(AXID.settingsWorkersIssues)
                }
                if model.isLoadingWorkers || model.isAddingServerCode {
                    ProgressView().controlSize(.small)
                }
            }
            if !model.workerDashboardEnabled {
                Text("Logs and analytics become available after the first publish that includes a worker.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if model.workerIssuesSetupPending, let relay = model.workerIssuesRelay {
                workerIssuesSetupGuide(relay)
            }

            if let workersError = model.workersError {
                Label(workersError, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.status(.warning))
                    .font(.callout)
                if let detail = model.workersErrorDetail { FailureDetailsView(detail: detail) }
            }

            if model.needsServerCode {
                HStack(alignment: .firstTextBaseline) {
                    Text("This site doesn't have Anglesite's server code yet. The features here need it.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Add Server Code…") { model.offerServerCode() }
                        .disabled(model.isAddingServerCode)
                        .accessibilityIdentifier(AXID.settingsAddServerCode)
                }
                .font(.callout)
            }

            ForEach(model.workerGroups) { group in
                // Group keys are manifest-owned free text (design doc §3) — display-cased,
                // never localized or enumerated here.
                SettingsBox(verbatimTitle: group.name.capitalized) {
                    VStack(alignment: .leading, spacing: 8) {
                        workersGroupTable(group.rows)
                        // "ActivityPub"/"Fediverse" jargon is meaningless to most site owners
                        // (#1005) — point them at a plain-language explainer instead of renaming
                        // the manifest-owned worker row itself.
                        if group.rows.contains(where: { $0.id == WorkerComposition.activitypubWorkerID }) {
                            Link("Learn more about The Fediverse", destination: Self.fediverseLearnMoreURL)
                                .font(.caption)
                        }
                        if group.rows.contains(where: { $0.id == WorkerComposition.atprotoSignInWorkerID }) {
                            Text("Atmosphere sign-in lets the people in Website ▸ Contacts read your restricted posts with their Bluesky handle. It also turns on Micropub, which keeps those posts. Publish your site to apply a change.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if model.activityPubActive {
                activityPubHandleSection
                movedFromSection
            }
            if model.ownerSignInActive {
                OwnerPasswordBox(model: model.ownerPassword)
            }
            if model.postingAppsActive {
                postingAppsSection
            }
            if model.mastodonAppsActive {
                mastodonAppsSection
            }
            SettingsBox(title: "Inbox Capture") {
                inboxCaptureSection
            }
        }
        .task { await model.loadWorkers() }
        .alert(
            "Add Anglesite's server code to this site?",
            isPresented: Binding(
                get: { model.serverCodeOffer != nil },
                set: { if !$0 { model.dismissServerCodeOffer() } }),
            presenting: model.serverCodeOffer
        ) { offer in
            if offer.feature == nil {
                Button("Add") { Task { await model.addServerCode(offer) } }
            } else {
                Button("Add and Turn On") { Task { await model.addServerCode(offer) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { offer in
            Text(PlistEditorModel.serverCodeMessage(for: offer))
        }
    }

    private var inboxCaptureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Inbox Capture", isOn: Binding(
                    get: { model.inboxCaptureEnabled },
                    set: { newValue in
                        Task { await model.setFeature(.inboxCapture, isOn: newValue) }
                    }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                Text(inboxCaptureStatusText)
                    .foregroundStyle(.secondary)
            }
            if let inboxCaptureError = model.inboxCaptureError {
                Label(inboxCaptureError, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.status(.warning))
                    .font(.callout)
                if let detail = model.inboxCaptureErrorDetail { FailureDetailsView(detail: detail) }
                CloudflareSignInPrompt(message: inboxCaptureError) {
                    Task { await model.setFeature(.inboxCapture, isOn: true) }
                }
            }
            if model.inboxCaptureEnabled {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Forward to email")
                        .font(.callout)
                    TextField("owner@example.com", text: $model.inboxForwardEmail)
                        .textFieldStyle(.roundedBorder)
                        .focused($inboxForwardEmailFocused)
                        .onSubmit { model.saveInboxForwardEmail(model.inboxForwardEmail) }
                        .onChange(of: inboxForwardEmailFocused) { wasFocused, isFocused in
                            if wasFocused, !isFocused {
                                model.saveInboxForwardEmail(model.inboxForwardEmail)
                            }
                        }
                        .frame(minWidth: 240)
                    if let inboxForwardEmailError = model.inboxForwardEmailError {
                        StatusLabel(inboxForwardEmailError, tone: .danger)
                            .font(.caption)
                    }
                    Text("Optional — also sends each submission to this address by email. Leave blank to keep submissions only in Form Messages.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The Fediverse handle field (#1239) — lives with the ActivityPub activation flow itself,
    /// not a buried Settings pane the owner must discover, pre-filled with the hostname default.
    private var activityPubHandleSection: some View {
        SettingsBox(title: "Fediverse Handle") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Text("@")
                        .foregroundStyle(.secondary)
                    TextField("handle", text: $model.activityPubUsername)
                        .textFieldStyle(.roundedBorder)
                        .disabled(model.activityPubUsernameLocked)
                        .focused($activityPubUsernameFocused)
                        .onSubmit { model.saveActivityPubUsername(model.activityPubUsername) }
                        .frame(minWidth: 200)
                }
                if let error = model.activityPubUsernameError {
                    StatusLabel(error, tone: .danger)
                        .font(.caption)
                }
                Text(model.activityPubUsernameLocked
                    ? "People already follow you at this handle — it can't change without losing them."
                    : "This is how people find and follow you across social networks. Once someone follows you it can't change without losing them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The owner's old Fediverse accounts (#2568) — beside the handle, because Mastodon accepts a
    /// move to this site's handle only from an account on this list.
    private var movedFromSection: some View {
        SettingsBox(title: "Moved From") {
            VStack(alignment: .leading, spacing: 8) {
                if let onMoveFromMastodon {
                    Button("Move from Mastodon…", action: onMoveFromMastodon)
                        .accessibilityIdentifier(AXID.settingsMoveFromMastodon)
                }
                ForEach(model.movedFromAccounts, id: \.self) { account in
                    let name = PlistEditorModel.movedFromDisplayName(account)
                    HStack {
                        Text(name)
                            .textSelection(.enabled)
                            .help(Text(verbatim: account))
                        Spacer()
                        Button("Remove") { model.removeMovedFromAccount(account) }
                            .accessibilityLabel("Remove \(name)")
                    }
                }
                HStack {
                    TextField("@you@mastodon.social", text: $model.newMovedFromAccount)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 200)
                        .accessibilityLabel("Your old account")
                        .accessibilityIdentifier(AXID.settingsMovedFromField)
                        .onSubmit { Task { await model.addMovedFromAccount() } }
                    Button("Add") { Task { await model.addMovedFromAccount() } }
                        .disabled(model.newMovedFromAccount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier(AXID.settingsMovedFromAdd)
                    if model.isCheckingMovedFromAccount {
                        ProgressView().controlSize(.small)
                    }
                }
                .disabled(model.isCheckingMovedFromAccount)
                if let error = model.movedFromError {
                    StatusLabel(error, tone: .danger)
                        .font(.caption)
                    if let detail = model.movedFromErrorDetail { FailureDetailsView(detail: detail) }
                }
                Text(onMoveFromMastodon == nil
                    ? "Moving from Mastodon? Add your old account here, then publish your site. After that, start the move in your old account's settings. Your followers move to your site. Your old posts stay where they are."
                    : "The assistant does the move with you. To do it by hand, add your old account here, then publish your site. After that, start the move in your old account's settings. Your old posts stay where they are.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The setting for posting apps without a bound sign-in (#2686).
    private var postingAppsSection: some View {
        SettingsBox(title: "Posting Apps") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Allow apps with a less secure sign-in", isOn: Binding(
                    get: { model.allowsMorePostingApps },
                    set: { model.setAllowsMorePostingApps($0) }))
                    .accessibilityIdentifier(AXID.settingsPostingApps)
                if let failure = model.postingAppsFailure {
                    StatusLabel(failure.summary, tone: .danger)
                        .font(.caption)
                    if let detail = failure.detail { FailureDetailsView(detail: detail) }
                }
                Text("Most IndieWeb apps, such as Quill, need this. Each one keeps its access for 30 days, and anyone who copies that access can use it too. To stop all of these apps, turn this off. If you turn it on again, each app must sign in again. Publish your site to apply a change.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The setting for Mastodon apps that post and change the profile.
    private var mastodonAppsSection: some View {
        SettingsBox(title: "Mastodon Apps") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Let Mastodon apps post and make changes", isOn: Binding(
                    get: { model.allowsMastodonAppChanges },
                    set: { model.setAllowsMastodonAppChanges($0) }))
                    .accessibilityIdentifier(AXID.settingsMastodonApps)
                if let failure = model.mastodonAppsFailure {
                    StatusLabel(failure.summary, tone: .danger)
                        .font(.caption)
                    if let detail = failure.detail { FailureDetailsView(detail: detail) }
                }
                Text("Apps such as Ice Cubes can always read your Fediverse account. With this on, each app that you approve can also post, reply, follow, report, block accounts or whole servers, and change your profile. Its posts are on the Fediverse, not on your site, and a profile that you change in an app replaces the one from Anglesite. After you turn this on, sign in to each app again. Publish your site to apply a change.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var inboxCaptureStatusText: String {
        switch (model.inboxCaptureEnabled, model.inboxCaptureNamespaceID) {
        case (false, .none):
            return String(localized: "Not enabled.")
        case (true, .none):
            return String(localized: "Will activate on next publish.")
        case (true, .some(let id)):
            return String(localized: "Active — namespace \(id).")
        case (false, .some):
            return String(localized: "Paused — submissions namespace kept, not receiving new ones.")
        }
    }

    private func workersGroupTable(_ rows: [PlistEditorModel.WorkerRow]) -> some View {
        Table(rows) {
            TableColumn("Name") { row in
                Text(row.descriptor.displayName)
                    .help(row.descriptor.description)
            }
            TableColumn("Status") { row in
                workerStatus(row)
            }
        }
        .frame(minHeight: max(60, CGFloat(rows.count) * 28 + 32))
    }

    private func workerStatus(_ row: PlistEditorModel.WorkerRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            switch row.status {
            // `row.id` is the catalog's worker id — the stable, non-localized handle automation
            // keys off (#1751); the switch's only label is the catalog-supplied display name.
            case .componentTied(let affectedPages):
                if affectedPages.isEmpty {
                    Text("Inactive — not used")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(AXID.settingsWorkerStatus(row.id))
                } else {
                    WorkerAffectedPagesButton(pages: affectedPages)
                        .accessibilityIdentifier(AXID.settingsWorkerStatus(row.id))
                }
            case .settingsActivated(let isOn):
                Toggle(row.descriptor.displayName, isOn: Binding(
                    get: { isOn },
                    set: { newValue in
                        Task { await model.setFeature(.worker(id: row.id), isOn: newValue) }
                    }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityIdentifier(AXID.settingsWorkerToggle(row.id))
                Text(isOn ? "On" : "Off")
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 28, alignment: .leading)
                    .accessibilityIdentifier(AXID.settingsWorkerStatus(row.id))
            }
        }
    }

    /// FediDB's plain-language explainer of the Fediverse (#1005) — linked from the Workers tab
    /// wherever the ActivityPub worker is offered, since "ActivityPub" means nothing to most
    /// site owners. Force-unwrapped like `BuyDomainModel.cloudflareDashboardURL` and
    /// `ConnectDomainModel.cloudflareDomainsURL` — a hardcoded literal, never a runtime value.
    private static let fediverseLearnMoreURL = URL(string: "https://fedidb.com/welcome")!

    private var displayDomain: String {
        let domain = MTAStsPolicyAsset.normalizedDomain(model.mtaStsSettings.domain)
        return domain.isEmpty ? "your-domain" : domain
    }

    private var mtaStsDNSRecords: [MTAStsPolicyAsset.DNSRecord] {
        let domain = MTAStsPolicyAsset.normalizedDomain(model.mtaStsSettings.domain)
        guard !domain.isEmpty else { return [] }
        return MTAStsPolicyAsset.dnsRecords(for: domain, settings: model.mtaStsSettings)
    }

    private var conflictBinding: Binding<Bool> {
        Binding(get: { model.conflictDiskContents != nil }, set: { _ in })
    }

    private var customAnalyticsMessage: String? {
        model.analyticsError ?? model.customAnalyticsValidationMessage
    }

    private var utmCodesSummary: String {
        let count = model.utmCampaigns.count
        if count == 0 { return "No UTM codes configured." }
        let appliedTargets = Set(model.utmCampaigns.flatMap(\.appliesTo))
        let noun = count == 1 ? "UTM code" : "UTM codes"
        guard !appliedTargets.isEmpty else {
            return "\(count) \(noun) configured, none applied yet."
        }
        let names = UTMCodesStore.Target.allCases.filter(appliedTargets.contains).map(\.displayName)
        return "\(count) \(noun) configured, applied to \(names.joined(separator: ", "))."
    }

    private func saveWebsiteTitle() async {
        guard model.validationMessage == nil else { return }
        if await model.save() {
            model.recordTitleRename(error: await onWebsiteTitleSaved(model.websiteTitle))
        }
    }

    private var cloudflareAnalyticsBinding: Binding<Bool> {
        Binding(
            get: { model.cloudflareAnalyticsEnabled },
            set: { enabled in
                Task { await model.setCloudflareAnalyticsEnabled(enabled) }
            }
        )
    }

    private func chooseWebsiteIcon() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = WebsiteIconInstaller.allowedContentTypes
        panel.prompt = model.hasWebsiteIcons ? String(localized: "Change") : String(localized: "Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.installWebsiteIcons(from: url) }
    }
}

/// "Active — used on N pages" with the page list in a popover — the read-only status for a
/// component-tied worker (design doc §8; popover chosen over Navigator selection as the
/// implementation-time UI call the spec left open).
private struct WorkerAffectedPagesButton: View {
    let pages: [SiteGraphNode]
    @State private var showingPages = false

    var body: some View {
        Button {
            showingPages = true
        } label: {
            Text("Active — used on ^[\(pages.count) page](inflect: true)")
        }
        .buttonStyle(.link)
        .popover(isPresented: $showingPages, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Pages using this worker's components")
                    .font(.headline)
                ForEach(pages) { page in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .foregroundStyle(.secondary)
                        Text(page.title)
                        if let route = page.route {
                            Text(route)
                                .font(.callout.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding()
            .frame(minWidth: 220, alignment: .leading)
        }
    }
}
