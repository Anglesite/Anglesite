import Foundation
import AnglesiteTestSupport
import Testing
@testable import AnglesiteCore

/// A folder like the one a Mastodon archive unpacks to.
private struct ArchiveFixture {
    let directory: URL
    var root: URL { directory.appendingPathComponent("archive", isDirectory: true) }
    var source: URL { directory.appendingPathComponent("Source", isDirectory: true) }

    static let everyone = "https://www.w3.org/ns/activitystreams#Public"
    static let followers = "https://social.example.com/users/amy/followers"

    init(username: String = "amy", _ items: [[String: Any]]) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-anglesite-old-posts-\(UUID().uuidString)", isDirectory: true)
        for folder in ["archive/media_attachments/files/1/original", "Source/src/content/notes"] {
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try write("actor.json", [
            "id": "https://social.example.com/users/\(username)", "url": "https://social.example.com/@\(username)",
            "preferredUsername": username, "name": "Amy <3", "icon": ["type": "Image", "url": "avatar.png"],
        ])
        try write("outbox.json", ["type": "OrderedCollection", "orderedItems": items])
        try Data("avatar".utf8).write(to: root.appendingPathComponent("avatar.png"))
        try Data("picture".utf8).write(to: root.appendingPathComponent("media_attachments/files/1/original/cat.jpg"))
    }

    private func write(_ name: String, _ json: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: json).write(to: root.appendingPathComponent(name))
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    func archive() throws -> MastodonArchive { try MastodonArchive(files: ArchiveFiles(at: root)) }

    func store(commit: @escaping OldPostsStore.Commit = { _, _, _ in "abc" }) -> OldPostsStore {
        OldPostsStore(sourceDirectory: source, commit: commit)
    }

    /// Everything in the site, by path.
    func siteFiles() throws -> [String: Data] {
        let root = source.resolvingSymlinksInPath().path
        var files: [String: Data] = [:]
        for case let url as URL in FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey])! {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            files[String(url.resolvingSymlinksInPath().path.dropFirst(root.count + 1))] = try Data(contentsOf: url)
        }
        return files
    }

    static func item(
        _ id: String, _ content: String, to: [String] = [everyone], cc: [String] = [followers],
        type: String = "Create", _ more: [String: Any] = [:]
    ) -> [String: Any] {
        let object: [String: Any] = [
            "id": "https://social.example.com/users/amy/statuses/\(id)", "type": "Note",
            "url": "https://social.example.com/@amy/\(id)", "published": "2023-03-0\(id.last!)T10:00:00Z",
            "to": to, "cc": cc, "content": content, "contentMap": ["en": content], "attachment": [Any](),
        ]
        return ["id": "x", "type": type, "to": to, "cc": cc, "object": object.merging(more) { $1 }]
    }
}

