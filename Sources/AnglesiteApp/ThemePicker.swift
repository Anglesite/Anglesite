import SwiftUI
import AppKit
import AnglesiteCore

/// The theme chooser: a picture of each theme, under a few headings, with a search. The New Site
/// window and **Website ▸ Apply a Theme…** both show it.
///
/// The headings come from the catalog (`Theme.group`), so a new theme needs no change here.
struct ThemePicker: View {
    let themes: [Theme]
    /// The id of the chosen theme.
    let selection: String?
    /// Called with `nil` when a search has no result, so that nothing is chosen that can't be seen.
    let onSelect: (Theme?) -> Void
    /// Double-click: choose the theme and go on.
    let onOpen: (Theme) -> Void

    @State private var query = ""

    /// A short list, such as one category's packs, needs no search.
    private static let searchableCount = 7

    var body: some View {
        let sections = ThemeCatalog.sections(of: themes, matching: query)
        VStack(alignment: .leading, spacing: 12) {
            if themes.count >= Self.searchableCount {
                TextField("Search themes", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: query) { _, query in
                        let theme = ThemeCatalog.selection(selection, in: themes, matching: query)
                        if theme?.id != selection { onSelect(theme) }
                    }
            }
            if sections.isEmpty {
                Text("No theme matches your search.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 8) {
                                if let group = section.group {
                                    Text(Self.title(group))
                                        .font(.headline)
                                        .accessibilityAddTraits(.isHeader)
                                }
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), alignment: .top)], spacing: 12) {
                                    ForEach(section.themes) { theme in
                                        ThemeCard(
                                            theme: theme,
                                            isSelected: selection == theme.id,
                                            onSelect: { onSelect(theme) },
                                            onOpen: { onOpen(theme) }
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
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
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void

    @State private var isHovering = false
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHoverActive: Bool { isHovering && controlActiveState != .inactive && !isSelected }

    var body: some View {
        Button(action: onSelect) {
            ThemePreviewCard(theme: theme, isSelected: isSelected, isHoverActive: isHoverActive)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Double-click = choose and go on, the document-chooser convention.
        .simultaneousGesture(TapGesture(count: 2).onEnded(onOpen))
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: isHoverActive)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(theme.name). \(theme.blurb)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The picture, the name and one line about the theme. A theme with no picture gets a miniature page
/// drawn from its own palette (#1071).
private struct ThemePreviewCard: View {
    let theme: Theme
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
            Text(theme.name).font(.subheadline.bold())
            Text(theme.blurb).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(isHoverActive ? Color.accentColor.opacity(0.08) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderColor, lineWidth: 2))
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
