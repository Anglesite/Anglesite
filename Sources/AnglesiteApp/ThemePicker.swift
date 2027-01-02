import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AnglesiteCore

/// The theme chooser: a picture of each theme, under a few headings, with a search. The New Site
/// window and **Website ▸ Apply a Theme…** both show it.
///
/// The headings come from the catalog (`Theme.group`), so a new theme needs no change here.
struct ThemePicker: View {
    let themes: [Theme]
    /// The search field, which also takes a description of a theme, and the logo that themes must fit.
    @Bindable var search: ThemeSearch
    let selection: ThemeChoice?
    /// Called with `nil` when a search has no result, so that nothing is chosen that can't be seen.
    let onSelect: (ThemeChoice?) -> Void
    /// Double-click: choose the theme and go on.
    let onOpen: (ThemeChoice) -> Void
    /// A theme to show first, for a window that starts with one from the end of the list.
    var suggestedID: String?

    @State private var isChoosingLogo = false
    /// The logo's picture, read once from the copy.
    @State private var logoPicture: NSImage?

    /// A short list, such as one category's packs, needs no search.
    private static let searchableCount = 7

    var body: some View {
        let sections = ThemeCatalog.sections(of: themes, matching: search.query)
        VStack(alignment: .leading, spacing: 12) {
            if themes.count >= Self.searchableCount {
                HStack(spacing: 8) {
                    searchField
                    if search.readsLogos { logoControl }
                }
                if let problem = search.logoProblem {
                    Text(Self.text(for: problem)).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if search.suggestion == nil, sections.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let suggestion = search.suggestion {
                            group(String(localized: "Suggested themes"), of: [suggestion.theme] + suggestion.others,
                                  colors: suggestion.colors)
                        }
                        let first = sections.flatMap(\.themes).first { $0.id == suggestedID }
                        if let first { group(String(localized: "Suggested for your website"), of: [first], colors: search.colors) }
                        ForEach(sections) { section in
                            // With a logo, the suggested themes already have the colors that these have.
                            let others = section.themes.filter {
                                $0.id != suggestedID && !search.isSuggested(ThemeChoice(id: $0.id, colors: search.colors))
                            }
                            if !others.isEmpty {
                                group(section.group.map { Self.title($0) }, of: others, colors: search.colors)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .dropDestination(for: URL.self) { files, _ in
            guard search.readsLogos, themes.count >= Self.searchableCount, let file = files.first(where: \.isFileURL)
            else { return false }
            useLogo(file)
            return true
        }
        // Restarts on every keystroke, so a description is read only once the owner pauses.
        .task(id: Question(words: search.query, logo: search.logoURL)) {
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            guard let choice = await search.findSuggestion(in: themes) else { return }
            onSelect(choice)
            if let theme = search.suggestion?.theme {
                AccessibilityNotification.Announcement(String(localized: "Suggested theme: \(theme.name)")).post()
            }
        }
    }

    private var searchField: some View {
        Group {
            if search.readsDescriptions {
                TextField("Search or describe a theme, such as “an old library in green”", text: $search.query)
            } else {
                TextField("Search themes", text: $search.query)
            }
        }
        .textFieldStyle(.roundedBorder)
        .onChange(of: search.query) { questionDidChange() }
    }

    /// What the chooser finds themes for.
    private struct Question: Equatable {
        let words: String
        let logo: URL?
    }

    private func questionDidChange() {
        let choice = search.queryDidChange(in: themes, current: selection)
        if choice != selection { onSelect(choice) }
    }

    // MARK: - The logo

    private var logoControl: some View {
        Group {
            if search.isReadingLogo {
                ProgressView().controlSize(.small)
            } else if search.logoURL != nil {
                HStack(spacing: 4) {
                    if let logoPicture {
                        Image(nsImage: logoPicture).resizable().scaledToFit().frame(width: 28, height: 22)
                            .accessibilityLabel("Your logo")
                    }
                    Button("Remove Logo", systemImage: "xmark.circle.fill") {
                        search.removeLogo()
                        questionDidChange()
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Show the themes in their own colors again")
                }
            } else {
                Button("Match a Logo…") { isChoosingLogo = true }
                    .help("Choose a picture of your logo, or drop it here. The themes get its colors. It isn't added to the website.")
            }
        }
        .task(id: search.logoURL) { logoPicture = search.logoURL.flatMap { NSImage(contentsOf: $0) } }
        .fileImporter(isPresented: $isChoosingLogo, allowedContentTypes: [.image, .pdf]) { result in
            if case .success(let file) = result { useLogo(file) }
        }
    }

    private func useLogo(_ file: URL) {
        // The app may read the file only while this is open.
        let isScoped = file.startAccessingSecurityScopedResource()
        Task {
            defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
            if await search.useLogo(file) { questionDidChange() }
        }
    }

    private static func text(for problem: ThemeSearch.LogoProblem) -> String {
        switch problem {
        case .unreadable: String(localized: "Anglesite couldn't read a logo in that file. Choose another picture.")
        case .wellKnown: String(localized: "This looks like the logo of a well-known brand, so Anglesite doesn't match a theme to it. Choose any theme below.")
        }
    }

    @ViewBuilder private var emptyState: some View {
        Group {
            if search.isLooking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking for a theme…")
                }
            } else if search.readsDescriptions {
                Text("No theme fits these words. Try a mood, a place or a color.")
            } else {
                Text("No theme matches your search.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// One heading with its themes. `colors` are the ones that a description or a logo gave to them.
    private func group(_ title: String?, of themes: [Theme], colors: ThemeColors = ThemeColors()) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), alignment: .top)], spacing: 12) {
                ForEach(themes) { theme in
                    let choice = ThemeChoice(id: theme.id, colors: colors)
                    ThemeCard(
                        theme: theme.recolored(colors),
                        showsColors: !colors.isEmpty,
                        isSelected: selection == choice,
                        onSelect: { search.didChoose(choice); onSelect(choice) },
                        onOpen: { onOpen(choice) }
                    )
                }
            }
        }
    }

    private static func title(_ group: Theme.Group) -> String {
        switch group {
        case .digital: String(localized: "Digital")
        case .clear: String(localized: "Clean and clear")
        case .warm: String(localized: "Warm and lively")
        case .century: String(localized: "1900 to 1979")
        case .nineties: String(localized: "1980s and 1990s")
        case .millennium: String(localized: "2000s")
        case .moods: String(localized: "Moods")
        }
    }
}

/// One selectable theme card — owns its own hover state so each `ForEach` item tracks the mouse
/// independently rather than sharing one flag across the grid (#677).
private struct ThemeCard: View {
    let theme: Theme
    /// Whether the theme has other colors than its picture.
    let showsColors: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void

    @State private var isHovering = false
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHoverActive: Bool { isHovering && controlActiveState != .inactive && !isSelected }

    var body: some View {
        Button(action: onSelect) {
            ThemePreviewCard(
                theme: theme, showsColors: showsColors, isSelected: isSelected, isHoverActive: isHoverActive)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Double-click = choose and go on, the document-chooser convention.
        .simultaneousGesture(TapGesture(count: 2).onEnded(onOpen))
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: isHoverActive)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(theme.name). \(theme.blurb)")
        .accessibilityValue(showsColors ? Text("With your colors") : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The picture, the name and one line about the theme. A theme with no picture gets a miniature page
/// drawn from its own palette (#1071).
private struct ThemePreviewCard: View {
    let theme: Theme
    let showsColors: Bool
    let isSelected: Bool
    let isHoverActive: Bool

    private var primary: Color { Color(hex: theme.cssVars["color-primary"] ?? "#333333") }
    private var accent: Color { Color(hex: theme.cssVars["color-accent"] ?? "#888888") }

    @Environment(\.colorScheme) private var colorScheme

    /// The theme as a visitor sees it in the Mac's own mode, light or dark.
    ///
    /// Loaded synchronously — the pictures are small, committed and bundle-local (same assumption
    /// `WebsiteIconInstaller` makes for site icons), so there's no async/loading state to model. The
    /// grid is lazy, so a card reads its picture when it comes into view, and the cache keeps it for
    /// the next time that the card is drawn (a hover, a scroll, a letter in the search).
    private var thumbnailImage: NSImage? {
        guard let template = theme.templateURL,
              let path = colorScheme == .dark ? theme.thumbnailDark ?? theme.thumbnail : theme.thumbnail
        else { return nil }
        let url = template.appendingPathComponent(path)
        if let image = Self.pictures.object(forKey: url as NSURL) { return image }
        guard let image = NSImage(contentsOf: url) else { return nil }
        Self.pictures.setObject(image, forKey: url as NSURL)
        return image
    }

    private static let pictures = NSCache<NSURL, NSImage>()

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
                        .aspectRatio(1.6, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
                        .accessibilityHidden(true)
                } else {
                    syntheticMock
                }
            }
            .overlay(alignment: .bottomTrailing) { if showsColors { colorDots } }
            Text(theme.name).font(.subheadline.bold())
            Text(theme.blurb).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(isHoverActive ? Color.accentColor.opacity(0.08) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderColor, lineWidth: 2))
    }

    /// The page, link and accent colors. The picture shows the theme's own colors, so these say what
    /// the website gets.
    private var colorDots: some View {
        let isDark = colorScheme == .dark
        let keys = isDark
            ? ["dark-color-background", "color-link-dark", "dark-color-accent"]
            : ["color-background", "color-primary", "color-accent"]
        return HStack(spacing: 4) {
            ForEach(keys.compactMap { key in theme.cssVars[key].map { (key: key, hex: $0) } }, id: \.key) { color in
                Circle()
                    .fill(Color(hex: color.hex))
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.2)))
                    .frame(width: 16, height: 16)
            }
        }
        .padding(5)
        .background(.regularMaterial, in: Capsule())
        .padding(6)
        .accessibilityHidden(true)
    }

    /// The two-color miniature page mock for CSS-var themes (#1071).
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