@Suite("Old Mastodon posts (#2693)")
struct OldPostsTests {
    @Test("followers-only and direct posts never reach the site, and boosts don't either")
    func onlyPublicPosts() async throws {
        let mentioned = "https://other.example/users/bob"
        var disagreeing = ArchiveFixture.item("106", "<p>SECRET disagreeing</p>")
        disagreeing["to"] = [ArchiveFixture.followers]
        disagreeing["cc"] = [String]()
        var silent = ArchiveFixture.item("107", "<p>SECRET silent</p>", ["to": NSNull(), "cc": NSNull()])
        silent["to"] = nil
        silent["cc"] = nil
        let fixture = try ArchiveFixture([
            ArchiveFixture.item("101", "<p>public</p>"),
            ArchiveFixture.item("102", "<p>quiet public</p>", to: [ArchiveFixture.followers], cc: [ArchiveFixture.everyone]),
            ArchiveFixture.item("103", "<p>SECRET followers</p>", to: [ArchiveFixture.followers], cc: [], [
                "attachment": [["type": "Document", "mediaType": "image/jpeg", "name": "SECRET picture",
                                "url": "/media_attachments/files/1/original/cat.jpg"]],
            ]),
            ArchiveFixture.item("104", "<p>SECRET direct</p>", to: [mentioned], cc: []),
            ["type": "Announce", "to": [ArchiveFixture.everyone], "object": "https://other.example/SECRET/105"],
            disagreeing, silent,
        ])
        defer { fixture.remove() }

        let archive = try fixture.archive()
        #expect(archive.posts.map(\.id) == ["102", "101"])
        #expect(archive.privatePosts == 4)
        #expect(archive.unreadablePosts == 0)

        _ = try await fixture.store().add(archive)
        let files = try fixture.siteFiles()
        #expect(files.keys.filter { $0.contains("/posts/") }.sorted() == [
            "public/old-posts/social.example.com/posts/101.html", "public/old-posts/social.example.com/posts/102.html",
        ])
        #expect(!files.keys.contains { $0.contains("/media/") })
        for (path, data) in files {
            #expect(!String(decoding: data, as: UTF8.self).contains("SECRET"), "\(path)")
        }
    }

    @Test("adds files in its own folder only, in one commit")
    func staysInItsFolder() async throws {
        let fixture = try ArchiveFixture([ArchiveFixture.item("101", "<p>hello</p>")])
        defer { fixture.remove() }
        try Data("own".utf8).write(to: fixture.source.appendingPathComponent("src/content/notes/own.md"))
        let record = try await fixture.store { _, paths, _ in
            #expect(paths == ["public/old-posts/social.example.com"])
            return "abc"
        }.add(try fixture.archive())

        #expect(record == OldPostsRecord(username: "amy", host: "social.example.com", posts: 1, postPaths: ["/users/amy/statuses/"]))
        #expect(fixture.store().accounts() == [record])
        let outside = try fixture.siteFiles().keys.filter { !$0.hasPrefix("public/old-posts/social.example.com/") }
        #expect(outside == ["src/content/notes/own.md"])
    }

    @Test("a newer archive replaces the same account's posts, and never another account's")
    func replaces() async throws {
        let first = try ArchiveFixture([ArchiveFixture.item("101", "<p>one</p>"), ArchiveFixture.item("102", "<p>two</p>")])
        let newer = try ArchiveFixture([ArchiveFixture.item("102", "<p>two</p>"), ArchiveFixture.item("103", "<p>three</p>")])
        let other = try ArchiveFixture(username: "bob", [ArchiveFixture.item("104", "<p>four</p>")])
        defer { [first, newer, other].forEach { $0.remove() } }
        let store = first.store()
        _ = try await store.add(try first.archive())
        _ = try await store.add(try newer.archive())
        let posts = try first.siteFiles().keys.filter { $0.contains("/posts/") }.map { ($0 as NSString).lastPathComponent }
        #expect(posts.sorted() == ["102.html", "103.html"])
        #expect(store.accounts().map(\.posts) == [2])

        await #expect(throws: OldPostsStore.Failure.anotherAccount("@amy")) {
            try await store.add(try other.archive())
        }
    }

    @Test("the site's history gets the new pages, and loses the ones that a newer archive hasn't")
    func commits() async throws {
        let first = try ArchiveFixture([ArchiveFixture.item("101", "<p>one</p>"), ArchiveFixture.item("102", "<p>two</p>")])
        let newer = try ArchiveFixture([ArchiveFixture.item("102", "<p>two</p>")])
        defer { [first, newer].forEach { $0.remove() } }
        try Data("own".utf8).write(to: first.source.appendingPathComponent("own.txt"))
        try CommittedFiles.start(in: first.source)
        try Data("not finished".utf8).write(to: first.source.appendingPathComponent("own.txt"))
        let store = OldPostsStore(sourceDirectory: first.source)

        _ = try await store.add(try first.archive())
        let posts = "public/old-posts/social.example.com/posts"
        #expect(try CommittedFiles.contents(of: "\(posts)/101.html", in: first.source).contains("<p>one</p>"))
        _ = try await store.add(try newer.archive())
        #expect(throws: CommittedFiles.GitFailure.self) {
            try CommittedFiles.contents(of: "\(posts)/101.html", in: first.source)
        }
        #expect(try CommittedFiles.contents(of: "\(posts)/102.html", in: first.source).contains("<p>two</p>"))
        #expect(try CommittedFiles.contents(of: "own.txt", in: first.source) == "own")
        // The same archive again changes nothing, and that is no failure.
        let account = try await store.add(try newer.archive())

        try await store.remove(account)
        #expect(throws: CommittedFiles.GitFailure.self) {
            try CommittedFiles.contents(of: "\(posts)/102.html", in: first.source)
        }
        #expect(try CommittedFiles.contents(of: "own.txt", in: first.source) == "own")
        #expect(store.accounts().isEmpty)
    }

    @Test("pages that aren't in the site's history are a failure, each time")
    func notCommitted() async throws {
        let fixture = try ArchiveFixture([ArchiveFixture.item("101", "<p>one</p>")])
        let edited = try ArchiveFixture([ArchiveFixture.item("101", "<p>one, edited</p>")])
        defer { [fixture, edited].forEach { $0.remove() } }
        try Data("own".utf8).write(to: fixture.source.appendingPathComponent("own.txt"))
        try CommittedFiles.start(in: fixture.source)
        let failing = fixture.store { _, _, _ in nil }
        for _ in 1...2 {
            await #expect(throws: OldPostsStore.Failure.notCommitted) { try await failing.add(try fixture.archive()) }
        }
        let account = try await OldPostsStore(sourceDirectory: fixture.source).add(try fixture.archive())
        // The number of posts is the same.
        for _ in 1...2 {
            await #expect(throws: OldPostsStore.Failure.notCommitted) { try await failing.add(try edited.archive()) }
        }
        await #expect(throws: OldPostsStore.Failure.notCommitted) { try await failing.remove(account) }
        #expect(failing.accounts() == [account])
    }

    @Test("files that Anglesite didn't make aren't replaced")
    func keepsOtherFiles() async throws {
        let fixture = try ArchiveFixture([ArchiveFixture.item("101", "<p>x</p>")])
        defer { fixture.remove() }
        let folder = fixture.source.appendingPathComponent("public/old-posts/social.example.com")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("own".utf8).write(to: folder.appendingPathComponent("index.html"))
        await #expect(throws: OldPostsStore.Failure.folderInUse("public/old-posts/social.example.com")) {
            try await fixture.store().add(try fixture.archive())
        }
        #expect(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8) == "own")
    }

    @Test("a post that would stop every publish is left out, and an email address becomes a link")
    func passesTheCheck() throws {
        let picture: [String: Any] = [
            "type": "Document", "mediaType": "image/jpeg", "name": "Card: jo@example.com",
            "url": "/media_attachments/files/1/original/cat.jpg",
        ]
        let fixture = try ArchiveFixture([
            ArchiveFixture.item("101", "<p>my number is 123-45-6789</p>"),
            ArchiveFixture.item("102", "<p>212-555-1234, <a href=\"https://x.example/p/2125551234\">x</a></p>"),
            ArchiveFixture.item("103", "<p><a href=\"https://x.example/jo@example.com\">x</a></p>"),
            ArchiveFixture.item("104", "<p>at 1700000000, on 2023-03-04, by @jo@example.com</p>", ["summary": "mail jo@example.com"]),
            ArchiveFixture.item("105", "<p>x</p>", [
                "attachment": [picture], "inReplyTo": "https://social.example.com/users/amy/statuses/101",
            ]),
        ])
        defer { fixture.remove() }
        let pages = OldPostsPages(try fixture.archive())
        #expect(pages.posts.map(\.id) == ["105", "104", "102"])
        let texts = pages.texts()
        #expect(texts.values.allSatisfy { !OldPostCheck.stopsPublish($0) })
        let fourth = try #require(texts["posts/104.html"]), fifth = try #require(texts["posts/105.html"])
        #expect(fourth.contains(#">mail <a href="mailto:jo@example.com">jo@example.com</a></summary>"#))
        #expect(fifth.contains(#"alt="Card: (email address)" loading"#))
        #expect(fifth.contains(#"<p class="caption">Card: <a href="mailto:jo@example.com">jo@example.com</a></p>"#))
        // The post before it has no page here.
        #expect(fifth.contains(#"href="https://social.example.com/users/amy/statuses/101">a post on social.example.com</a>"#))
    }

    @Test("finds what the check before a publish finds", arguments: [
        ("212-555-1234", false), ("2023-03-04", false), ("1123-45-6789", false),
        ("番号123-45-6789", true), ("é123-45-6789é", true), ("123-45-6789", true), ("AKIAABCDEFGHIJKLMNOP", true),
        ("jo@example.com", true), ("@jo@example.com", false), ("a@b@example.com", true), ("jo@example", false),
        (#"<a href="mailto:jo@example.com">jo@example.com</a>"#, false), (#"<a href="mailto:jo@example.com">bo@example.com</a>"#, true),
        ("https://x.example/keystatic/", true), ("a keystatic site", false),
    ])
    func check(html: String, stops: Bool) {
        #expect(OldPostCheck.stopsPublish(html) == stops)
    }

    @Test("uses the same patterns as the check before a publish")
    func samePatterns() throws {
        let gate = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/Template/scripts/gate-checks.ts"), encoding: .utf8)
        for (source, ignoresCase) in OldPostCheck.gatePatterns {
            // `g` changes nothing here: it finds more than the first match.
            #expect(["/\(source)/\(ignoresCase ? "i" : "")", "/\(source)/g\(ignoresCase ? "i" : "")"].contains { gate.contains($0) }, "\(source)")
        }
    }

    @Test("a post's page has its text, date, pictures, thread and poll")
    func page() throws {
        let fixture = try ArchiveFixture([
            ArchiveFixture.item("101", "<p>first</p>"),
            ArchiveFixture.item("102", "<p>second <a href=\"https://social.example.com/tags/cats\">#<span>cats</span></a></p>", [
                "inReplyTo": "https://social.example.com/users/amy/statuses/101",
                "attachment": [
                    ["type": "Document", "mediaType": "image/jpeg", "name": "My \"cat\"", "width": 4, "height": 3,
                     "url": "/system/media_attachments/files/1/original/cat.jpg"],
                    ["type": "Document", "mediaType": "video/mp4", "url": "/media_attachments/files/2/gone.mp4"],
                ],
                "oneOf": [["name": "Yes", "replies": ["totalItems": 1]], ["name": "No", "replies": ["totalItems": 2]]],
            ]),
            ArchiveFixture.item("103", "<p>hidden</p>", ["summary": "Spoiler", "inReplyTo": "https://other.example/1"]),
        ])
        defer { fixture.remove() }
        let pages = OldPostsPages(try fixture.archive())
        #expect(pages.copies() == [
            .init(from: "media_attachments/files/1/original/cat.jpg", to: "media/102-1.jpg"),
            .init(from: "avatar.png", to: "avatar.png"),
        ])
        let texts = pages.texts()
        let second = try #require(texts["posts/102.html"])
        #expect(second.contains(#"<div class="e-content" lang="en"><p>second #cats</p></div>"#))
        #expect(second.contains(#"<a class="u-in-reply-to" href="../posts/101">an earlier post</a>"#))
        #expect(second.contains(#"<img class="u-photo" src="../media/102-1.jpg" alt="My &quot;cat&quot;" width="4" height="3" loading="lazy">"#))
        #expect(second.contains("A video of this post isn't here"))
        #expect(second.contains("<li>Yes: 1 vote</li><li>No: 2 votes</li>"))
        #expect(second.contains(#"<a class="u-url" href="../posts/102"><time class="dt-published" datetime="2023-03-02T10:00:00Z">March 2, 2023</time></a>"#))
        let third = try #require(texts["posts/103.html"])
        #expect(third.contains("<summary class=\"p-summary\" lang=\"en\">Spoiler</summary>\n<div class=\"e-content\""))
        #expect(third.contains(#"href="https://other.example/1">a post on other.example</a>"#))
        let index = try #require(texts["index.html"])
        #expect(index.contains(#"<img src="./avatar.png" alt="""#))
        #expect(index.contains(#"src="media/102-1.jpg""#))
        #expect(index.contains("Old posts of Amy &lt;3"))
    }

    @Test("long lists go on more than one page, newest first")
    func listPages() throws {
        let count = OldPostsPages.postsOnPage + 1
        let fixture = try ArchiveFixture((1...count).map { ArchiveFixture.item("\(1000 + $0)", "<p>x</p>", ["published": "2023-01-01T00:\($0 < 10 ? "0" : "")\($0):00Z"]) })
        defer { fixture.remove() }
        let texts = OldPostsPages(try fixture.archive()).texts()
        let index = try #require(texts["index.html"]), second = try #require(texts["page/2.html"])
        #expect(index.contains(#"<a rel="next" href="page/2">"#) && index.contains("posts/\(1000 + count)"))
        #expect(second.contains(#"<a rel="prev" href="../">"#) && second.contains("../posts/1001"))
        #expect(texts["page/3.html"] == nil)
    }

    @Test("cleaned text is valid HTML without scripts, styles or attributes", arguments: [
        ("<p>a<br />b &amp; c &lt;d&gt;</p>", "<p>a<br>b &amp; c &lt;d&gt;</p>"),
        ("<p>one<p>two", "<p>one</p><p>two</p>"),
        ("<p onclick=\"x()\" class=\"u-url\">a <b>b</p> c", "<p>a <strong>b</strong></p> c"),
        ("<script>alert(1)</script><style>p{}</style><img src=x onerror=y>ok", "ok"),
        ("<a href=\"javascript:alert(1)\">x</a>", "x"),
        ("<a href=\"https://e.example/?a=1&amp;b=%22\" rel=\"me\"><span class=\"invisible\">https://</span><span>e.example</span></a>",
         "<a href=\"https://e.example/?a=1&amp;b=%22\">https://e.example</a>"),
        ("<p>x<ul>\n<li>1<li>2</ul>", "<p>x</p><ul><li>1</li><li>2</li></ul>"),
        ("<ul>loose</ul></p>", "<ul><li>loose</li></ul>"),
        ("a < b <!-- c --> d", "a &lt; b  d"),
        ("<p>write amy@site.example, or @amy@site.example</p>",
         "<p>write <a href=\"mailto:amy@site.example\">amy@site.example</a>, or @amy@site.example</p>"),
    ])
    func cleans(html: String, expected: String) {
        #expect(OldPostHTML.clean(html) { $0.absoluteString } == expected)
    }

    @Test("a file outside the folder can't be read, and an unsafe number makes no page")
    func staysInTheArchive() throws {
        let fixture = try ArchiveFixture([
            ArchiveFixture.item("101", "<p>x</p>", ["attachment": [
                ["type": "Document", "mediaType": "image/jpeg", "url": "../Source/secret.jpg"],
                ["type": "Document", "mediaType": "image/svg+xml", "url": "avatar.svg"],
            ]]),
            ArchiveFixture.item("102", "<p>y</p>", ["id": "https://social.example.com/users/amy/statuses/..%2F9"]),
        ])
        defer { fixture.remove() }
        try Data("secret".utf8).write(to: fixture.source.appendingPathComponent("secret.jpg"))
        try Data("<svg/>".utf8).write(to: fixture.root.appendingPathComponent("avatar.svg"))
        let archive = try fixture.archive()
        #expect(archive.posts.map(\.id) == ["101"])
        #expect(archive.unreadablePosts == 1)
        #expect(OldPostsPages(archive).copies().map(\.to) == ["avatar.png"])
        #expect(try ArchiveFiles(at: fixture.root).contents(of: "../Source/secret.jpg") == nil)
    }

    @Test("the kept posts don't count as places that name the old account")
    func notAnOldAccountLink() async throws {
        let fixture = try ArchiveFixture([ArchiveFixture.item("101", "<p>x</p>")])
        defer { fixture.remove() }
        _ = try await fixture.store().add(try fixture.archive())
        let links = OldAccountLinks(handle: "@amy@social.example.com", actor: "https://social.example.com/users/amy")
        #expect(links.find(in: fixture.source).isEmpty)

        // The owner's own page about it does, whatever its folder is called.
        let own = fixture.source.appendingPathComponent("src/pages/old-posts")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try Data("<a href=\"https://social.example.com/@amy\">me</a>".utf8).write(to: own.appendingPathComponent("index.astro"))
        #expect(links.find(in: fixture.source).count == 1)
    }
}

