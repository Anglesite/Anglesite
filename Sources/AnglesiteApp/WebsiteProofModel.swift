import AnglesiteCore
import Foundation
import Observation

/// The question before the first publish of a site that is a copy of another website (#1615): is that website the
/// owner's? It looks for the answer by itself first, and asks for a code in the old website when it finds none.
@MainActor
@Observable
final class WebsiteProofModel {
    enum State: Equatable {
        case checking
        /// Nothing shows yet who owns the website, and the owner didn't ask to check it.
        case waiting
        /// The code isn't on the old website.
        case codeMissing
        case failed(OwnerFacingCopy.Failure)
    }

    /// Bound to a sheet of the site's window, which only the buttons close.
    var isPresented = false
    private(set) var website: CopiedWebsite?
    private(set) var state: State = .waiting

    private let proof: WebsiteProof
    private let now: @Sendable () -> Date
    private var configDirectory: URL?
    private var onProven: (@MainActor () -> Void)?
    /// The check that runs now. The result of an earlier one has no effect.
    @ObservationIgnored private(set) var work: Task<Void, Never>?

    init(proof: WebsiteProof? = nil, now: (@Sendable () -> Date)? = nil) {
        self.proof = proof ?? .inCloudflare(tokenSource: CloudflareDeployTarget.keychainTokenSource)
        self.now = now ?? { Date() }
    }

    /// Shows the question for the site with this `Config/`.
    ///
    /// - Parameter onProven: Goes on with the publish. It isn't called when the owner cancels.
    func ask(about website: CopiedWebsite, configDirectory: URL, onProven: @escaping @MainActor () -> Void) {
        self.website = website
        self.configDirectory = configDirectory
        self.onProven = onProven
        isPresented = true
        look(isFirst: true)
    }

    /// The owner put the code into the old website, or moved the domain.
    func check() {
        look(isFirst: false)
    }

    func cancel() {
        work?.cancel()
        work = nil
        onProven = nil
        isPresented = false
    }

    private func look(isFirst: Bool) {
        guard let website, let configDirectory else { return }
        work?.cancel()
        state = .checking
        work = Task { [proof, now] in
            let answer = await proof.check(website)
            guard !Task.isCancelled else { return }
            switch answer {
            case .proven: break
            case .codeMissing:
                state = isFirst ? .waiting : .codeMissing
                return
            case .noAnswer(let detail):
                let failure = OwnerFacingCopy.failure(
                    String(localized: "Anglesite couldn't open \(website.name)."),
                    next: String(localized: "Check that your old website works, then try again."))
                state = isFirst ? .waiting : .failed(.init(summary: failure.summary, detail: detail))
                return
            }
            do {
                try await WebsiteProof.record(configDirectory: configDirectory, now: now())
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(OwnerFacingCopy.failure(
                    String(localized: "Anglesite couldn't save the answer."), safe: String(localized: "Nothing was published."),
                    next: String(localized: "Try again."), error: error))
                return
            }
            guard !Task.isCancelled else { return }
            let goOn = onProven
            cancel()
            goOn?()
        }
    }
}
