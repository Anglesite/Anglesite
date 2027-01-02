import AnglesiteCore
import Foundation
import Observation

/// The steps of the Import Website window (#1615): the address of the old website, then the steps for its
/// export file or a copy of its pages, a question about pages that are switched off, what comes and what stays
/// behind, a look, and the import. No site is made before the last step.
@MainActor
@Observable
final class ImportWebsiteModel {
    enum Step: Equatable {
        case address
        case file
        /// Anglesite can copy the website from its address, when the owner says that it is theirs.
        case copy
        case copying
        /// The copy has to wait for the owner, or all of it is here.
        case stopped(PageFinder.Stop)
        case pages([SwitchedOffPage])
        case summary
        case look
        /// The app reads the files or the copied pages. Nothing is made yet.
        case reading
        case importing
    }

    /// A copy of a website, page by page, and what opens the pages.
    struct PageCopy {
        let copier: PageCopier
        let reader: any PageReading
    }

    typealias ImportCopy = @MainActor (PageCopier, OldWebsite, @escaping SiteActions.ReviewQuestion) async throws -> SiteStore.Site?
    typealias ImportFiles = @MainActor ([URL], SiteActions.PageQuestion, @escaping SiteActions.ReviewQuestion) async throws -> SiteStore.Site?

    private(set) var step: Step = .address
    /// What the owner types.
    var address = ""
    var isLooking: Bool { search != nil }
    /// Why the address or the copy didn't work.
    private(set) var failure: OwnerFacingCopy.Failure?
    /// The old website. `nil` when the owner has the file and gave no address.
    private(set) var website: OldWebsite?
    /// The switched-off pages that the owner wants in the new site. At first there are none: what was
    /// hidden on the old site stays hidden.
    var wantedPages: Set<SwitchedOffPage.ID> = []

    /// Whether the owner said that the website is theirs, which the copy needs to start. A proof comes before the
    /// first publish (``WebsiteProofModel``).
    var isOwner = false
    /// The pages of an earlier copy, which goes on from there.
    private(set) var savedPageCount = 0
    private(set) var copiedCount = 0
    /// All the pages that the copy knows of. There can be more on the pages that it didn't open yet.
    private(set) var foundCount = 0
    /// The owner asked for a pause, and the copy still ends its last page.
    private(set) var isPausing = false
    /// When the old website wants to answer again.
    private(set) var waitsUntil: Date?

    /// What the import is about to do, from the summary on.
    private(set) var review: SiteActions.ImportReview?
    private(set) var themeSearch = ThemeSearch()
    var themeChoice: ThemeChoice?

    private let find: @Sendable (String) async throws -> OldWebsite
    private let publicPaths: @Sendable (OldWebsite) async -> Set<String>?
    private let importFiles: ImportFiles
    private let makeCopy: @MainActor (OldWebsite) throws -> PageCopy
    private let importCopy: ImportCopy
    private let copies: WebsiteCopyStore
    private let now: @MainActor () -> Date
    private let makeThemeSearch: @MainActor (SiteActions.ImportReview) -> ThemeSearch
    /// What the window shows again when an import ends without a site.
    private var importStart: Step = .file
    /// The import that runs now. One that the owner stopped can end later, and has no effect.
    private var run: Task<SiteStore.Site?, any Error>?
    private var pageCopy: PageCopy?
    /// The copy that runs now. One that ends after its window closed has no effect.
    private var copyRun: Task<PageFinder.Stop, any Error>?
    /// The copy whose window closed. It can still save the page that it has open.
    private var lastRun: Task<PageFinder.Stop, any Error>?
    /// The next copy first deletes the pages that are here.
    private var startsAgain = false
    private var answer: CheckedContinuation<Void, any Error>?
    /// The search for the host that runs now. The result of an earlier one has no effect.
    private var search: Task<OldWebsite, any Error>?

    init(
        find: (@Sendable (String) async throws -> OldWebsite)? = nil,
        publicPaths: (@Sendable (OldWebsite) async -> Set<String>?)? = nil,
        importFiles: ImportFiles? = nil,
        makeThemeSearch: (@MainActor (SiteActions.ImportReview) -> ThemeSearch)? = nil,
        makeCopy: (@MainActor (OldWebsite) throws -> PageCopy)? = nil,
        importCopy: ImportCopy? = nil,
        copies: WebsiteCopyStore = .inApplicationSupport,
        now: (@MainActor () -> Date)? = nil
    ) {
        self.find = find ?? { try await OldWebsite.find($0) }
        self.publicPaths = publicPaths ?? { await $0.publicPaths() }
        self.importFiles = importFiles ?? { try await SiteActions.importWXR(from: $0, question: $1, review: $2) }
        self.copies = copies
        self.makeCopy = makeCopy ?? { try SiteActions.startCopy(of: $0, in: copies) }
        self.importCopy = importCopy ?? { try await SiteActions.importCopy($0, of: $1, review: $2) }
        self.now = now ?? { Date() }
        self.makeThemeSearch = makeThemeSearch ?? { SiteActions.themeSearch(catalog: $0.catalog, templateURL: $0.templateURL) }
    }

