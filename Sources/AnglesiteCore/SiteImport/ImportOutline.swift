import Foundation

/// What an import is about to do: what comes into the new site, and what stays behind. The owner sees it
/// before anything is made (#1615).
public struct ImportOutline: Sendable, Equatable {
    /// Why something stays behind, in the order in which the owner reads about it.
    public enum Reason: String, CaseIterable, Sendable {
        /// Pages that are switched off on the old site (``SwitchedOffPage``).
        case switchedOff
        /// The page or post has a password, and a page can't be a draft.
        case password
        /// Drafts, posts for later and private posts.
        case notPublished
        /// There is no text that can be read.
        case noText
        /// See ``PageList/Reason/askedNotTo``.
        case askedNotTo
        /// The page isn't open to every visitor.
        case locked
        /// The page doesn't answer.
        case noAnswer
        /// The site has too many pages.
        case tooMany
        /// The copy stopped before this page.
        case notCopiedYet
        /// It leads to another website.
        case otherSite
        /// It isn't a page.
        case notAPage
        /// A cart, a sign-in, a search or a calendar.
        case partOfTheProgram
        case products
        case events
        /// Another kind of content, which a plugin made.
        case otherContent
        case forms
        case comments
        /// Lists of posts. The new site makes its own.
        case lists
    }

    /// The things that stay behind for one reason.
    public struct Group: Sendable, Equatable, Identifiable {
        public var reason: Reason
        public var count: Int
        /// Titles, or addresses. There can be fewer than ``count``.
        public var names: [String]
        public var id: Reason { reason }

        public init(reason: Reason, count: Int, names: [String] = []) {
            self.reason = reason
            self.count = count
            self.names = names
        }
    }

    /// The counts of the posts, pages and pictures.
    public var plan: ImportPlan
    /// How many other files come, such as PDFs.
    public var fileCount: Int
    public var hasMenu: Bool
    /// The posts with a password, which come as drafts.
    public var passwordDrafts: [String]
    /// What stays behind.
    public var left: [Group]
    /// Whether the old site can have pages that are switched off, and nothing says which ones they are.
    public var switchedOffPagesUnknown = false

    /// Whether nothing would come into the new site.
    public var isEmpty: Bool { plan.counts.values.allSatisfy { $0 == 0 } }

    // MARK: An export file

    /// - Parameters:
    ///   - exports: The files of one website.
    ///   - content: What ``WXRRung`` made of them.
    ///   - hasMenu: Whether the files have a menu.
    ///   - leavingOut: The switched-off pages that the owner leaves on the old site.
    ///   - now: The time that the import uses.
    public init(
        exports: [(channel: WXRChannel, entries: [WXREntry])], content: ResolvedContent, hasMenu: Bool, leavingOut: [SwitchedOffPage] = [], now: Date
    ) {
        self.init(content: content, hasMenu: hasMenu, now: now)
        add(.switchedOff, leavingOut.map(\.title))
        // The files of one website can have the same items.
        var seen = Set(leavingOut.map(\.id))
        for export in exports {
            for entry in export.entries {
                let address = WXRRung.address(of: entry, in: export.channel)
                guard seen.insert(WXRRung.addressKey(address)).inserted else { continue }
                let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let name = title.isEmpty ? address : title
                switch entry.postType {
                case "post", "page":
                    if ["draft", "pending", "future", "private"].contains(entry.status) { add(.notPublished, [name]) }
                    guard entry.status == "publish", !entry.hasPassword else { continue }
                    if Self.hasForm(entry.contentEncoded) { add(.forms, [name]) }
                    add(.comments, count: entry.commentCount)
                case _ where entry.status != "publish": continue
                case "product": add(.products, [name])
                case "event", "tribe_events", "ajde_events", "mec-events": add(.events, [name])
                // WordPress and its plugins also keep settings here. Those have no page of their own.
                case "attachment", "nav_menu_item", _ where entry.postType.hasPrefix("wp_") || address.contains("?") || entry.contentEncoded.isEmpty: continue
                default: add(.otherContent, [name])
                }
            }
        }
        // A problem has only the address of its item.
        let titles = Dictionary(
            exports.flatMap(\.entries).compactMap { entry in entry.title.map { (entry.link, $0) } }, uniquingKeysWith: { first, _ in first })
        for index in left.indices where left[index].reason == .noText {
            left[index].names = left[index].names.map { titles[$0].flatMap { $0.isEmpty ? nil : $0 } ?? $0 }
        }
        sort()
    }

    /// Whether a page of WordPress has a form of one of the usual plugins. Its answers go to the old host.
    private static func hasForm(_ html: String) -> Bool {
        // "fluentfom" is how that plugin writes its own name.
        html.contains(#/\[(contact-form|contact-form-7|gravityforms?|wpforms|ninja_forms?|formidable|fluentform)\b/#)
            || html.contains(#/<!-- wp:(jetpack/contact-form|contact-form-7/|gravityforms/|wpforms/|ninja-forms/|formidable/|fluentfom/)/#)
            || html.contains(#/<form\b/#)
    }

    // MARK: A copy

    /// - Parameters:
    ///   - copy: The pages that were copied.
    ///   - list: The list of the pages, which says what was left out.
    ///   - content: What ``CopiedSite/content()`` made of the pages.
    ///   - now: The time that the import uses.
    public init(copy: CopiedSite, list: PageList, content: ResolvedContent, now: Date) {
        self.init(content: content, hasMenu: copy.menu != nil, now: now)
        for (reason, leftOut) in list.leftOut {
            let new: Reason = switch reason {
            case .askedNotTo: .askedNotTo
            case .neverEnding, .notContent: .partOfTheProgram
            case .tooMany: .tooMany
            case .otherSite: .otherSite
            case .locked: .locked
            case .notAPage: .notAPage
            case .noAnswer: .noAnswer
            }
            add(new, leftOut.examples, count: leftOut.count)
        }
        add(.notCopiedYet, count: list.waitingCount)
        add(.lists, content.skippedURLs)
        for form in copy.forms { add(.forms, [form.form.title ?? form.page]) }
        sort()
    }

    // MARK: Both

    private init(content: ResolvedContent, hasMenu: Bool, now: Date) {
        let all = ContentClassifier.classify(content, now: now)
        let coming = all.filter { !$0.isLeftOut }
        plan = ImportPlanBuilder.plan(resolved: content, classified: coming, seeds: SiteConfigSeeds())
        // One picture can be on more than one page.
        plan.imageCount = Set(coming.flatMap(\.item.images)).count
        fileCount = Set(coming.flatMap(\.item.files).filter(ImportedFile.canComeOver)).count
        self.hasMenu = hasMenu
        passwordDrafts = coming.filter(\.item.hadPassword).map(ImportTransform.name(of:))
        left = []
        add(.password, all.filter(\.isLeftOut).map(ImportTransform.name(of:)))
        add(.noText, content.problems.map(\.sourceURL))
    }

    private mutating func add(_ reason: Reason, _ names: [String] = [], count: Int? = nil) {
        let count = count ?? names.count
        guard count > 0 else { return }
        if let index = left.firstIndex(where: { $0.reason == reason }) {
            left[index].count += count
            left[index].names += names
        } else {
            left.append(Group(reason: reason, count: count, names: names))
        }
    }

    private mutating func sort() {
        let order = Dictionary(uniqueKeysWithValues: Reason.allCases.enumerated().map { ($1, $0) })
        left.sort { order[$0.reason, default: 0] < order[$1.reason, default: 0] }
    }
}
