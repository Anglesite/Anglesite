import Foundation

/// Makes the pages for an account's old posts (#2693): plain HTML, a style sheet, and the pictures,
/// sound and video that the posts show.
///
/// All of it goes in one folder of `Source/public/`, so the site's build copies it as it is, and the
/// check before a publish reads it like the rest of the site. Nothing goes in `src/content/`, which
/// the feeds, the sitemap and the posts to followers are made from: a follower who got an old post
/// again would take it for a new one.
///
/// Each link between the pages is relative. The same files also work at the root of the old server's
/// host.
struct OldPostsPages {
    static let postsOnPage = 50
    /// The largest file that Cloudflare publishes.
    static let maximumFileBytes = 25 * 1024 * 1024

    /// A file of the archive, and its path in the folder.
    struct Copy: Equatable {
        let from: String
        let to: String
    }

    /// The posts that get a page, newest first. The others would stop every publish of the site: see
    /// ``OldPostCheck``.
    private(set) var posts: [MastodonArchive.Post]
    private let archive: MastodonArchive
    private let name: String
    private let picture: Copy?
    private var ids: Set<String>

    init(_ archive: MastodonArchive) {
        self.archive = archive
        name = OldPostCheck.stopsPublish(archive.account.displayName) ? archive.account.username : archive.account.displayName
        picture = archive.account.picture.flatMap { path in
            Self.fileExtension(of: path, kind: .image).map { Copy(from: path, to: "avatar.\($0)") }
        }
        posts = archive.posts
        ids = Set(posts.map(\.id))
        // A post that answers one without a page gets another link, so it is checked again.
        var kept: [MastodonArchive.Post]
        repeat {
            kept = posts
            posts = kept.filter { !OldPostCheck.stopsPublish(entry($0, root: "./")) }
            ids = Set(posts.map(\.id))
        } while posts.count < kept.count
    }

    // MARK: Files

    /// The text files, by their path in the folder.
    func texts() -> [String: String] {
        var files = ["style.css": Self.style]
        let pages = stride(from: 0, to: posts.count, by: Self.postsOnPage).map {
            posts[$0 ..< min($0 + Self.postsOnPage, posts.count)]
        }
        for (index, posts) in pages.enumerated() {
            files[index == 0 ? "index.html" : "page/\(index + 1).html"] = list(posts, page: index + 1, of: pages.count)
        }
        for post in posts { files["posts/\(post.id).html"] = page(post) }
        return files
    }

    /// The files to copy from the archive.
    func copies() -> [Copy] {
        posts.flatMap { post in post.media.indices.compactMap { copy(of: post, at: $0) } } + [picture].compactMap { $0 }
    }

    private func copy(of post: MastodonArchive.Post, at index: Int) -> Copy? {
        let media = post.media[index]
        guard let path = media.path, (archive.files.size(of: path) ?? .max) <= Self.maximumFileBytes,
              let fileExtension = Self.fileExtension(of: path, kind: media.kind) else { return nil }
        return Copy(from: path, to: "media/\(post.id)-\(index + 1).\(fileExtension)")
    }

