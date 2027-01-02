import Foundation

/// Converts a fragment of rendered HTML into Markdown, extracting the image URLs it references.
/// The seam between the pure-Swift `SiteImport` pipeline and the platform-specific engine that
/// actually runs `JS/import-engine` — AnglesiteCore stays portable (no WebKit), so a concrete
/// conformance lives in `AnglesiteApp` (`OffscreenHTMLConverter`, offscreen `WKWebView`).
///
/// Implementations must never throw: a conversion failure should surface as empty output
/// (`("", [])`) so callers (``WXRRung``) can turn it into a recorded ``ImportProblem`` instead of
/// aborting the whole import — the same "never abort the run" convention every other stage in
/// this pipeline follows.
public protocol ImportHTMLConverter: Sendable {
    func convert(html: String) async -> (markdown: String, images: [String])
}

/// The WXR extraction rung: turns parsed WXR entries into ``ImportItem``s (#1636).
///
/// Unlike every other rung, WXR has no crawled ``ImportSnapshot`` to read from — it's a one-shot
/// file, not a live probe — so this doesn't fit the `items(from snapshot:)` shape the other rungs
/// share. It converts each entry's own `content:encoded`/`excerpt:encoded` HTML directly via the
/// injected ``ImportHTMLConverter``, the same "one converter for every ladder rung" approach the
/// transform-stage design doc specifies for WP REST/feed bodies that arrive as HTML strings.
public enum WXRRung {
    /// Extracts import items from the entries of one file.
    ///
    /// Filters to `wp:status == "publish"` and `wp:post_type` of `"post"`/`"page"` — every other
    /// status (draft, trash, private, …) or type (attachment, nav_menu_item, …) is silently
    /// skipped without even being converted, matching how a WordPress site itself never serves
    /// that content publicly. `post` maps to ``ImportItem/Hint/wpPost``, `page` to
    /// ``ImportItem/Hint/wpPage`` — the same hints ``WordPressRESTRung`` produces, so
    /// ``ContentClassifier`` needs no WXR-specific rule.
    ///
    /// An entry with a password has the status `"publish"` too, so its item says so
    /// (``ImportItem/hadPassword``). The text of such a page isn't read, because the page stays out of
    /// the new site. Such a post has no ``ImportItem/images``: the site's pictures are public files, also
    /// when only a draft shows them. The same is true for its ``ImportItem/files``.
    ///
    /// - Parameters:
    ///   - entries: The parsed WXR entries (``WXRParser/parse(_:)``).
    ///   - convert: Converts a body's rendered HTML to Markdown + referenced image URLs.
    /// - Returns: One ``ImportItem`` per published post/page whose body converted to non-empty
    ///   Markdown or that has a password, and one ``ImportProblem`` per entry whose text was lost
    ///   (empty/failed conversion).
    public static func items(from entries: [WXREntry], convert: any ImportHTMLConverter) async
        -> (items: [ImportItem], problems: [ImportProblem]) {
        await items(from: [(WXRChannel(title: nil, link: nil), entries)], convert: convert)
    }

