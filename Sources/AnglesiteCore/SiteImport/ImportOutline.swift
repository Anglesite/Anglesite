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
        /// The page is empty in the file. Some programs fill such a page themselves, with posts or products.
        case emptyPages
        /// There is no text that can be read.
        case noText
        /// A part of the page is missing in the files, and the rest comes.
        case missingParts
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
        case orders
        case events
        /// Shops, events and more, which Squarespace never puts in its file. Nothing says whether the site has
        /// them, so the count says nothing either.
        case notInSquarespaceFile
        /// Another kind of content, which a plugin made.
        case otherContent
        case forms
        /// What visitors sent with a form.
        case messages
        case comments
        /// Films, sound and other files of a kind that the new site can't have.
        case files
        /// Links of the menu to something that isn't in the new site.
        case menuLinks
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
    ///   - menu: The menu in the files.
    ///   - leavingOut: The switched-off pages that the owner leaves on the old site.
    ///   - now: The time that the import uses.
    public init(
        exports: [(channel: WXRChannel, entries: [WXREntry])], content: ResolvedContent, menu: ImportedMenu?, leavingOut: [SwitchedOffPage] = [], now: Date
    ) {
        self.init(content: content, menu: menu, now: now)
        add(.switchedOff, leavingOut.map(\.title))
        if SwitchedOffPage.isPossible(in: exports) { add(.notInSquarespaceFile, count: 1) }
        // The files of one website can have the same items. One that is published wins.
        var seen = Set(leavingOut.map(\.id))
        let entries = exports.flatMap { export in export.entries.map { (entry: $0, address: WXRRung.address(of: $0, in: export.channel)) } }
            .filter { !Self.isSetting($0.entry) }
        for (entry, address) in entries.filter({ $0.entry.status == "publish" }) + entries.filter({ $0.entry.status != "publish" }) {
            // An order has the same address as another one on some sites.
            guard seen.insert(WXRRung.addressKey(address) + (entry.postType == "shop_order" ? entry.id ?? "" : "")).inserted else { continue }
            let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = title.isEmpty ? address : title
            let isDraft = ["draft", "pending", "future", "private"].contains(entry.status)
            switch entry.postType {
            case "post", "page":
                if isDraft { add(.notPublished, [name]) }
                guard entry.status == "publish" else { continue }
                add(.comments, count: entry.commentCount)
                guard !entry.hasPassword else { continue }
                if Self.hasForm(entry.contentEncoded) { add(.forms, [name]) }
                if Self.isEmpty(entry) { add(.emptyPages, [name]) }
            // The names of people who bought or wrote something stay out of the summary.
            case "shop_order": if entry.status != "trash" { add(.orders, count: 1) }
            case "feedback", "flamingo_inbound": if entry.status == "publish" { add(.messages, count: 1) }
            case "product", "event", "tribe_events", "ajde_events", "mec-events":
                // A draft of these doesn't come either, also when the owner publishes it first.
                if isDraft || entry.status == "publish" { add(entry.postType == "product" ? .products : .events, [name]) }
            // Some plugins, such as one for testimonials, have no titles.
            default: if entry.status == "publish", !title.isEmpty || !Self.isEmpty(entry) { add(.otherContent, [name]) }
            }
        }
        // A problem has only the address of its item. One that is empty or has a password is in another group.
        left.removeAll { $0.reason == .noText || $0.reason == .missingParts }
        for problem in content.problems {
            guard let (entry, _) = entries.first(where: { $0.entry.link == problem.sourceURL }) else { add(Self.reason(of: problem), [problem.sourceURL]); continue }
            guard !entry.hasPassword, !Self.isEmpty(entry) else { continue }
            let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            add(Self.reason(of: problem), [title.isEmpty ? problem.sourceURL : title])
        }
        sort()
    }

    private static func reason(of problem: ImportProblem) -> Reason { problem.kind == .partMissing ? .missingParts : .noText }

    private static func isEmpty(_ entry: WXREntry) -> Bool {
        entry.contentEncoded.allSatisfy(\.isWhitespace) && (entry.postType == "page" || entry.mainPictureID == nil)
    }

    /// Whether WordPress or a plugin keeps a setting or a part of the look in the item. Everything else is
    /// something that the owner made. The short names are complete, because a plugin can have content with a
    /// name such as `e-book`.
    private static func isSetting(_ entry: WXREntry) -> Bool {
        let type = entry.postType
        return [
            "attachment", "nav_menu_item", "revision", "custom_css", "customize_changeset", "oembed_cache", "user_request", "scheduled-action",
            "product_variation", "shop_coupon", "shop_order_refund", "flamingo_contact", "mc4wp-form", "safecss", "amp_validated_url",
            "wp_block", "wp_navigation", "wp_global_styles", "e-floating-buttons", "ct_template", "ct_content_block", "gp_elements", "gp_font",
            "et_template", "et_header_layout", "et_body_layout", "et_footer_layout", "et_theme_builder", "et_theme_options", "et_code_snippet",
            "jet-engine", "jet-engine-booking", "jet-menu", "jet-popup", "jet-theme-core", "jet-smart-filters", "jet-form-builder", "jet-woo-builder",
            "jp_pay_order", "jp_pay_product", "jp_mem_plan", "jp_img_sitemap", "jp_vid_sitemap", "jetpack_migration", "astra-advanced-hook",
        ].contains(type)
            || ["wp_template", "wp_font_", "acf-", "elementor_", "wpcf7", "wpforms", "et_pb_", "fl-builder-", "fl-theme-", "jp_sitemap", "bricks_", "kadence_"]
            .contains { type.hasPrefix($0) }
    }

    /// Whether a page of WordPress has a form. Its answers go to the old host.
    private static func hasForm(_ html: String) -> Bool {
        // "fluentfom" is how that plugin writes its own name.
        html.contains(#/\[(?:[\w-]*[_-])?\w*forms?\b|\[(?:forminator|formidable|contact-form)/#) || html.contains(#/<!-- wp:(?:[\w/-]*forms?\b|fluentfom|forminator)/#)
            || html.contains(#/<form\b/#)
    }

    // MARK: A copy

    /// - Parameters:
    ///   - copy: The pages that were copied.
    ///   - list: The list of the pages, which says what was left out.
    ///   - content: What ``CopiedSite/content()`` made of the pages.
    ///   - now: The time that the import uses.
    public init(copy: CopiedSite, list: PageList, content: ResolvedContent, now: Date) {
        self.init(content: content, menu: copy.menu, now: now)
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

    private init(content: ResolvedContent, menu: ImportedMenu?, now: Date) {
        let all = ContentClassifier.classify(content, now: now)
        let coming = all.filter { !$0.isLeftOut }
        plan = ImportPlanBuilder.plan(resolved: content, classified: coming, seeds: SiteConfigSeeds())
        let files = Set(coming.flatMap(\.item.files))
        fileCount = files.filter(ImportedFile.canComeOver).count
        // The lists that the new site makes for this content, and the template's own pages.
        let routes = Set(["/", "/about/", "/blog/", "/tags/"] + plan.counts.keys.filter { $0 != "pages" }.map { "/\($0)/" })
        let links = menu?.resolved(for: all, routes: routes)
        hasMenu = links?.menu.items.isEmpty == false
        passwordDrafts = coming.filter(\.item.hadPassword).map(ImportTransform.name(of:))
        left = []
        add(.password, all.filter(\.isLeftOut).map(ImportTransform.name(of:)))
        for problem in content.problems { add(Self.reason(of: problem), [problem.sourceURL]) }
        add(.files, files.filter { !ImportedFile.canComeOver($0) }.map { URL(webAddress: $0)?.lastPathComponent ?? $0 }.sorted())
        add(.menuLinks, links?.leftOut ?? [])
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
