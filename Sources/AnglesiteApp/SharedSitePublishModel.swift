import AnglesiteCore
import AppKit
import Foundation
import Observation

/// Publish, on a site that several people edit: the list of this person's changes, the question what
/// changed, and how it goes. `SharedSitePublisher` does the work.
@MainActor
@Observable
final class SharedSitePublishModel {
    enum Phase: Equatable {
        case ready
        case running(SharedSitePublisher.Step)
        case nothingToSend
        /// Two people changed the same texts. The person chooses, and the publish goes on.
        case questions([SharedSiteQuestion])
        case needsNewerApp
        case failed(OwnerFacingCopy.Failure)
    }

    /// What the safety check found.
    struct Findings {
        let failures: [PreDeployCheck.ScanFailure]
        let warnings: [PreDeployCheck.ScanWarning]
    }

    /// What this person changed and didn't publish yet.
    private(set) var review = SharedSitePublisher.Review([])
    private(set) var phase = Phase.ready
    private(set) var findings: Findings?
    /// What stands chosen for each question.
    var choices: [SharedSiteQuestion.ID: SharedTextMerge.Choice] = [:]
    /// What changed, in the person's words.
    var message = ""
    var sheetPresented = false
    var findingsPresented = false

    var isRunning: Bool { if case .running = phase { true } else { false } }

    @ObservationIgnored private var publisher: SharedSitePublisher?
    @ObservationIgnored private var didChange: @MainActor @Sendable (SharedSiteUpdater.Update) async -> Void = { _ in }
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    /// Starts for the site of the window.
    ///
    /// - Parameters:
    ///   - publisher: Publishes this site.
    ///   - didChange: Shows the files that a teammate's publish changed.
    func start(_ publisher: SharedSitePublisher, didChange: @escaping @MainActor @Sendable (SharedSiteUpdater.Update) async -> Void) {
        stop()
        self.publisher = publisher
        self.didChange = didChange
        refresh(after: .zero)
    }

    /// A publish that runs now still ends as it should.
    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        publisher = nil
        review = SharedSitePublisher.Review([])
        phase = .ready
        findings = nil
        choices = [:]
        message = ""
        sheetPresented = false
        findingsPresented = false
    }

    /// Reads the list again, once the files have been quiet for `delay`.
    func refresh(after delay: Duration = .seconds(2)) {
        guard let publisher else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            if delay > .zero { guard (try? await Task.sleep(for: delay)) != nil else { return } }
            guard let review = try? await publisher.review(), !Task.isCancelled else { return }
            self?.review = review
        }
    }

    /// Shows the sheet with the newest list. The window saved all edits before.
    func open() async {
        guard let publisher, !sheetPresented, !isRunning else { return }
        if let newest = try? await publisher.review() { review = newest }
        guard self.publisher != nil else { return }
        phase = review.isEmpty ? .nothingToSend : .ready
        findings = nil
        sheetPresented = true
    }

    func publish() {
        guard let publisher, !isRunning else { return }
        phase = .running(.gettingChanges)
        let written = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = written.isEmpty ? defaultMessage : written
        let author = SharedCopyAuthor(name: NSFullUserName(), email: "")
        let lease = SuddenTerminationController.shared.acquire()
        Task { [didChange] in
            defer { lease.release() }
            let result: Result<SharedSitePublisher.Outcome, any Error>
            do {
                result = .success(try await publisher.publish(message: text, fallbackAuthor: author, onUpdate: didChange) { [weak self] step in
                    await self?.show(step)
                })
            } catch {
                result = .failure(error)
            }
            finish(result)
        }
    }

    private func show(_ step: SharedSitePublisher.Step) { if isRunning { phase = .running(step) } }

    private func finish(_ result: Result<SharedSitePublisher.Outcome, any Error>) {
        // The window shows another site now.
        guard publisher != nil else { return }
        refresh(after: .zero)
        switch result {
        case .success(.sent):
            phase = .ready
            message = ""
            sheetPresented = false
            NSAccessibility.post(
                element: NSApp as Any, notification: .announcementRequested,
                userInfo: [
                    .announcement: String(localized: "Your changes are published"),
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ])
        case .success(.nothingToSend): phase = .nothingToSend
        case .success(.questions):
            phase = .running(.gettingChanges)
            Task { await ask() }
        case .success(.needsNewerApp): phase = .needsNewerApp
        case .success(.blocked(let failures, let warnings)):
            findings = Findings(failures: failures, warnings: warnings)
            phase = .ready
            sheetPresented = false
        case .success(.notChecked(let reason)):
            phase = .failed(.init(
                summary: String(localized: "Anglesite's safety check couldn't run, so nothing was published. Your changes are saved. When the preview shows, try again."),
                detail: reason))
        case .failure(let error):
            let reason = (error as? SharedCopyFailure)?.reason ?? OwnerPhrasing.technicalDetail(for: error)
            Task { await LogCenter.shared.append(source: "team", level: .error, text: "couldn't publish: \(reason)") }
            phase = .failed(.init(
                summary: String(localized: "Anglesite couldn't publish your changes. They are saved on this Mac. Check your internet connection, then try again."),
                detail: reason))
        }
    }

    // MARK: The same text

    /// Shows both texts of each question.
    private func ask() async {
        guard let publisher else { return }
        do {
            let questions = try await publisher.questions()
            guard self.publisher != nil else { return }
            // What the person chose before stays chosen, when a question comes again.
            choices = Dictionary(uniqueKeysWithValues: questions.map { ($0.id, choices[$0.id] ?? $0.suggestion) })
            // An edit can have settled it meanwhile.
            phase = questions.isEmpty ? .ready : .questions(questions)
        } catch {
            finish(.failure(error))
        }
    }

    /// Puts the chosen texts into the site.
    ///
    /// - Parameter edits: Whether the person wants to change the text now. The publish then waits.
    /// - Returns: Whether the texts are in the site. When a text changed meanwhile, the question comes again.
    @discardableResult
    func useChoices(edits: Bool = false) async -> Bool {
        guard let publisher, case .questions(let questions) = phase else { return false }
        phase = .running(.gettingChanges)
        do {
            guard let update = try await publisher.answer(questions.map { ($0, choices[$0.id] ?? $0.suggestion) }) else {
                await ask()
                return false
            }
            guard self.publisher != nil else { return false }
            await didChange(update)
            refresh(after: .zero)
            phase = .ready
            choices = [:]
            if edits { sheetPresented = false } else { publish() }
            return true
        } catch {
            finish(.failure(error))
            return false
        }
    }

    /// The sheet closed. What the safety check found has a sheet of its own.
    func sheetDidClose() { findingsPresented = findings != nil }

    /// For the history, when the person writes nothing.
    private var defaultMessage: String {
        for case .page(let name, _) in review.items { return String(localized: "Changed “\(name)”") }
        return String(localized: "Changed the site")
    }
}
