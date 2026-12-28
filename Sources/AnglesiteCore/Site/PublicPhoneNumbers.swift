import Foundation
import Synchronization

/// The phone numbers that the owner put on the site on purpose.
///
/// The publish check stops a site for each phone number that isn't the business's own
/// (``BusinessDetails/telephone``) or in this list. A number that the owner types or pastes in one
/// of Anglesite's editors goes in the list by itself. A number that arrives another way doesn't: an
/// import, a sync, or the assistant can bring in someone's number without the owner seeing it. For
/// those, the publish check's message has a button that adds the number (``candidates(excerpt:)``).
///
/// The list is the folder `Source/public-phone-numbers/`, with one file for each number, named with
/// its ten digits. It is saved with the site and never published. The template's
/// `scripts/pre-deploy-check.ts` reads it. One file for each number, so that two Macs that each add
/// one never change the same file: the sync merges both, with no question for the owner.
public struct PublicPhoneNumbers: Sendable {
    /// The list's path in the site's `Source/`.
    public static let relativePath = "public-phone-numbers"

    /// A phone number found in the site's files.
    public struct Candidate: Sendable, Equatable, Identifiable {
        public var id: String { digits }
        /// The number's ten digits.
        public let digits: String
        /// The number as the file has it.
        public let written: String
        /// The first file that has it, relative to `Source/`.
        public let file: String
    }

    private let sourceDirectory: URL
    /// One change of a list at a time: two editors can save in the same moment.
    private static let changes = Mutex(())
    /// The numbers that Writing Help put in a text by itself, by site. They aren't the owner's until
    /// the owner allows them.
    private static let suggested = Mutex<[String: Set<String>]>([:])

    /// - Parameter sourceDirectory: The site's `Source/` directory.
    public init(sourceDirectory: URL) {
        self.sourceDirectory = sourceDirectory
    }

    private var folder: URL { sourceDirectory.appendingPathComponent(Self.relativePath, isDirectory: true) }

    /// What each file says, for someone who finds it in the site's folder.
    private static let fileText = "The owner of this site allows everyone to see this phone number. Delete this file to stop that.\n"

