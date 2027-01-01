import Foundation

/// A translation of a page that nobody has checked yet (#2947).
///
/// It is in the site's `Config/` and never in `Source/`. So no build, publish, backup or clone of the
/// site can have it, and there is no list or feed that has to leave it out.
public struct TranslationDraft: Codable, Sendable, Equatable, Identifiable {
    /// One passage of the page and its translation.
    public struct Text: Codable, Sendable, Equatable {
        /// The passage in the page's own language, with its marks.
        public let source: String
        public var translation: String
        /// Whether the words around a link or other markup were translated apart from each other, which
        /// can give a wrong word order.
        public var isInParts: Bool
        /// Whether the translator gave nothing, so that `translation` has the original words.
        public var isUntranslated: Bool

        /// Creates a passage with its translation.
        public init(source: String, translation: String, isInParts: Bool = false, isUntranslated: Bool = false) {
            self.source = source
            self.translation = translation
            self.isInParts = isInParts
            self.isUntranslated = isUntranslated
        }
    }

    /// The page's file, relative to `Source/`.
    public let file: String
    /// The language of the translation.
    public let language: String
    /// The address for the new page.
    public var path: String
    public var texts: [Text]

    public var id: String { "\(file) \(language.lowercased())" }

    /// Creates a draft.
    public init(file: String, language: String, path: String, texts: [Text]) {
        self.file = file
        self.language = language
        self.path = path
        self.texts = texts
    }
}

/// Keeps the drafts of a site in `Config/translation-drafts.json`.
public struct TranslationDraftStore: Sendable {
    /// The file's name in `Config/`.
    public static let fileName = "translation-drafts.json"

    private let store: CodableFileStore<[TranslationDraft]>

    /// A store for the site with this `Config/`.
    public init(configDirectory: URL) {
        store = .json(fileURL: configDirectory.appendingPathComponent(Self.fileName))
    }

    /// The drafts of the page at `file`, by language.
    public func drafts(ofFile file: String) -> [TranslationDraft] {
        store.loadOrDefault([]).filter { $0.file == file }.sorted { $0.language < $1.language }
    }

    /// Keeps `draft`, in the place of an earlier one of the same page and language.
    public func save(_ draft: TranslationDraft) throws {
        let others = try store.load() ?? []
        try store.save(others.filter { $0.id != draft.id } + [draft])
    }

    /// Takes a draft away. A draft that isn't there is no error.
    public func remove(_ id: TranslationDraft.ID) throws {
        guard let drafts = try store.load(), drafts.contains(where: { $0.id == id }) else { return }
        try store.save(drafts.filter { $0.id != id })
    }
}

/// Makes a draft of a page in another language, and the new page from a draft that a person checked.
///
/// Like ``PageTranslationsEditor`` it works out the changes and writes nothing in the site.
public struct PageTranslator: Sendable {
    public typealias Page = PageTranslationsEditor.Page
    public typealias Change = PageTranslationsEditor.Change

    /// Translates texts of one language, on the main actor because a translation session of the system
    /// belongs to a view. Each link in a text is a mark, and the same words in the translation must
    /// have it.
    public typealias Translate = @MainActor ([AttributedString]) async throws -> [AttributedString]
    /// The scheme of the links around words that stay as they are, such as code.
    public static let keptScheme = "keep"

    /// Why a page can't be made.
    public enum Failure: Error, Equatable {
        /// The page's file is of a kind that isn't read, or it's gone.
        case unreadable
        /// The page has other text now than when its draft was made.
        case pageChanged
        /// A translation is empty or lost a mark.
        case incomplete
        /// The new page's address is another page's.
        case addressTaken
    }

    private let sourceDirectory: URL

    /// A translator for the site whose `Source/` this is.
    public init(sourceDirectory: URL) {
        self.sourceDirectory = sourceDirectory
    }

    // MARK: - The draft

    /// The text of `page`, or `nil` when there is none that can be read.
    public func text(of page: Page) -> PageText? {
        guard let contents = contents(of: page.file) else { return nil }
        let text = PageText(contents: contents, file: page.file)
        return text.passages.isEmpty ? nil : text
    }