@Suite("Reading a ZIP file (#2693)")
struct ArchiveFilesTests {
    /// Made with Python's `zipfile`: `a.txt` is stored, `folder/b.txt` is deflated.
    private static let zip = Data(base64Encoded: "UEsDBBQAAAAAAAAAIVYL+UNWBgAAAAYAAAAFAAAAYS50eHRzdG9yZWRQSwMEFAAAAAgAAAAhVosVvbsgAAAAoA8AAAwAAABmb2xkZXIvYi50eHTtxaENAEAIBLBZSY5XL9k/jIFpTdPv13Ri27Zt27bPXlBLAQIUAxQAAAAAAAAAIVYL+UNWBgAAAAYAAAAFAAAAAAAAAAAAAACAAQAAAABhLnR4dFBLAQIUAxQAAAAIAAAAIVaLFb27IAAAAKAPAAAMAAAAAAAAAAAAAACAASkAAABmb2xkZXIvYi50eHRQSwUGAAAAAAIAAgBtAAAAcwAAAAAA")!

    private func withFile(_ data: Data, _ body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-anglesite-\(UUID().uuidString).zip")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url)
    }

    @Test func readsStoredFiles() throws {
        try withFile(Self.zip) { url in
            let files = try ArchiveFiles(at: url)
            #expect(try files.contents(of: "a.txt") == Data("stored".utf8))
            #expect(files.size(of: "folder/b.txt") == 4000)
            #expect(try files.contents(of: "c.txt") == nil)
        }
    }

