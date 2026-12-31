import Foundation

/// What visitors would see differently after a publish, for the question that Siri and Shortcuts ask
/// before one (#2757).
///
/// Compares the site's committed files with the commit that the last publish was built from.
/// `PublishHistoryEntry.changedPages` can't answer this, because it compares a publish with the one
/// before it. Changes that aren't committed (saved in another app, #2244) are left out, because a
/// publish doesn't send them (#2255).
public struct PublishChanges: Equatable, Sendable {
    /// One change, as the question names it. A page or a post has its title, or a name made from its
    /// address when it has none.
    public enum Change: Equatable, Sendable {
        case newPage(String)
        case newPost(String)
        case edited(String)
        /// The same content at another address.
        case moved(String)
        case removed(String)
        case newHomePage
        case editedHomePage
        case removedHomePage
        /// The owner's name, picture and contact details, which every page can show.
        case profile
        /// A theme, a layout or a component: one change, because it can be on all pages.
        case design
        /// Replies, likes and mentions from other sites, which the app adds by itself.
        case replies
        /// The members and posts on the community page, which the app adds by itself too.
        case community
        /// Pictures and other media that were replaced. A new one shows only on a page that changed too.
        case media
        /// Settings, packages and the app's own files. Visitors may see no difference.
        case workings
    }

    /// The changes, in the order in which the question names them. Empty when a publish would show
    /// visitors nothing new.
    public let changes: [Change]

    /// - Parameter changes: See ``changes``.
    public init(changes: [Change]) {
        self.changes = changes
    }

    // MARK: - Reading

    /// Compares the site's current work with its last publish.
    ///
    /// Reads `Source/` and `Config/`, so call it with access to the package.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/`.
    ///   - configDirectory: The site's `Config/`, which has the publish history.
    /// - Returns: `nil` when the two can't be compared: the history has no publish or no commit for
    ///   the last one, the site isn't published to Cloudflare (only that history is kept), or the
    ///   repository can't be read.
    public static func read(sourceDirectory: URL, configDirectory: URL) async -> PublishChanges? {
        let declared = (try? DomainConfigStore(sourceDirectory: sourceDirectory).load()) ?? DomainConfig()
        guard DeployTargetKind(identifier: declared.deployTarget) == .cloudflare,
              let commit = await PublishHistoryStore(configDirectory: configDirectory).entries().last?.sourceCommit
        else { return nil }
        // A change that the app saved a moment ago is part of the publish.
        await SettingsCommitter.settled(in: sourceDirectory)
        let addresses = EntryAddresses(projectRoot: sourceDirectory)
        let isEntry: @Sendable (String) -> Bool = {
            ContentScanner.isEntryFile($0) && !$0.hasPrefix(inboxFolder) && addresses.collection(ofFile: $0) != nil
        }
        guard let files = await SourceDiff.files(
            in: sourceDirectory, since: commit, readsText: { isEntry($0) || ContentScanner.isPageFile($0) })
        else { return nil }
        return PublishChanges(files: files, isEntry: isEntry)
    }

    /// Where the Inbox integration keeps the owner's notes, and where Anglesite kept the messages from
    /// the contact form before `FormMessageStore`. They are private, and no page shows them, so the
    /// question must not name them.
    private static let inboxFolder = "src/content/inbox/"

    /// Sorts changed files into what the owner calls them.
    ///
    /// - Parameters:
    ///   - files: The files that differ, with the text of each page and entry.
    ///   - isEntry: Whether a path is an entry of a content collection.
    init(files: [SourceDiff.File], isEntry: (String) -> Bool) {
        var added: [(content: Content, text: String?)] = []
        var removed: [(content: Content, text: String?)] = []
        var edited: [Change] = []
        var shared: Set<SharedPart> = []
        for file in files {
            guard isEntry(file.path) || Content.isPage(file.path) else {
                if let part = SharedPart(file) { shared.insert(part) }
                continue
            }
            let isPage = !isEntry(file.path)
            let before = file.before.flatMap { Content(path: file.path, text: $0, isPage: isPage) }
            let after = file.after.flatMap { Content(path: file.path, text: $0, isPage: isPage) }
            switch (before, after) {
            case (nil, let after?): added.append((after, file.after))
            case (let before?, nil): removed.append((before, file.before))
            case (_?, let after?): edited.append(after.name.map(Change.edited) ?? .editedHomePage)
            // A draft, before and after.
            case (nil, nil): break
            }
        }

        var new: [Change] = []
        var moved: [Change] = []
        for (content, text) in added {
            if let name = content.name, let old = removed.firstIndex(where: { $0.text == text && $0.content.name != nil }) {
                removed.remove(at: old)
                moved.append(.moved(name))
            } else if let name = content.name {
                new.append(content.isPage ? .newPage(name) : .newPost(name))
            } else {
                new.append(.newHomePage)
            }
        }
        let gone = removed.map { $0.content.name.map(Change.removed) ?? .removedHomePage }
        changes = new + edited + moved + gone + SharedPart.allCases.filter(shared.contains).map(\.change)
    }

    /// A page or an entry that visitors can see.
    private struct Content {
        /// `nil` for the home page.
        let name: String?
        let isPage: Bool

        /// `nil` for a draft.
        init?(path: String, text: String, isPage: Bool) {
            self.isPage = isPage
            let title: String?
            if isPage {
                title = ContentScanner.pageTitle(inText: text)
            } else {
                let frontmatter = Frontmatter.parse(text)
                if frontmatter["draft"] == .bool(true) { return nil }
                title = ContentScanner.entryTitle(frontmatter)
            }
            let fromAddress = EarlierVersions.pageName(forRoute: ContentScanner.routeFromPagePath(path))
            name = fromAddress == nil ? nil : title.flatMap(PublishChanges.shortName) ?? fromAddress
        }