    /// The text in `known` for each passage of `text`, or `nil` for a new one. A page can have the same
    /// words two times with two translations, so these are used in their order.
    public static func known(_ known: [TranslationDraft.Text], for text: PageText) -> [TranslationDraft.Text?] {
        var queues = Dictionary(grouping: known, by: \.source).mapValues { $0[...] }
        return text.passages.map { passage in
            guard let queue = queues[passage.text], let next = queue.first else { return nil }
            if queue.count > 1 { queues[passage.text] = queue.dropFirst() }
            return next
        }
    }

    /// Translates the passages of `text`. One that is in `known` keeps its translation from there, so
    /// that a page that changed needs only its new passages.
    ///
    /// - Parameters:
    ///   - text: The page's text.
    ///   - known: Translations that a person can have changed already.
    ///   - translate: The translator.
    /// - Returns: One text for each passage. One that the translator left empty keeps the original words,
    ///   and gets another try the next time.
    @MainActor public static func draft(
        of text: PageText, known: [TranslationDraft.Text] = [], with translate: Translate
    ) async throws -> [TranslationDraft.Text] {
        var results = Self.known(known, for: text).map { $0?.isUntranslated == true ? nil : $0 }
        func isWrong(_ index: Int) -> Bool { results[index] == nil }

        let new = results.indices.filter(isWrong)
        if !new.isEmpty {
            let translations = try await translate(new.map { text.passages[$0].attributed })
            for (index, translation) in zip(new, translations) {
                guard let words = text.passages[index].text(from: translation) else { continue }
                results[index] = .init(source: text.passages[index].text, translation: words)
            }
        }
        let inParts = results.indices.filter { isWrong($0) && !text.passages[$0].spans.isEmpty }
        if !inParts.isEmpty {
            var words = try await translate(inParts.flatMap { text.passages[$0].words }.map { AttributedString($0) })
                .map { String($0.characters) }[...]
            for index in inParts {
                let passage = text.passages[index]
                let own = Array(words.prefix(passage.words.count))
                words = words.dropFirst(own.count)
                guard let translation = passage.text(fromWords: own) else { continue }
                results[index] = .init(source: passage.text, translation: translation, isInParts: true)
            }
        }
        return zip(results, text.passages).map { $0 ?? .init(source: $1.text, translation: $1.text, isUntranslated: true) }
    }

    // MARK: - The new page

    /// Whether `page` is an entry of a collection, such as a post, and not a page with a file of its own
    /// at its address.
    public static func isEntry(_ page: Page) -> Bool { !page.file.hasPrefix(pagesFolder) }

    /// Whether the translation of `page` starts as a draft in the site, as a new post does.
    public func startsAsDraft(_ page: Page) -> Bool {
        guard Self.isEntry(page), let collection = Self.collection(of: page.file) else { return false }
        return ContentTypeRegistry.site(siteDirectory: sourceDirectory).draftSwitchDescriptor(forCollection: collection) != nil
    }

    /// An address for the translation of `page`: `/es/about/`, or `/blog/hello-es/` beside the original
    /// when `page` is an entry, whose address comes from its collection.
    public func suggestedPath(for page: Page, language: String) -> String {
        let folder = ContentScaffold.slugify(language)
        guard Self.isEntry(page) else {
            return ContentScaffold.servedRoute(ContentScaffold.normalizeRoute("/\(folder)\(page.path)"))
        }
        var path = Self.entryPath(page.path, suffix: folder)
        var number = 2
        while isTaken(path, for: page), number < 100 {
            path = Self.entryPath(page.path, suffix: "\(folder)-\(number)")
            number += 1
        }
        return path
    }

    /// Whether the site has a page where the translation of `page` at `path` would be.
    public func isTaken(_ path: String, for page: Page) -> Bool {
        let file = newFile(for: page, at: path)
        let base = (file as NSString).deletingPathExtension
        return ["", "/index"].contains { folder in
            ["astro", "md", "mdx", "markdown", "html", "ts", "js"].contains { exists("\(base)\(folder).\($0)") }
        } || (base.hasSuffix("/index") && exists((base as NSString).deletingLastPathComponent))
    }