    #if canImport(Compression)
    @Test func readsDeflatedFiles() throws {
        try withFile(Self.zip) { url in
            let contents = try ArchiveFiles(at: url).contents(of: "folder/b.txt")
            #expect(contents == Data(String(repeating: "deflated", count: 500).utf8))
        }
    }
    #endif

    @Test("a download that stopped early, or another kind of file, is refused", arguments: [0, 10, 60, 150])
    func refusesDamagedFiles(length: Int) throws {
        try withFile(Self.zip.prefix(length)) { url in
            #expect(throws: ArchiveFiles.Failure.unreadable) { try ArchiveFiles(at: url) }
        }
    }

    @Test func lateDamageIsFoundWhenTheFileIsRead() throws {
        var damaged = Self.zip
        damaged[0] = 0
        try withFile(damaged) { url in
            #expect(throws: ArchiveFiles.Failure.unreadable) { try ArchiveFiles(at: url).contents(of: "a.txt") }
        }
    }
}

@MainActor
@Suite("Keep Old Mastodon Posts (#2693)")
struct OldPostsModelTests {
    @Test func reviewsThenAdds() async throws {
        let fixture = try ArchiveFixture([
            ArchiveFixture.item("101", "<p>x</p>", ["attachment": [
                ["type": "Document", "mediaType": "image/jpeg", "url": "/media_attachments/files/1/original/cat.jpg"],
                ["type": "Document", "mediaType": "image/jpeg", "url": "/media_attachments/files/2/gone.jpg"],
            ]]),
            ArchiveFixture.item("102", "<p>y</p>", to: [], cc: []),
            ArchiveFixture.item("103", "<p>my number is 123-45-6789</p>"),
        ])
        defer { fixture.remove() }
        try Data("SITE_URL=https://amy.example\n".utf8).write(to: fixture.source.appendingPathComponent(".site-config"))
        let model = OldPostsModel { _, _, _ in "abc" }
        model.configure(sourceDirectory: fixture.source, configDirectory: fixture.directory)
        model.open()
        model.choose(fixture.root)
        await model.settled()
        let summary = OldPostsModel.Summary(
            name: "@amy", host: "social.example.com", posts: 1, media: 1, mediaBytes: 7, missingMedia: 1, privatePosts: 1,
            unreadablePosts: 0, stoppedPosts: 1)
        #expect(model.step == .review(summary))
        #expect(!FileManager.default.fileExists(atPath: fixture.source.appendingPathComponent("public").path))

        model.add()
        await model.settled()
        let record = OldPostsRecord(username: "amy", host: "social.example.com", posts: 1, postPaths: ["/users/amy/statuses/"])
        #expect(model.step == .added(record))
        #expect(model.accounts == [record])
        #expect(model.address(of: record)?.absoluteString == "https://amy.example/old-posts/social.example.com/")

        model.startOver()
        model.keepOldAddresses(of: record)
        #expect(model.oldAddressState(of: record) == .waiting)
        model.remove(record)
        await model.settled()
        // The same posts added again need a new yes.
        #expect(model.oldAddressState(of: record) == .off)
        #expect(model.step == .start && model.failure == nil)
        #expect(model.accounts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.source.appendingPathComponent("public/old-posts/social.example.com").path))
    }

    @Test func saysWhatIsWrong() async throws {
        let fixture = try ArchiveFixture([ArchiveFixture.item("101", "<p>x</p>", to: [], cc: [])])
        defer { fixture.remove() }
        let model = OldPostsModel { _, _, _ in nil }
        model.configure(sourceDirectory: fixture.source, configDirectory: fixture.directory)
        model.choose(fixture.root)
        await model.settled()
        #expect(model.failure == .noPublicPosts)
        model.choose(fixture.source)
        await model.settled()
        #expect(model.failure == .notAnArchive)
        #expect(model.step == .start)
    }
}
