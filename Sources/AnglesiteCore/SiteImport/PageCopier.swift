import Foundation

/// Copies the pages of an old website into a folder on this Mac, one after the other (#1615). The folder has
/// a file for each page and the list of the pages, so that the copy can stop at any page and go on later.
///
/// Nothing here makes a new site: ``copiedSite()`` gives the content for that.
public actor PageCopier {
    /// The most bytes of the pictures of a website, and of its other files.
    public static let maximumBytesOfFiles = 1024 * 1024 * 1024

    private let website: OldWebsite
    private let directory: URL
    private let finder: PageFinder

    /// - Parameters:
    ///   - website: The old website.
    ///   - directory: The folder for the copy. A copy of the same website in it goes on.
    /// - Throws: ``PageFinder/Refusal`` for a host that doesn't let a program read its websites.
    public init(website: OldWebsite, directory: URL) throws {
        try self.init(website: website, directory: directory, transport: nil, sleep: nil, now: nil)
    }

    init(website: OldWebsite, directory: URL, transport: OldWebsite.Transport?, sleep: PageFinder.Sleep?, now: PageFinder.Clock? = nil) throws {
        self.website = website
        self.directory = directory
        finder = try PageFinder(website: website, resuming: Self.savedProgress(in: directory), transport: transport, sleep: sleep, now: now)
    }

    /// The pages that are copied, that wait, and that are left out.
    public var list: PageList { get async { await finder.list } }

    /// See ``PageFinder/allowMore()``.
    public func allowMore() async { await finder.allowMore() }

    /// Copies pages until all of them are here or something stops the copy. Call it again to go on. Cancel the
    /// task for a pause.
    ///
    /// - Parameters:
    ///   - reader: Opens the pages.
    ///   - onProgress: Gets the list after each page.
    /// - Throws: An error of the disk. The copy then stops, because a page that isn't saved would be lost.
    public func run(reader: some PageReading, onProgress: @escaping @Sendable (PageList) async -> Void = { _ in }) async throws -> PageFinder.Stop {
        let failure = Failure()
        try FileManager.default.createDirectory(at: pagesDirectory, withIntermediateDirectories: true)
        let home = await finder.list
        let work = Task { [finder] in
            await finder.run(visit: { page in
                var capture = try await reader.read(page)
                if capture.isLocked { throw PageFinder.VisitError.left(.locked) }
                let address = URL(webAddress: capture.address) ?? page
                let links = capture.links
                capture.links = []
                if let key = home.key(of: address) {
                    do {
                        try JSONEncoder().encode(capture).write(to: self.file(for: key), options: .atomic)
                    } catch {
                        await failure.set(error)
                        withUnsafeCurrentTask { $0?.cancel() }
                        throw error
                    }
                }
                return PageFinder.Visit(address: address, links: links)
            }, onProgress: { list in
                await self.save()
                await onProgress(list)
            })
        }
        let stop = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        // Also after a page that gave nothing, and after a question.
        await save()
        if let error = await failure.error { throw error }
        return stop
    }

    private actor Failure {
        private(set) var error: (any Error)?
        func set(_ error: any Error) { self.error = error }
    }

    /// The content of the pages that are copied so far.
    public func copiedSite() async -> CopiedSite {
        let progress = await finder.progress
        let list = progress.list
        let pages = list.pages.prefix(list.openedCount).compactMap { address -> PageCapture? in
            guard let key = URL(string: address).flatMap(list.key(of:)), let data = try? Data(contentsOf: file(for: key)) else { return nil }
            return try? JSONDecoder().decode(PageCapture.self, from: data)
        }
        return CopiedSite(url: website.url, pages: pages, feeds: progress.feeds)
    }

    private func save() async {
        // Without the list, the next run opens the pages again, and nothing is lost.
        try? Self.progress(in: directory).save(await finder.progress)
    }

    private nonisolated var pagesDirectory: URL { Self.pagesDirectory(in: directory) }
    private nonisolated func file(for key: String) -> URL { Self.file(for: key, in: directory) }

    private static func pagesDirectory(in directory: URL) -> URL { directory.appendingPathComponent("pages", isDirectory: true) }

    private static func file(for key: String, in directory: URL) -> URL {
        pagesDirectory(in: directory).appendingPathComponent(ImportSnapshot.htmlKey(key) + ".json")
    }

    /// The list of the pages in the folder of a copy.
    static func savedList(in directory: URL) -> PageList? { savedProgress(in: directory)?.list }

    /// What another copier saved. A copier that ends after somebody deleted its folder saves its list once more,
    /// and the pages of that list aren't here any more.
    private static func savedProgress(in directory: URL) -> PageFinder.Progress? {
        guard let saved = try? progress(in: directory).load() else { return nil }
        guard saved.list.openedCount > 0 else { return saved }
        let first = saved.list.pages.first.flatMap(URL.init(string:)).flatMap(saved.list.key(of:))
        return first.map { FileManager.default.fileExists(atPath: file(for: $0, in: directory).path) } == true ? saved : nil
    }

    static func listFile(in directory: URL) -> URL { directory.appendingPathComponent("progress.json") }

    private static func progress(in directory: URL) -> CodableFileStore<PageFinder.Progress> {
        .json(fileURL: listFile(in: directory))
    }
}