    /// The changes that put the translation of `page` in the site and connect the two.
    ///
    /// - Parameters:
    ///   - draft: The translation, which a person checked.
    ///   - page: The page that it translates.
    ///   - language: The language of `page`.
    /// - Returns: The new page, and every change, with the one that makes its file first.
    /// - Throws: ``Failure``, or an error of
    ///   ``PageTranslationsEditor/connect(_:language:to:language:)``.
    public func changes(adding draft: TranslationDraft, of page: Page, in language: String) throws -> (page: Page, changes: [Change]) {
        guard let original = contents(of: page.file) else { throw Failure.unreadable }
        let new = Page(path: draft.path, file: newFile(for: page, at: draft.path))
        guard !isTaken(draft.path, for: page) else { throw Failure.addressTaken }
        let text = MovedPage(from: page, to: new, exists: exists).text(PageText(contents: original, file: page.file))
        guard text.passages.map(\.text) == draft.texts.map(\.source) else { throw Failure.pageChanged }
        guard zip(text.passages, draft.texts).allSatisfy({ $0.accepts($1.translation) }),
              var contents = text.file(draft.texts.map(\.translation)) else { throw Failure.incomplete }

        if Self.isEntry(page) {
            var document = FrontmatterDocument.parse(contents)
            if startsAsDraft(page) { document.set(.bool(true), for: "draft") }
            // The copies of the original on other sites aren't copies of this one.
            document.remove("syndication")
            if case .string(let slug)? = document.value(for: "slug"), !slug.isEmpty {
                document.set(.string(Self.lastPart(of: new.path)), for: "slug")
            }
            contents = document.serialized()
        } else {
            contents = PageTranslationsEditor.changingStatedLanguage(in: contents, file: new.file, to: draft.language)
        }

        let editor = PageTranslationsEditor(sourceDirectory: sourceDirectory).withNewFile(new.file, contents: contents)
        var changes = try editor.connect(page, language: language, to: new, language: draft.language)
        if let index = changes.firstIndex(where: { $0.relativePath == new.file }) { contents = changes.remove(at: index).after }
        changes.insert(Change(relativePath: new.file, before: nil, after: contents), at: 0)
        return (new, changes + [searchSettings(from: page, to: new)].compactMap { $0 })
    }

    /// Hides the translation from search engines when the original is hidden.
    private func searchSettings(from page: Page, to new: Page) -> Change? {
        guard let before = contents(of: RobotsConfigFile.relativePath) else { return nil }
        let config = RobotsConfigStore.read(before)
        var updated = config
        for (entries, directive) in [(config.noindex, RobotsDirective.noindex), (config.disallow, .disallowCrawl)] {
            guard let entry = entries.first(where: { ContentScaffold.servedRoute($0.path) == page.path }) else { continue }
            let source: RobotsConfigSource = entry.source?.kind == "collection"
                ? .collection(entry.source?.collection ?? "", id: Self.lastPart(of: new.path)) : .page(file: new.file)
            updated = RobotsConfigStore.upserting(path: new.path, source: source, directive: directive, into: updated)
        }
        guard updated != config else { return nil }
        return Change(relativePath: RobotsConfigFile.relativePath, before: before, after: RobotsConfigStore.serialized(updated))
    }

    // MARK: - Files

    private static let pagesFolder = "src/pages/"

    private static func collection(of file: String) -> String? {
        let parts = file.split(separator: "/")
        return parts.count > 3 && parts[0] == "src" && parts[1] == "content" ? String(parts[2]) : nil
    }

    private static func lastPart(of path: String) -> String { path.split(separator: "/").last.map(String.init) ?? "" }

    private static func entryPath(_ path: String, suffix: String) -> String {
        "/" + path.split(separator: "/").joined(separator: "/") + "-\(suffix)/"
    }

    /// The file of the translation. An entry stays in its folder, or beside it when it has a folder of
    /// its own.
    private func newFile(for page: Page, at path: String) -> String {
        let fileExtension = (page.file as NSString).pathExtension
        guard Self.isEntry(page) else {
            let route = path.hasSuffix("/") ? String(path.dropLast()) : path
            return ContentScaffold.pageRelativePath(normalizedRoute: route, extension: fileExtension)
        }
        // The address can be another word than the file's name, so only what is new in it goes there.
        let suffix = Self.lastPart(of: path).dropFirst(Self.lastPart(of: page.path).count)
        let base = (page.file as NSString).deletingPathExtension
        guard (base as NSString).lastPathComponent == "index" else { return "\(base)\(suffix).\(fileExtension)" }
        return "\((base as NSString).deletingLastPathComponent)\(suffix)/index.\(fileExtension)"
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent(path).path)
    }

    private func contents(of file: String) -> String? {
        guard PageText.canRead(file: file) || file == RobotsConfigFile.relativePath else { return nil }
        return (try? String(contentsOf: sourceDirectory.appendingPathComponent(file), encoding: .utf8))?
            .replacingOccurrences(of: "\r\n", with: "\n")
    }
}