    /// Extracts import items from the files of one site. Squarespace puts one blog in a file, so the
    /// owner of two blogs has two files, and both have the pages. An address that is in more than one
    /// file is read once.
    ///
    /// One page becomes the home page (``ImportItem/isHomePage``): the one at the address of the site
    /// or, in a file without one, the one at `/home`, where Squarespace has it.
    ///
    /// - Parameters:
    ///   - files: What ``WXRParser/parse(_:)`` read from each file.
    ///   - leavingOut: The addresses (``SwitchedOffPage/id``) that the owner doesn't want.
    ///   - convert: Converts a body's rendered HTML to Markdown + referenced image URLs.
    /// - Returns: The items and the problems of all files. They aren't complete when the task is cancelled.
    public static func items(
        from files: [(channel: WXRChannel, entries: [WXREntry])], leavingOut: Set<String> = [], convert: any ImportHTMLConverter
    ) async -> (items: [ImportItem], problems: [ImportProblem]) {
        var items: [ImportItem] = []
        var problems: [ImportProblem] = []
        var seen: Set<String> = []

        // WordPress.com splits a large site into more than one file, so a page can need something from another one.
        let parts = files.map { Parts($0.entries) }
        for (file, own) in zip(files, parts) {
            let blocks = parts.reduce(own.blocks) { $0.merging($1.blocks) { first, _ in first } }
            let attachments = parts.reduce(own.attachments) { $0.merging($1.attachments) { first, _ in first } }
            for entry in file.entries {
                // The caller looks at this too, and uses nothing of it.
                if Task.isCancelled { return (items, problems) }
                guard entry.status == "publish", entry.postType == "post" || entry.postType == "page" else { continue }
                let sourceURL = address(of: entry, in: file.channel)
                let key = addressKey(sourceURL)
                guard !leavingOut.contains(key), seen.insert(key).inserted else { continue }

                if entry.hasPassword, entry.postType == "page" {
                    items.append(ImportItem(
                        sourceURL: sourceURL, title: entry.title, published: entry.published, markdown: "",
                        rung: .wxr, hint: .wpPage, hadPassword: true))
                    continue
                }

                let shared = withSharedBlocks(entry.contentEncoded, blocks: blocks)
                let content = withGalleries(shared.html) { attachments[$0].map { ($0.url, $0.entry.pictureDescription) } }
                var (markdown, images) = await convert.convert(html: content)
                if entry.postType == "post", !entry.hasPassword, let id = entry.mainPictureID, let picture = attachments[id],
                   !images.contains(where: { pictureName($0) == pictureName(picture.url) }) {
                    images.insert(picture.url, at: 0)
                    let words = (picture.entry.pictureDescription ?? "")
                        .components(separatedBy: .newlines).joined(separator: " ")
                        .replacing(#/[\\\[\]]/#) { "\\\($0.output)" }
                    markdown = "![\(words)](\(picture.url))" + (markdown.isEmpty ? "" : "\n\n\(markdown)")
                }
                if markdown.isEmpty {
                    // With a password, an empty post isn't a problem. It stays an item, so that the summary names it.
                    if !entry.hasPassword || !entry.contentEncoded.isEmpty {
                        problems.append(ImportProblem(sourceURL: entry.link,
                                                      message: "Could not convert this entry's content to Markdown"))
                    }
                    guard entry.hasPassword else { continue }
                } else if shared.isMissing {
                    problems.append(ImportProblem(
                        sourceURL: entry.link, message: "A block that is on more than one page isn't in the files", kind: .partMissing))
                }

                var excerpt: String?
                if let excerptHTML = entry.excerptEncoded, !excerptHTML.isEmpty {
                    let convertedExcerpt = await convert.convert(html: excerptHTML)
                    excerpt = convertedExcerpt.markdown.isEmpty ? nil : convertedExcerpt.markdown
                }

                let linked = ImportedFile.links(in: markdown, images: images, siteURL: file.channel.link)
                items.append(ImportItem(
                    sourceURL: sourceURL, title: entry.title, published: entry.published, markdown: linked.text,
                    excerpt: excerpt, images: entry.hasPassword ? [] : linked.images, tags: entry.tags, rung: .wxr,
                    hint: entry.postType == "post" ? .wpPost : .wpPage, hadPassword: entry.hasPassword,
                    files: entry.hasPassword ? [] : linked.files, author: entry.author))
            }
        }

        let channel = files.lazy.map(\.channel)
        markHomePage(in: &items, siteURL: channel.compactMap(\.link).first, siteName: channel.compactMap(\.title).first)
        return (items, problems)
    }

    /// What the pages of a file have only as a number.
    private struct Parts {
        /// The pictures and other files.
        var attachments: [String: (url: String, entry: WXREntry)] = [:]
        /// The content of the blocks that are on more than one page. One that isn't published shows nothing.
        var blocks: [String: String] = [:]

        init(_ entries: [WXREntry]) {
            for entry in entries {
                guard let id = entry.id else { continue }
                if let url = entry.attachmentURL, attachments[id] == nil { attachments[id] = (url, entry) }
                if entry.postType == "wp_block", blocks[id] == nil { blocks[id] = entry.status == "publish" ? entry.contentEncoded : "" }
            }
        }
    }

    /// The complete address of an entry, as ``ImportItem/sourceURL`` has it.
    static func address(of entry: WXREntry, in channel: WXRChannel) -> String {
        ImportSnapshot.normalizeURL(absolute(entry.link, siteURL: channel.link))
    }

    /// What tells the addresses of one site apart. The files of a site can write the same address with and
    /// without `www.`, and with `http` and `https`.
    static func addressKey(_ address: String) -> String {
        guard let url = URLComponents(string: ImportSnapshot.normalizeURL(address)) else { return address }
        let host = url.host ?? ""
        let path = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
        return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + path + (url.query.map { "?" + $0 } ?? "")
    }

    /// Marks the page that is the home page. Its title becomes the name of the site if it says only
    /// that this is the home page, because search engines show it.
    private static func markHomePage(in items: inout [ImportItem], siteURL: String?, siteName: String?) {
        // A site can also be in a folder of its domain.
        let home = siteURL.map(addressKey)
        func page(at path: String) -> Int? {
            items.firstIndex { item in
                guard item.hint == .wpPage, let address = URLComponents(string: item.sourceURL), address.query == nil
                else { return false }
                return address.path.lowercased() == path
            }
        }
        guard let index = items.firstIndex(where: { $0.hint == .wpPage && addressKey($0.sourceURL) == home }) ?? page(at: "/") ?? page(at: "") ?? page(at: "/home"), !items[index].hadPassword else { return }
        items[index].isHomePage = true
        let title = items[index].title?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if ["", "home", "home page", "homepage"].contains(title), let siteName, !siteName.isEmpty { items[index].title = siteName }
    }

    /// The complete address of `link`, which Squarespace writes without the site.
    private static func absolute(_ link: String, siteURL: String?) -> String {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard link.hasPrefix("/"), !link.hasPrefix("//"), let siteURL,
              let base = URL(webAddress: siteURL) else { return link }
        return URL(webAddress: link, relativeTo: base)?.absoluteString ?? link
    }

    /// The name of a picture's file with its two folders, without the size that WordPress adds to the name of
    /// a smaller copy. WordPress has a folder for each month, so two pictures can have the same name.
    private static func pictureName(_ url: String) -> String {
        let name = (URLComponents(string: url)?.path ?? url).split(separator: "/").suffix(3).joined(separator: "/")
        return name.replacing(#/-(\d+x\d+|scaled)(?=\.[A-Za-z]+$)/#, with: "").lowercased()
    }

    /// `html` with the content of each block that is on more than one page. WordPress keeps it in an item of
    /// its own, and the pages have only its number.
    /// - Returns: The content, and whether one of the blocks isn't in `blocks`.
    static func withSharedBlocks(_ html: String, blocks: [String: String]) -> (html: String, isMissing: Bool) {
        var html = html
        var isMissing = false
        // Such a block can have others in it. One that has itself in it ends here.
        for _ in 0..<3 where html.contains("<!-- wp:block {") {
            html = html.replacing(#/<!-- wp:block \{[^}]*"ref":\s*(\d+)[^>]*?-->/#) {
                if let block = blocks[String($0.output.1)] { return block }
                isMissing = true
                return ""
            }
        }
        return (html, isMissing)
    }

    /// `html` with the pictures of each WordPress `[gallery ids="1,2"]`, which names them by their numbers.
    private static func withGalleries(_ html: String, picture: (String) -> (url: String, words: String?)?) -> String {
        guard html.contains("[gallery") else { return html }
        func attribute(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        return html.replacing(#/\[gallery\b[^\]]*\bids="([\d,\s]+)"[^\]]*\]/#) { gallery in
            "\n\n" + gallery.output.1.split(separator: ",").compactMap { picture($0.trimmingCharacters(in: .whitespaces)) }
                .map { "<p><img src=\"\(attribute($0.url))\" alt=\"\(attribute($0.words ?? ""))\"></p>" }.joined() + "\n\n"
        }
    }
}