        /// Astro makes no page from a file or a folder that starts with an underscore.
        static func isPage(_ path: String) -> Bool {
            ContentScanner.isPageFile(path) && !path.split(separator: "/").contains { $0.hasPrefix("_") }
        }
    }

    /// The part of a site that a changed file belongs to, when it is on more pages than one.
    private enum SharedPart: CaseIterable {
        case profile, design, replies, community, media, workings

        var change: Change {
            switch self {
            case .profile: .profile
            case .design: .design
            case .replies: .replies
            case .community: .community
            case .media: .media
            case .workings: .workings
            }
        }

        /// `nil` for a file whose change visitors can't see.
        init?(_ file: SourceDiff.File) {
            let parts = file.path.split(separator: "/").map(String.init)
            guard let name = parts.last, !file.path.hasPrefix(inboxFolder), !Self.isUnseen(parts: parts, name: name)
            else { return nil }
            let isReplaced = file.before != nil && file.after != nil
            let fileExtension = name.split(separator: ".").dropFirst().last.map { $0.lowercased() } ?? ""
            if file.path == "src/data/profile.json" {
                self = .profile
            } else if file.path.hasPrefix("data/interactions/") {
                self = .replies
            } else if file.path.hasPrefix("data/community-") {
                self = .community
            } else if Self.mediaExtensions.contains(fileExtension) {
                guard isReplaced else { return nil }
                self = .media
            } else if Self.isDesign(file.path, fileExtension: fileExtension) {
                // A new component shows only on a page that uses it, and that page changed too.
                guard isReplaced || file.path.hasPrefix("src/pages/") else { return nil }
                self = .design
            } else {
                self = .workings
            }
        }

        private static let mediaExtensions: Set<String> = [
            "jpg", "jpeg", "png", "webp", "gif", "svg", "avif", "heic", "ico", "mp3", "m4a", "wav", "mp4", "mov", "webm",
            "pdf", "vtt",
        ]

        private static func isDesign(_ path: String, fileExtension: String) -> Bool {
            if ["css", "scss", "woff", "woff2", "ttf", "otf"].contains(fileExtension) { return true }
            return ["src/styles/", "src/layouts/", "src/components/"].contains { path.hasPrefix($0) }
                || (path.hasPrefix("src/pages/") && fileExtension == "astro")
        }

        /// Notes, tests, the parts the app can add later, and what only an editor or a tool reads.
        private static func isUnseen(parts: [String], name: String) -> Bool {
            if parts.contains(where: { $0.hasPrefix(".") && $0 != ".site-config" && $0 != ".well-known" }) { return true }
            if name.contains(".test.") || name.contains(".spec.") { return true }
            if parts.count == 1 {
                return name.hasSuffix(".md") || [
                    "blocks.manifest.json", "keystatic.config.ts", "tsconfig.json", "vitest.astro.config.ts",
                    "vitest.config.ts",
                ].contains(name)
            }
            return ["docs", "integrations", "packs", PublicPhoneNumbers.relativePath, "reports"].contains(parts[0])
        }
    }

    // MARK: - Words

    /// How many changes the question names.
    static let namedLimit = 3
    /// The most characters of a title the question has. Siri reads it aloud.
    static let nameLimit = 60

    /// What Siri and Shortcuts ask before they publish `siteName`.
    ///
    /// - Parameters:
    ///   - siteName: The site's name.
    ///   - changes: What ``read(sourceDirectory:configDirectory:)`` found, or `nil` when it can't tell.
    /// - Returns: The question.
    public static func confirmation(siteName: String, changes: PublishChanges?) -> String {
        guard let changes = changes?.changes else {
            return "Publish \(siteName)? Visitors will see the site as it is now in Anglesite."
        }
        guard !changes.isEmpty else { return "\(siteName) is up to date. Publish it again?" }
        guard changes != [.workings] else {
            return "Publish \(siteName)? There is a change to how the site works. Visitors may not see a difference."
        }
        let named = list(changes.prefix(namedLimit).map(\.words))
        let count = changes.count == 1 ? "1 change" : "\(changes.count) changes"
        let link = changes.count > namedLimit ? ", including " : ": "
        return "Publish \(siteName)? Visitors will see \(count)\(link)\(named)."
    }

    private static func list(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.count == 2
            ? "\(items[0]) and \(last)"
            : items.dropLast().joined(separator: ", ") + ", and " + last
    }

    /// A title on one line, cut to ``nameLimit``. `nil` when nothing readable is left.
    private static func shortName(_ title: String) -> String? {
        let name = DisplayString.safe(title.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        guard !name.isEmpty else { return nil }
        return name.count <= nameLimit ? name : String(name.prefix(nameLimit)) + "…"
    }
}

private extension PublishChanges.Change {
    /// The change as a part of the question's sentence.
    var words: String {
        switch self {
        case .newPage(let name): "the new page “\(name)”"
        case .newPost(let name): "the new post “\(name)”"
        case .edited(let name): "an edit to “\(name)”"
        case .moved(let name): "a new address for “\(name)”"
        case .removed(let name): "the removal of “\(name)”"
        case .newHomePage: "a new home page"
        case .editedHomePage: "an edit to the home page"
        case .removedHomePage: "the removal of the home page"
        case .profile: "a change to your profile"
        case .design: "a change to the design"
        case .replies: "a change to the replies on your posts"
        case .community: "a change to your community page"
        case .media: "a change to your pictures and files"
        case .workings: "a change to how the site works"
        }
    }
}
