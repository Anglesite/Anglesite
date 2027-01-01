import AnglesiteCore
import Foundation
import Observation

/// The steps of the Import Website window (#1615): the address of the old website, the steps for its
/// export file, a question about pages that are switched off, and the import.
@MainActor
@Observable
final class ImportWebsiteModel {
    enum Step: Equatable {
        case address
        case file
        case pages([SwitchedOffPage])
        case importing
    }

    typealias ImportFiles = @MainActor ([URL], SiteActions.PageQuestion) async throws -> SiteStore.Site?

    private(set) var step: Step = .address
    /// What the owner types.
    var address = ""
    private(set) var isLooking = false
    /// Why the address didn't work.
    private(set) var failure: OwnerFacingCopy.Failure?
    /// The old website. `nil` when the owner has the file and gave no address.
    private(set) var website: OldWebsite?
    /// The switched-off pages that the owner wants in the new site. At first there are none: what was
    /// hidden on the old site stays hidden.
    var wantedPages: Set<SwitchedOffPage.ID> = []

    private let find: @Sendable (String) async throws -> OldWebsite
    private let publicPaths: @Sendable (OldWebsite) async -> Set<String>?
    private let importFiles: ImportFiles
    private var answer: CheckedContinuation<Void, any Error>?

    init(
        find: @escaping @Sendable (String) async throws -> OldWebsite = { try await OldWebsite.find($0) },
        publicPaths: @escaping @Sendable (OldWebsite) async -> Set<String>? = { await $0.publicPaths() },
        importFiles: @escaping ImportFiles = { try await SiteActions.importWXR(from: $0, question: $1) }
    ) {
        self.find = find
        self.publicPaths = publicPaths
        self.importFiles = importFiles
    }

    /// Whether the window can close without a loss.
    var canClose: Bool { step != .importing }

    /// Finds out what the website runs on, and goes to its steps.
    func lookUp() async {
        guard !isLooking, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isLooking = true
        failure = nil
        defer { isLooking = false }
        do {
            website = try await find(address)
            step = .file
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
        website = nil
        failure = nil
        step = .file
    }

    func goBack() {
        step = .address
    }

    /// Imports the files that the owner chose.
    /// - Returns: The new site, or `nil` when the owner stopped.
    /// - Throws: What ``SiteActions/importWXR(from:question:)`` throws. The window then shows the steps again.
    func importSite(from files: [URL]) async throws -> SiteStore.Site? {
        guard !files.isEmpty, step == .file else { return nil }
        step = .importing
        do {
            let site = try await importFiles(files) { try await self.askAboutPages(of: $0) }
            step = site == nil ? .file : .address
            return site
        } catch {
            step = .file
            if error is CancellationError { return nil }
            throw error
        }
    }

    /// Only Squarespace puts pages that are switched off in its file with no mark.
    private func askAboutPages(of exports: [(channel: WXRChannel, entries: [WXREntry])]) async throws -> SiteActions.PageChoice {
        // The file decides, and not only the address: the owner can type another one, or none.
        let isFromSquarespace = await Task.detached { SwitchedOffPage.isPossible(in: exports) }.value
        guard isFromSquarespace || website?.host == .squarespace else { return .init() }
        var old = website?.host == .squarespace ? website : nil
        if old == nil, let link = exports.lazy.compactMap(\.channel.link).first { old = try? await find(link) }
        guard let old, let paths = await publicPaths(old), let pages = SwitchedOffPage.find(in: exports, publicPaths: paths) else {
            return .init(isUnknown: true)
        }
        guard !pages.isEmpty else { return .init() }
        wantedPages = []
        step = .pages(pages)
        try await withCheckedThrowingContinuation { answer = $0 }
        step = .importing
        return .init(leavingOut: pages.filter { !wantedPages.contains($0.id) })
    }

    /// The owner's answer about the pages, or `false` to stop the import.
    func answerPages(goOn: Bool) {
        answer?.resume(with: goOn ? .success(()) : .failure(CancellationError()))
        answer = nil
    }
}