    /// The extension in `path` when it is one of `kind`'s. An archive could name any file as a
    /// picture, and an SVG or HTML file can carry a script.
    private static func fileExtension(of path: String, kind: MastodonArchive.Media.Kind) -> String? {
        let known: Set<String> = switch kind {
        case .image: ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "heif"]
        case .video: ["mp4", "m4v", "webm", "mov"]
        case .audio: ["mp3", "ogg", "oga", "wav", "flac", "opus", "aac", "m4a", "3gp", "wma"]
        }
        let found = (path as NSString).pathExtension.lowercased()
        return known.contains(found) ? found : nil
    }

    // MARK: Pages

    /// To the site that these pages are in.
    private static let home = #"<a href="/">Home</a>"#
    /// Not `@name@host`: a server's handles can end with another host than its pages.
    private var account: String { "@\(archive.account.username) on \(archive.account.host)" }

    private func list(_ posts: ArraySlice<MastodonArchive.Post>, page: Int, of pages: Int) -> String {
        let root = page == 1 ? "./" : "../"
        var links: [String] = []
        if page > 1 { links.append(#"<a rel="prev" href="\#(page == 2 ? root : "\(page - 1)")">Newer posts</a>"#) }
        if page < pages { links.append(#"<a rel="next" href="\#(page == 1 ? "page/2" : "\(page + 1)")">Older posts</a>"#) }
        links.append(Self.home)
        let first = self.posts.last.map { Self.day($0.published) } ?? "", last = self.posts.first.map { Self.day($0.published) } ?? ""
        return document(
            title: page == 1 ? "Old posts of \(account)" : "Old posts of \(account), page \(page)", root: root,
            body: """
                <main class="h-feed">
                <header>
                \(avatar(root: root))<h1 class="p-name">Old posts of \(Self.escape(name))</h1>
                <p>Posted as \(Self.escape(account)) from \(first) to \(last).</p>
                </header>
                \(posts.map { entry($0, root: root) }.joined(separator: "\n"))
                <nav aria-label="Pages">\(links.joined(separator: " "))</nav>
                </main>
                """)
    }

    private func page(_ post: MastodonArchive.Post) -> String {
        document(
            title: "\(name), \(Self.day(post.published))", root: "../",
            body: """
                <main>
                <h1>Old post of \(Self.escape(name))</h1>
                \(entry(post, root: "../"))
                <nav aria-label="Pages"><a href="../">All old posts</a> \(Self.home)</nav>
                </main>
                """)
    }

    private func document(title: String, root: String, body: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(Self.escape(title))</title>
        <link rel="stylesheet" href="\(root)style.css">
        </head>
        <body data-pagefind-ignore="all">
        \(body)
        </body>
        </html>

        """
    }

    private func avatar(root: String) -> String {
        picture.map { "<img src=\"\(root)\($0.to)\" alt=\"\" width=\"64\" height=\"64\">\n" } ?? ""
    }

    // MARK: One post

    /// The post as an `h-entry`. `root` leads from the page to the folder.
    private func entry(_ post: MastodonArchive.Post, root: String) -> String {
        var parts: [String] = []
        if let address = post.inReplyTo {
            let target = ownPost(address, root: root)
            parts.append(#"<p class="reply">In reply to <a class="u-in-reply-to" href="\#(Self.escape(target ?? address.absoluteString))">\#(target == nil ? "a post on \(Self.escape(address.host ?? ""))" : "an earlier post")</a></p>"#)
        }
        let language = post.language.map { " lang=\"\($0)\"" } ?? ""
        let text = OldPostHTML.clean(post.html) { link($0, root: root) }
        let content = (text.isEmpty ? [] : ["<div class=\"e-content\"\(language)>\(text)</div>"]) + poll(post)
        let media = post.media.indices.map { figure(post, at: $0, root: root) }
        if let warning = post.warning {
            parts.append("<details>\n<summary class=\"p-summary\"\(language)>\(OldPostHTML.linkingEmail(warning))</summary>\n\((content + media).joined(separator: "\n"))\n</details>")
        } else if post.isSensitive, !media.isEmpty {
            parts += content + ["<details>\n<summary>Sensitive content</summary>\n\(media.joined(separator: "\n"))\n</details>"]
        } else {
            parts += content + media
        }
        var dates = "<a class=\"u-url\" href=\"\(root == "./" ? "" : root)posts/\(post.id)\"><time class=\"dt-published\" datetime=\"\(ISO8601Timestamp.string(from: post.published))\">\(Self.day(post.published))</time></a>"
        if let updated = post.updated, updated > post.published {
            dates += " (edited <time class=\"dt-updated\" datetime=\"\(ISO8601Timestamp.string(from: updated))\">\(Self.day(updated))</time>)"
        }
        parts.append("<footer>\(dates) by <a class=\"p-author h-card\" href=\"\(root)\">\(Self.escape(name))</a></footer>")
        return "<article class=\"h-entry\">\n\(parts.joined(separator: "\n"))\n</article>"
    }

    private func poll(_ post: MastodonArchive.Post) -> [String] {
        guard !post.choices.isEmpty else { return [] }
        let choices = post.choices.map {
            "<li>\(OldPostHTML.linkingEmail(DisplayString.safe($0.text))): \($0.votes) \($0.votes == 1 ? "vote" : "votes")</li>"
        }
        return ["<ul class=\"poll\">\(choices.joined())</ul>"]
    }

    private func figure(_ post: MastodonArchive.Post, at index: Int, root: String) -> String {
        let media = post.media[index]
        let description = DisplayString.safe(media.description ?? "")
        guard let copy = copy(of: post, at: index) else {
            let name = switch media.kind {
            case .image: "A picture"
            case .video: "A video"
            case .audio: "A sound"
            }
            let label = description.isEmpty ? "" : ": \(OldPostHTML.linkingEmail(description))"
            return "<p class=\"missing\">\(name) of this post isn't here\(label)</p>"
        }
        let source = "\(root == "./" ? "" : root)\(copy.to)"
        var size = ""
        if let width = media.width, let height = media.height, width > 0, height > 0 {
            size = " width=\"\(width)\" height=\"\(height)\""
        }
        // An attribute can't hold a link, so an email address in the description goes below the file.
        let linked = OldPostHTML.linkingEmail(description)
        let hasEmail = linked != Self.escape(description)
        let attribute = Self.escape(hasEmail ? OldPostHTML.withoutEmail(description) : description)
        let caption = hasEmail ? "\n<p class=\"caption\">\(linked)</p>" : ""
        switch media.kind {
        case .image:
            return "<img class=\"u-photo\" src=\"\(source)\" alt=\"\(attribute)\"\(size) loading=\"lazy\">\(caption)"
        case .video, .audio:
            let label = attribute.isEmpty ? "" : " aria-label=\"\(attribute)\""
            return "<\(media.kind) class=\"u-\(media.kind)\" src=\"\(source)\" controls preload=\"metadata\"\(label)\(media.kind == .video ? size : "")></\(media.kind)>\(caption)"
        }
    }

    /// The address to write for a link in a post. A hashtag on the old server leads to a list that
    /// stops with the server, so only its text stays.
    private func link(_ address: URL, root: String) -> String? {
        if address.host?.lowercased() == archive.account.host, address.path.hasPrefix("/tags/") { return nil }
        return ownPost(address, root: root) ?? address.absoluteString
    }

    /// The page of the post at `address`, when it is one of these posts. So a thread stays together
    /// after the old server stops.
    private func ownPost(_ address: URL, root: String) -> String? {
        guard address.host?.lowercased() == archive.account.host, ids.contains(address.lastPathComponent),
              address.path.contains("/statuses/") || address.path.hasPrefix("/@") else { return nil }
        return "\(root == "./" ? "" : root)posts/\(address.lastPathComponent)"
    }

    private static func escape(_ text: String) -> String { OldPostHTML.escape(text) }

    /// The day in UTC, the same on every Mac that makes the pages.
    private static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US"), timeZone: .gmt).month(.wide).day().year())
    }

    private static let style = """
        :root { color-scheme: light dark; }
        body { font: 1.0625rem/1.5 system-ui, sans-serif; margin: 0 auto; max-width: 38rem; padding: 1.5rem 1rem; overflow-wrap: anywhere; }
        h1 { font-size: 1.5rem; line-height: 1.25; }
        article { border-top: 1px solid GrayText; padding: 1rem 0; }
        article p { margin: 0 0 0.75rem; }
        header img { border-radius: 0.5rem; }
        article img, article video { display: block; height: auto; margin: 0.75rem 0; max-width: 100%; }
        article audio { display: block; margin: 0.75rem 0; width: 100%; }
        summary { cursor: pointer; }
        footer, .reply, .missing, .caption { font-size: 0.9375rem; }
        nav { border-top: 1px solid GrayText; display: flex; gap: 1.5rem; padding-top: 1rem; }

        """
}