    /// The ten-digit numbers in the list; none when the site has no list yet.
    public func load() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return Set(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter(Self.isTenDigits))
    }

    private static func isTenDigits(_ text: String) -> Bool {
        text.utf8.count == 10 && text.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
    }

    /// Adds numbers to the list.
    ///
    /// - Returns: The new files, relative to `Source/`. None for numbers that are in the list.
    /// - Throws: The read or write error.
    @discardableResult
    public func add(_ digits: Set<String>) throws -> [String] {
        try Self.changes.withLock { _ in
            let new = digits.filter(Self.isTenDigits).subtracting(try load()).sorted()
            guard !new.isEmpty else { return [] }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for number in new {
                try Data(Self.fileText.utf8).write(to: folder.appendingPathComponent(number), options: .atomic)
            }
            return new.map { "\(Self.relativePath)/\($0)" }
        }
    }

    // MARK: - What the owner types

    /// Adds the numbers that an owner's edit brought in, and commits the list.
    ///
    /// Only numbers that were nowhere in the file before the edit count. So an edit somewhere else on
    /// an imported page doesn't allow the numbers that the import left there.
    ///
    /// - Parameters:
    ///   - text: What the owner typed, or the whole file after the edit.
    ///   - before: The whole file before the edit.
    ///   - commit: Injectable for tests.
    /// - Returns: The commit. Publish builds only committed work, so an edit that publishes by itself
    ///   waits for this first.
    @discardableResult
    public func recordTyped(
        _ text: String, before: String, commit: SettingsCommitter.Commit? = nil
    ) -> Task<Void, Never> {
        let suggested = Self.suggested.withLock { $0[Self.key(sourceDirectory)] ?? [] }
        let typed = Self.typedNumbers(in: text, before: before).subtracting(suggested)
        guard !typed.isEmpty else { return Task {} }
        let files: [String]
        do {
            files = try add(typed)
        } catch {
            let reason = "\(error)"
            return Task {
                await LogCenter.shared.append(
                    source: "phone-numbers", stream: .stderr,
                    text: "Couldn't add a typed phone number to \(Self.relativePath): \(reason)")
            }
        }
        return SettingsCommitter.commitChanged(files, in: sourceDirectory, message: Self.commitMessage, commit: commit)
    }

    /// ``recordTyped(_:before:commit:)`` for an edit in the block or component editor. A pasted block
    /// doesn't count: the owner only moves or copies what is in it, which can come from an import.
    ///
    /// - Parameters:
    ///   - edit: The edit, before it is applied.
    ///   - block: The content of a new block, which the edit itself doesn't carry.
    ///   - commit: Commits the list. Tests replace it.
    public func recordTyped(
        in edit: EditMessage, block: BlockNodeContent? = nil, commit: SettingsCommitter.Commit? = nil
    ) async {
        var strings = Self.strings(in: edit.component) + Self.strings(in: edit.value)
        if let block {
            strings += (block.richText ?? []).compactMap(\.text)
            strings += block.props.values.compactMap(WYSIWYGOpTranslator.stringValue)
        }
        let text = strings.joined(separator: "\n")
        // Most edits have no number, so don't read the file for them.
        guard !Self.numbers(in: text).isEmpty else { return }
        let file = sourceDirectory.appendingPathComponent(edit.path)
        // Without the old text there is no telling which numbers are new.
        guard let before = try? String(contentsOf: file, encoding: .utf8) else { return }
        await recordTyped(text, before: before, commit: commit).value
    }

    /// Notes the numbers that Writing Help added to a text, so that ``recordTyped(_:before:commit:)``
    /// doesn't take them for the owner's.
    public func noteSuggestion(_ suggestion: String, for original: String) {
        let added = Self.typedNumbers(in: suggestion, before: original)
        guard !added.isEmpty else { return }
        Self.suggested.withLock { $0[Self.key(sourceDirectory), default: []].formUnion(added) }
    }

    /// Adds a number that the owner allowed in the publish check's message, and commits the list.
    ///
    /// - Returns: Whether the number is in the list now.
    public func allow(_ digits: String, commit: SettingsCommitter.Commit? = nil) async throws -> Bool {
        _ = Self.suggested.withLock { $0[Self.key(sourceDirectory)]?.remove(digits) }
        await SettingsCommitter.commitChanged(
            try add([digits]), in: sourceDirectory, message: Self.commitMessage, commit: commit).value
        return try load().contains(digits)
    }

    /// Doesn't name the number: the site's history shows this text.
    static let commitMessage = "anglesite: let a phone number be published"

    private static func key(_ sourceDirectory: URL) -> String { sourceDirectory.standardizedFileURL.path }

    // MARK: - Finding numbers

    /// The numbers in `text` that `before` doesn't have in any spelling.
    static func typedNumbers(in text: String, before: String) -> Set<String> {
        let found = Set(numbers(in: text).map(\.digits))
        guard !found.isEmpty else { return [] }
        let old = lettersAndDigits(of: before)
        return found.filter { !old.contains($0) }
    }

    /// Every number in `text` that has the shape of a phone number, such as `(209) 555-0142`,
    /// `209.555.0142` and `+1 209 555 0142`. Wider than the publish check's own pattern, because a
    /// page can write a number one way and link to it in another.
    static func numbers(in text: String) -> [(digits: String, written: String)] {
        let whole = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: whole).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let written = String(text[range])
            return (String(written.filter(\.isASCII).filter(\.isNumber).suffix(10)), written)
        }
    }

    private static let pattern: NSRegularExpression = {
        let gap = #"(?:[ \t\u00A0.\u2010-\u2015-]|&nbsp;)?"#
        // The pattern is fixed and tested, so a failure here is a programming error.
        // swiftlint:disable:next force_try
        return try! NSRegularExpression(pattern: #"(?<!\d)(?<![02-9]\.)(?:1"# + gap + #")?\(?\d{3}\)?"# + gap + #"\d{3}"# + gap + #"\d{4}(?!\d)"#)
    }()

    /// `text` without tags, entities, spaces and punctuation, so that a number has one spelling.
    private static func lettersAndDigits(of text: String) -> String {
        let bare = text.replacingOccurrences(of: "<[^>]*>|&#?[a-zA-Z0-9]+;", with: "", options: .regularExpression)
        // A number in an attribute, such as a `tel:` link, is in a tag.
        return String((bare + "|" + text).filter { $0.isLetter || $0.isNumber || $0 == "|" })
    }

    /// Every text in a wire payload. The keys that hold ids, hashes and paths have nothing the owner
    /// typed.
    private static func strings(in value: JSONValue?) -> [String] {
        switch value {
        case .string(let text): return [text]
        case .array(let values): return values.flatMap { strings(in: $0) }
        // A whole block in its source form: a paste (`ComponentStructureEditBuilder`).
        case .object(let fields) where fields["kind"] == .string("raw"): return []
        case .object(let fields):
            let skipped: Set<String> = ["path", "baseVersion", "nodeId", "nodeIds", "parentId", "newParentId", "textNodeId"]
            return fields.filter { !skipped.contains($0.key) }.sorted { $0.key < $1.key }.flatMap { strings(in: $0.value) }
        default: return []
        }
    }

    // MARK: - A number that stopped a publish

    private static let searchedExtensions: Set<String> = [
        "astro", "css", "csv", "html", "js", "json", "jsx", "md", "mdoc", "mdx", "mjs", "svg", "toml", "ts", "tsx", "txt",
        "vtt", "xml", "yaml", "yml",
    ]
    /// Folders with nothing the owner wrote, or whose pages the check passes (`old-posts`).
    private static let skippedFolders: Set<String> = ["node_modules", "old-posts"]
    private static let skippedTopFolders: Set<String> = ["dist", "docs", "integrations", "packs", relativePath, "reports", "scripts"]
    private static let skippedFiles: Set<String> = ["package-lock.json", "package.json"]
    private static let largestFile = 4_000_000

    /// The numbers in the site's files that the publish check may have found, the best match first.
    ///
    /// The check never gives the app the number itself, only an excerpt such as `•••-•••-••42`. So
    /// this searches the files on the Mac for numbers with the same last two digits, and the owner
    /// sees the whole number before allowing it.
    ///
    /// - Parameter excerpt: The check's excerpt; `nil`, or one with no digits, matches every number.
    public func candidates(excerpt: String?) -> [Candidate] {
        let ending = (excerpt ?? "").filter(\.isNumber)
        var allowed = (try? load()) ?? []
        if let telephone = try? BusinessDetailsStore(sourceDirectory: sourceDirectory).load().telephone {
            allowed.formUnion(Self.numbers(in: telephone).map(\.digits))
        }
        var found: [String: Candidate] = [:]
        for (path, file) in searchedFiles() {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for (digits, written) in Self.numbers(in: text)
            where digits.hasSuffix(ending) && !allowed.contains(digits) && found[digits] == nil {
                found[digits] = Candidate(digits: digits, written: written, file: path)
            }
        }
        func rank(_ candidate: Candidate) -> Int {
            // Content before code: a number in a page is likelier than a constant in a script.
            let isContent = ["astro", "html", "md", "mdoc", "mdx"].contains((candidate.file as NSString).pathExtension)
            return (Self.masked(candidate.written) == excerpt ? 0 : 2) + (isContent ? 0 : 1)
        }
        return found.values.sorted { (rank($0), $0.file, $0.digits) < (rank($1), $1.file, $1.digits) }
    }

    private func searchedFiles() -> [(path: String, file: URL)] {
        let root = sourceDirectory.standardizedFileURL
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return [] }
        var files: [(path: String, file: URL)] = []
        let depth = root.pathComponents.count
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: keys) else { continue }
            if values.isDirectory == true {
                let name = file.lastPathComponent
                if Self.skippedFolders.contains(name) || (walker.level == 1 && Self.skippedTopFolders.contains(name)) {
                    walker.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true, (values.fileSize ?? 0) <= Self.largestFile,
                  Self.searchedExtensions.contains(file.pathExtension.lowercased()),
                  !Self.skippedFiles.contains(file.lastPathComponent) else { continue }
            files.append((file.standardizedFileURL.pathComponents.dropFirst(depth).joined(separator: "/"), file))
        }
        return files.sorted { $0.path < $1.path }
    }

    /// The same mask as `maskDigits` in the template's `scripts/gate-checks.ts`.
    private static func masked(_ written: String) -> String {
        var left = written.filter(\.isNumber).count
        return String(written.map { character in
            guard character.isNumber else { return character }
            left -= 1
            return left < 2 ? character : "•"
        })
    }
}
