import Foundation
import Observation

/// Publish, on a site that several people edit: the list of this person's changes, the question what
/// changed, and how it goes. ``SharedSitePublisher`` does the work. The windows of all apps use it, and
/// each app has its own words.
@MainActor
@Observable
public final class SharedSitePublishModel {
    /// Where the publish is.
    public enum Phase: Equatable {
        case ready
        case running(SharedSitePublisher.Step)
        case nothingToSend
        /// Two people changed the same texts. The person chooses, and the publish goes on.
        case questions([SharedSiteQuestion])
        case needsNewerApp
        case failed(Failure)
    }

    /// Why nothing was published. The text of each is technical, for a Details disclosure.
    public enum Failure: Equatable, Sendable {
        /// The safety check couldn't run.
        case notChecked(String)
        case notSent(String)
    }

    /// What the safety check found.
    public struct Findings {
        public let failures: [PreDeployCheck.ScanFailure]
        public let warnings: [PreDeployCheck.ScanWarning]
    }

    /// What this person changed and didn't publish yet.
    public private(set) var review = SharedSitePublisher.Review([])
    public private(set) var phase = Phase.ready
    public private(set) var findings: Findings?
    /// What stands chosen for each question.
    public var choices: [SharedSiteQuestion.ID: SharedTextMerge.Choice] = [:]
    /// What changed, in the person's words.
    public var message = ""
    public var sheetPresented = false
    public var findingsPresented = false
    /// Whether visitors see what this person published last. `nil` when there is nothing to follow.
    public private(set) var live: SharedSiteLiveState?
    /// The sheet that says that the last publish isn't live.
    public var liveFailurePresented = false

    /// Whether the window's site can be published. A team's site in a cloud folder can't.
    public var canPublish: Bool { publisher != nil }

    public var isRunning: Bool { if case .running = phase { true } else { false } }

    private let fallbackMessage: (SharedSitePublisher.Review) -> String
    private let didPublish: () -> Void
    @ObservationIgnored private var publisher: SharedSitePublisher?
    @ObservationIgnored private var didChange: @MainActor @Sendable (SharedSiteUpdater.Update) async -> Void = { _ in }
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var makeWatch: @Sendable () async -> SharedSiteLiveWatch? = { nil }
    @ObservationIgnored private var liveTask: Task<Void, Never>?

    /// - Parameters:
    ///   - fallbackMessage: What the history says when the person writes nothing.
    ///   - didPublish: Tells the person that the changes went out, such as to a screen reader.
    public init(fallbackMessage: @escaping (SharedSitePublisher.Review) -> String, didPublish: @escaping () -> Void = {}) {
        self.fallbackMessage = fallbackMessage
        self.didPublish = didPublish
    }

    /// Starts for the site of the window.
    ///
    /// - Parameters:
    ///   - publisher: Publishes this site.
    ///   - didChange: Shows the files that a teammate's publish changed.
    ///   - watch: Follows a publish until it is live; `nil` when the site's host can't be asked.
    public func start(
        _ publisher: SharedSitePublisher, didChange: @escaping @MainActor @Sendable (SharedSiteUpdater.Update) async -> Void,
        watch: @escaping @Sendable () async -> SharedSiteLiveWatch? = { nil }
    ) {
        stop()
        self.publisher = publisher
        self.didChange = didChange
        makeWatch = watch
        refresh(after: .zero)
        // The app can have been closed before the last publish was live.
        follow()
    }

    /// A publish that runs now still ends as it should.
    public func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        liveTask?.cancel()
        liveTask = nil
        live = nil
        liveFailurePresented = false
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
    public func refresh(after delay: Duration = .seconds(2)) {
        guard let publisher else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            if delay > .zero { guard (try? await Task.sleep(for: delay)) != nil else { return } }
            guard let review = try? await publisher.review(), !Task.isCancelled else { return }
            self?.review = review
        }
    }

    /// Shows the sheet with the newest list. The window saved all edits before.
    public func open() async {
        guard let publisher, !sheetPresented, !isRunning else { return }
        if let newest = try? await publisher.review() { review = newest }
        guard self.publisher != nil else { return }
        phase = review.isEmpty ? .nothingToSend : .ready
        findings = nil
        sheetPresented = true
    }

    public func publish() {
        guard let publisher, !isRunning else { return }
        phase = .running(.gettingChanges)
        let written = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = written.isEmpty ? fallbackMessage(review) : written
        let author = SharedCopyAuthor(name: Self.personName, email: "")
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
            live = nil
            follow()
            didPublish()
        case .success(.nothingToSend): phase = .nothingToSend
        case .success(.questions):
            phase = .running(.gettingChanges)
            Task { await ask() }
        case .success(.needsNewerApp): phase = .needsNewerApp
        case .success(.blocked(let failures, let warnings)):
            findings = Findings(failures: failures, warnings: warnings)
            phase = .ready
            sheetPresented = false
        case .success(.notChecked(let reason)): phase = .failed(.notChecked(reason))
        case .failure(let error):
            let reason = (error as? SharedCopyFailure)?.reason ?? OwnerPhrasing.technicalDetail(for: error)
            Task { await LogCenter.shared.append(source: "team", level: .error, text: "couldn't publish: \(reason)") }
            phase = .failed(.notSent(reason))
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
    public func useChoices(edits: Bool = false) async -> Bool {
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
    public func sheetDidClose() { findingsPresented = findings != nil }

    // MARK: Live or not live

    /// What the host says about the build that failed.
    public var liveReport: URL? { if case .failed(let report) = live { report } else { nil } }

    private func follow() {
        liveTask?.cancel()
        liveTask = Task { [weak self, makeWatch] in
            guard let watch = await makeWatch() else { return }
            await watch.run { [weak self] state in await self?.show(state) }
        }
    }

    private func show(_ state: SharedSiteLiveState) {
        guard publisher != nil, !Task.isCancelled else { return }
        let before = live
        live = state
        switch state {
        case .building, .live: liveFailurePresented = false
        case .failed(let report):
            // Once for each publish. The toolbar says it after that.
            if case .failed = before { return }
            liveFailurePresented = !sheetPresented && !findingsPresented
            Task { await LogCenter.shared.append(source: "team", level: .error, text: "the last publish isn't live: \(report?.absoluteString ?? "no report")") }
        case .unknown(let reason):
            Task { await LogCenter.shared.append(source: "team", level: .warn, text: "can't see if the last publish is live: \(reason)") }
        }
    }

    /// The name of the account on this computer, for a site's history that has no name yet.
    private static var personName: String {
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        ""
        #else
        NSFullUserName()
        #endif
    }
}