/// Keeps the files and addresses that a page names relative to itself, when its copy is in another
/// folder: `../layouts/BaseLayout.astro` and a link to `../contact/`.
struct MovedPage {
    let from: PageTranslationsEditor.Page
    let to: PageTranslationsEditor.Page
    let exists: (String) -> Bool

    func text(_ text: PageText) -> PageText {
        let isSameFolder = Self.folder(of: from.file) == Self.folder(of: to.file)
        let isSameAddressFolder = Self.folder(of: from.path) == Self.folder(of: to.path)
        guard !isSameFolder || !isSameAddressFolder else { return text }
        let isCode = from.file.hasSuffix(".astro")
        return text.changingMarkup(head: { isCode ? movedCode($0) : movedFrontmatter($0) }, body: movedMarkup)
    }

    /// An `.astro` file's code, where a relative path in quotes is a file.
    private func movedCode(_ code: String) -> String {
        code.replacing(/(?<before>["'`])(?<path>\.\.?\/[^"'`\s]*)/) { "\($0.output.before)\(moved($0.output.path, isFile: true))" }
    }

    /// Front matter, where a relative path is a value, or an item of one, on its own.
    private func movedFrontmatter(_ text: String) -> String {
        let value = /(?<before>(?m:^)[ \t]*(?:(?:-[ \t]+)+(?:[\w\-]+:[ \t]+)?|[\w\-]+:[ \t]+)["']?|[\[{,][ \t]*(?:[\w\-]+:[ \t]+)?["']?)(?<path>\.\.?\/[^"'\s,\]}]*)(?=["']?[ \t]*(?:[,\]}]|(?:#.*)?(?m:$)))/
        return text.replacing(value) { "\($0.output.before)\(moved($0.output.path, isFile: $0.output.before.hasPrefix("layout:")))" }
    }

    /// The markup of the body: an attribute, a Markdown link or definition, a style's `url()`, or the
    /// name of a file in a script.
    private func movedMarkup(_ markup: String) -> String {
        let reference = /(?<before>(?<file>(?:\bfrom|\bimport|\bimport\(|glob\()[\s\[]*)?["'`]|\]\(<?|\]:[ \t]+<?|url\()(?<path>\.\.?\/[^"'`\s)>]*)/
        return markup.replacing(reference) { "\($0.output.before)\(moved($0.output.path, isFile: $0.output.file != nil))" }
    }

    private func moved(_ path: some StringProtocol, isFile: Bool) -> String {
        let end = path.firstIndex { "?#".contains($0) } ?? path.endIndex
        let file = Self.resolved(String(path[..<end]), in: Self.folder(of: from.file))
        // Code names files, also ones that a pattern stands for. Elsewhere it can be either.
        if isFile || exists(file) { return Self.relative(file, in: Self.folder(of: to.file)) + path[end...] }
        return "/" + Self.resolved(String(path[..<end]), in: from.path) + path[end...]
    }

    private static func folder(of path: String) -> String { (path as NSString).deletingLastPathComponent }

    private static func resolved(_ path: String, in folder: String) -> String {
        var parts = folder.split(separator: "/").map(String.init)
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(String(part)) }
        }
        return parts.joined(separator: "/") + (path.hasSuffix("/") && !parts.isEmpty ? "/" : "")
    }

    private static func relative(_ path: String, in folder: String) -> String {
        let target = path.split(separator: "/", omittingEmptySubsequences: false), base = folder.split(separator: "/")
        let shared = zip(target, base).prefix { $0 == $1 }.count
        let ups = base.count - shared
        return (ups == 0 ? "./" : String(repeating: "../", count: ups)) + target.dropFirst(shared).joined(separator: "/")
    }
}