    /// Whether the window can close without a loss.
    var canClose: Bool { step != .importing }

    /// Finds out what the website runs on, and goes to its steps.
    func lookUp() async {
        guard !isLooking, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        failure = nil
        let search = Task { [find, address] in try await find(address) }
        self.search = search
        let result = await search.result
        // The owner can go on with a file, or close the window, before the website answers.
        guard self.search == search else { return }
        self.search = nil
        do {
            let website = try result.get()
            use(website)
            // The file has more than the pages show, so a host that makes one comes with its steps first.
            if website.host.allowsAutomaticCopy, !website.host.hasExportFile { showCopy() } else { step = .file }
        } catch OldWebsite.Problem.notAnAddress {
            failure = OwnerFacingCopy.failure(
                String(localized: "That isn't the address of a website."), next: String(localized: "Type an address such as example.com."))
        } catch {
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't open that website."),
                next: String(localized: "Check the address and your internet connection, then try again."), error: error)
        }
    }

    /// Goes to the steps without an address.
    func haveFile() {
        stopLooking()
        use(nil)
        step = .file
    }

    func goBack() {
        failure = nil
        switch (step, website?.host) {
        case (.file, let host?) where host.allowsAutomaticCopy && !host.hasExportFile: showCopy()
        case (.copy, let host?) where host.hasExportFile: step = .file
        // From a stop too: another website must be possible.
        default: step = .address
        }
    }

    private func use(_ website: OldWebsite?) {
        // The home page can change between two looks.
        if website?.url != self.website?.url {
            pageCopy = nil
            isOwner = false
            waitsUntil = nil
        }
        self.website = website
        failure = nil
    }

    /// Stops everything when the window closes. It can't close while the new site is made (``canClose``).
    func close() {
        stopLooking()
        if let copyRun {
            self.copyRun = nil
            // The copier still ends its last page, and the next copy gets one of its own.
            pageCopy = nil
            lastRun = copyRun
            copyRun.cancel()
            showCopy()
        }
        guard let run, canClose else { return }
        self.run = nil
        run.cancel()
        answer(goOn: false)
        review = nil
        step = importStart
    }

    private func stopLooking() {
        search?.cancel()
        search = nil
    }

    /// Imports the files that the owner chose.
    /// - Returns: The new site, or `nil` when the owner stopped.
    /// - Throws: What ``SiteActions/importWXR(from:question:review:)`` throws. The window then shows the steps again.
    func importSite(from files: [URL]) async throws -> SiteStore.Site? {
        guard !files.isEmpty, step == .file else { return nil }
        return try await runImport(from: .file) {
            try await self.importFiles(files, { try await self.askAboutPages(of: $0) }, { try await self.show($0) })
        }
    }

    /// Runs an import. When it ends without a site, the window shows `start` again.
    private func runImport(from start: Step, _ work: @escaping @MainActor () async throws -> SiteStore.Site?) async throws -> SiteStore.Site? {
        step = .reading
        importStart = start
        let run = Task { try await work() }
        self.run = run
        let result = await run.result
        // The window closed, so a file that can't be read isn't a problem any more.
        guard self.run == run else { return nil }
        self.run = nil
        review = nil
        do {
            let site = try result.get()
            step = site == nil ? start : .address
            return site
        } catch {
            step = start
            if error is CancellationError { return nil }
            throw error
        }
    }

    // MARK: The copy

    /// Goes from the steps for the file to the copy, for an owner who can't get the file.
    func copyInstead() {
        if step == .file, website?.host.allowsAutomaticCopy == true { showCopy() }
    }

    /// Goes from the copy to the file. The copied pages stay on this Mac for a while.
    func useFile() {
        failure = nil
        step = .file
    }

    private func showCopy() {
        guard let website else { return }
        failure = nil
        startsAgain = false
        savedPageCount = copies.savedPageCount(of: website)
        // The time that the website asked for is still the one to wait for.
        step = canGoOn || pageCopy == nil ? .copy : .stopped(.askedToWait(waitsUntil?.timeIntervalSince(now()) ?? 0))
    }

    /// Makes the next copy start with the first page, for a website that changed.
    func startAgain() {
        guard step == .copy else { return }
        (startsAgain, savedPageCount) = (true, 0)
    }

    /// Whether the copy can go on. The old website can ask for a pause.
    var canGoOn: Bool { waitsUntil.map { $0 <= now() } ?? true }

    /// Copies the website, or goes on with the copy. With all pages here, it goes on to the summary.
    /// - Returns: The new site, or `nil` when there is none yet.
    /// - Throws: As ``importSite(from:)``.
    func copyPages() async throws -> SiteStore.Site? {
        guard let website, copyRun == nil else { return nil }
        var wantsMore = false
        switch step {
        case .copy where isOwner: break
        case .stopped(let stop) where stop != .finished && canGoOn: wantsMore = stop == .question
        default: return nil
        }
        failure = nil
        (copiedCount, foundCount, isPausing) = (0, 0, false)
        step = .copying
        waitsUntil = nil
        // A large website takes hours, and the Mac must not sleep in the meantime.
        let activity = ActivityAssertion.begin(reason: "Copying a website")
        let run = Task { [weak self, lastRun] in
            _ = await lastRun?.result
            guard !Task.isCancelled, let copy = try self?.startedCopy(of: website) else { return PageFinder.Stop.paused }
            if wantsMore { await copy.copier.allowMore() }
            await self?.show(copy.copier.list)
            return try await copy.copier.run(reader: copy.reader) { [weak self] in await self?.show($0) }
        }
        copyRun = run
        let result = await run.result
        activity.release()
        guard copyRun == run else { return nil }
        copyRun = nil
        switch result {
        case .success(let stop):
            if case .askedToWait(let seconds) = stop { waitsUntil = now().addingTimeInterval(seconds) }
            step = .stopped(stop)
            return stop == .finished ? try await usePages() : nil
        case .failure(let error as CantStart):
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite can't copy your website because part of the app is missing."),
                next: String(localized: "Reinstall Anglesite, then try again."), error: error.reason)
            step = .copy
            return nil
        case .failure(let error):
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save the pages of your website."),
                next: String(localized: "Check that your Mac has free space, then try again."), error: error)
            step = .stopped(.paused)
            return nil
        }
    }

    private struct CantStart: Error {
        let reason: any Error
    }

    private func startedCopy(of website: OldWebsite) throws -> PageCopy {
        if startsAgain {
            pageCopy = nil
            copies.remove(website)
            startsAgain = false
        }
        do {
            let copy = try pageCopy ?? makeCopy(website)
            pageCopy = copy
            return copy
        } catch {
            throw CantStart(reason: error)
        }
    }

    func pause() {
        guard step == .copying else { return }
        isPausing = true
        copyRun?.cancel()
    }

    private func show(_ list: PageList) {
        guard step == .copying else { return }
        (copiedCount, foundCount) = (list.openedCount, list.pages.count)
    }

    /// Makes a site from the pages that are copied. The summary names the others.
    /// - Returns: The new site, or `nil` when the owner stopped.
    /// - Throws: As ``importSite(from:)``.
    ///
    /// The pages stay on this Mac for a while, because some pictures can fail and the owner can want to try again.
    func usePages() async throws -> SiteStore.Site? {
        guard let website, let copier = pageCopy?.copier, case .stopped = step else { return nil }
        failure = nil
        return try await runImport(from: step) { try await self.importCopy(copier, website, { try await self.show($0) }) }
    }

    /// Only Squarespace puts pages that are switched off in its file with no mark.
    private func askAboutPages(of exports: [(channel: WXRChannel, entries: [WXREntry])]) async throws -> SiteActions.PageChoice {
        // The file decides, and not the address: the owner can type another one, or none.
        let link = exports.lazy.compactMap(\.channel.link).first
        let typed = website.flatMap { site in link.map(site.contains) == true ? site : nil }
        let isFromSquarespace = await Task.detached { SwitchedOffPage.isPossible(in: exports) }.value
        guard isFromSquarespace || typed?.host == .squarespace else { return .init() }
        var old = typed
        if old == nil, let link { old = try? await find(link) }
        // The address can have a new website by now, and its site map says nothing about the file.
        guard let old, old.host == .squarespace, let paths = await publicPaths(old),
              let pages = await Task.detached(operation: {
                  SwitchedOffPage.find(in: exports, publicPaths: paths, homePage: old.homePage)
              }).value
        else { return .init(isUnknown: true) }
        guard !pages.isEmpty else { return .init() }
        try Task.checkCancellation()
        wantedPages = []
        try await waitForAnswer(at: .pages(pages))
        step = .reading
        return .init(leavingOut: pages.filter { !wantedPages.contains($0.id) })
    }

    /// Shows what comes and what stays behind, and then the looks for the new site.
    private func show(_ review: SiteActions.ImportReview) async throws -> ThemeChoice {
        try Task.checkCancellation()
        self.review = review
        themeSearch = makeThemeSearch(review)
        let first = ThemeChoice(id: review.themeID)
        themeChoice = first
        try await waitForAnswer(at: .summary)
        step = .importing
        return themeChoice ?? first
    }

    private func waitForAnswer(at step: Step) async throws {
        try Task.checkCancellation()
        self.step = step
        try await withCheckedThrowingContinuation { answer = $0 }
    }

    func showLooks() {
        if step == .summary { step = .look }
    }

    func showSummary() {
        if step == .look { step = .summary }
    }

    /// The owner goes on from the question about the pages or from the looks, or stops the import.
    func answer(goOn: Bool) {
        answer?.resume(with: goOn ? .success(()) : .failure(CancellationError()))
        answer = nil
    }
}
