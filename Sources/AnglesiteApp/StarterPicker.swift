import AppKit
import ImageIO
import SwiftUI
import AnglesiteCore

/// The first step of the New Site window: what the site is for. The sidebar has the blank site and
/// the starters, and beside it are the kinds of the selected starter, each with its photo. The
/// newsroom has no kinds, because its articles come from EmDash, so its owner reads there who it is for.
///
/// The starters and the kinds come from the template (`SiteKindCatalog`), so a new kind needs no
/// change here.
struct StarterPicker: View {
    @Bindable var model: NewSiteWizardModel
    /// The Cloudflare sign-in behind connecting an existing EmDash site (#2308).
    let emdashSignIn: EmDashSignInModel
    /// The app's template, which has the photos.
    let templateURL: URL
    /// Double-click: choose the card and go on.
    let onOpen: () -> Void
    @AccessibilityFocusState private var isNewsroomTitleFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            if model.choice == .newsroom {
                NewsroomStarter(model: model, signIn: emdashSignIn, isTitleFocused: $isNewsroomTitleFocused)
            } else {
                kinds
            }
        }
    }

    private var kinds: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What is your website for?").font(.title2.bold())
            if !model.starters.isEmpty {
                TextField("Say it in your own words, such as “I tune pianos”", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    // Restarts on every keystroke, so the words are read only once the owner pauses.
                    .task(id: model.query) {
                        do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                        guard let kind = await model.findKinds() else { return }
                        AccessibilityNotification.Announcement(
                            String(localized: "Suggested kind of website: \(kind.name)")).post()
                    }
            }
            cards
        }
        .padding(24)
    }

    /// A standard sidebar `List`, for its arrow keys, its selection and its VoiceOver container.
    private var sidebar: some View {
        List(selection: category) {
            Label("Blank website", systemImage: "doc")
                .tag(NewSiteWizardModel.Category.blank)
            Section("Starters") {
                ForEach(model.starters) { starter in
                    Label(starter.name, systemImage: Self.symbol(forStarter: starter.id))
                        .tag(NewSiteWizardModel.Category.starter(starter.id))
                }
                Label("Newsroom", systemImage: Self.newsroomSymbol)
                    .tag(NewSiteWizardModel.Category.newsroom)
            }
        }
        .listStyle(.sidebar)
        .frame(width: 210)
    }

    /// `List` writes a row's value or `nil`. A `nil` is ignored, so one row is always selected.
    private var category: Binding<NewSiteWizardModel.Category?> {
        Binding(get: { model.category }, set: { if let category = $0 { model.select(category) } })
    }

    @ViewBuilder private var cards: some View {
        if model.choices.isEmpty, model.isReadingWords {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Looking for a kind of website…")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.choices.isEmpty {
            Text("No kind of website matches your search. Try another word, or start with a blank website.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), alignment: .top)], spacing: 12) {
                    ForEach(model.choices, id: \.self) { choice in
                        StarterCard(
                            content: content(of: choice),
                            isSelected: model.choice == choice,
                            onSelect: {
                                model.choose(choice)
                                // The press removes the card, so VoiceOver goes on at the page's title.
                                // From the sidebar, it stays in the sidebar.
                                if choice == .newsroom { isNewsroomTitleFocused = true }
                            },
                            onOpen: {
                                model.choose(choice)
                                // The newsroom's card opens its page, which the owner reads before going on.
                                if choice != .newsroom { onOpen() }
                            }
                        )
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func content(of choice: NewSiteWizardModel.Choice) -> StarterCard.Content {
        switch choice {
        case .blank:
            return .init(
                name: String(localized: "Blank website"),
                detail: String(localized: "A few pages for you to fill in."),
                image: nil, symbol: "doc")
        case .kind(let id):
            let kind = model.kind(id: id)
            return .init(
                name: kind?.name ?? id,
                detail: (kind?.also ?? []).joined(separator: ", "),
                image: templateURL.appendingPathComponent(StarterPages.picturePath(kind: id)),
                symbol: Self.symbol(forStarter: kind?.starter))
        case .design(let id):
            let theme = model.catalog.theme(id: id)
            return .init(
                name: theme?.name ?? id,
                detail: String(localized: "A ready-made design with pages of its own."),
                image: theme?.thumbnail.map { templateURL.appendingPathComponent($0) },
                symbol: "macwindow")
        case .newsroom:
            return .init(
                name: String(localized: "Newsroom"),
                detail: String(localized: "Several writers and many articles a day."),
                image: nil, symbol: Self.newsroomSymbol)
        }
    }

    private static let newsroomSymbol = "newspaper"

    /// The symbol of a starter, and of a kind that has no photo.
    private static func symbol(forStarter id: String?) -> String {
        switch id {
        case "retailer": "bag"
        case "food": "fork.knife"
        case "trades": "hammer"
        case "property": "leaf"
        case "realty": "house"
        case "professional": "briefcase"
        case "care": "scissors"
        case "vehicles": "car"
        case "occasions": "airplane"
        case "health": "cross.case"
        case "education": "graduationcap"
        case "artist": "paintpalette"
        case "experience": "ticket"
        case "digital": "laptopcomputer"
        case "organization": "person.3"
        case "government": "building.columns"
        case "personal": "person.crop.circle"
        default: "square.grid.2x2"
        }
    }
}

/// The newsroom's page: who it is for, what EmDash does, and the choice between a new EmDash and one
/// that the owner already has.
private struct NewsroomStarter: View {
    let model: NewSiteWizardModel
    let signIn: EmDashSignInModel
    let isTitleFocused: AccessibilityFocusState<Bool>.Binding

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("A website for a newsroom").font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused(isTitleFocused)
                Text("For several writers who sign in with a browser and publish many articles a day, as a local newspaper does. If you write most of the articles yourself, choose another starter.")
                    .fixedSize(horizontal: false, vertical: true)
                // Consequences for the owner's site, not mechanics (decision D1, #2050).
                Group {
                    if model.connectsExistingEmDash {
                        Text("Your writers keep signing in to your EmDash site as they do now. Its articles stay in EmDash, and the website shows them with the design you choose here, starting the first time you publish it.")
                    } else {
                        Text("Your writers sign in to EmDash in their browser to write, edit, and publish articles. You keep the website's design here, and Anglesite sets up EmDash for you the first time you publish the website.")
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Label("You can't change this after the website is created.", systemImage: "info.circle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                EmDashSetupRow(model: model, signIn: signIn)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

/// One card of the starters: a photo, the name, and a line of other names for the same kind.
private struct StarterCard: View {
    struct Content: Equatable {
        let name: String
        let detail: String
        let image: URL?
        /// What the card shows where there is no picture.
        let symbol: String
    }

    let content: Content
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void

    @State private var image: CGImage?
    @State private var isHovering = false
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHoverActive: Bool { isHovering && controlActiveState != .inactive && !isSelected }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                picture
                Text(content.name).font(.subheadline.bold())
                if !content.detail.isEmpty {
                    Text(content.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 8).fill(isHoverActive ? Color.accentColor.opacity(0.08) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderColor, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Double-click = choose and go on, the document-chooser convention.
        .simultaneousGesture(TapGesture(count: 2).onEnded(onOpen))
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: isHoverActive)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: content.image) { await loadImage() }
    }

    private var borderColor: Color {
        if isSelected { return Color.accentColor }
        return isHoverActive ? Color.accentColor.opacity(0.4) : Color.clear
    }

    private var picture: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .aspectRatio(1.5, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: content.symbol).font(.title).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
            .accessibilityHidden(true)
    }

    // MARK: - The picture

    /// `CGImage` is immutable once created, so it crosses the isolation boundary safely.
    private struct Decoded: @unchecked Sendable { let image: CGImage }

    /// Enough for the widest card on a Retina display.
    private nonisolated static let maximumPixelSize = 480

    /// Reads the photo away from the main thread: a starter can show 30 of them at once.
    private func loadImage() async {
        image = nil
        guard let url = content.image else { return }
        let decoded = await Task.detached(priority: .userInitiated) { Self.decode(url) }.value
        guard !Task.isCancelled else { return }
        image = decoded?.image
    }

    private nonisolated static func decode(_ url: URL) -> Decoded? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(Decoded.init(image:))
    }
}
