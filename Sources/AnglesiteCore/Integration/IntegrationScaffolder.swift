// Sources/AnglesiteCore/Integration/IntegrationScaffolder.swift
import Foundation

/// Applies an `OperationPlan` to a site's `Source/` directory idempotently,
/// streaming progress as `SetupStep` values. The only writer in the
/// bucket-3 integration framework.
public actor IntegrationScaffolder {
    /// One progress event in an apply run. `done` and `failed` are terminal; `warning` is
    /// informational and never stops the run.
    public enum SetupStep: Sendable, Equatable {
        /// File-creation, injection, and append steps are being applied to `Source/`.
        case writingFiles
        /// The batched `.site-config` mutations are being written (a single read-modify-write).
        case configuring
        /// Terminal: every step applied — or was skipped idempotently — for this integration.
        case done(integrationID: String)
        /// Non-fatal degradation, e.g. an owner-edited file was left untouched instead of
        /// being overwritten. `step` names the phase the warning belongs to.
        case warning(step: String, message: String)
        /// Terminal: the run stopped at `step`. `problem` is what the owner is told (#2292);
        /// `detail` is the technical text (a file path, the system's error) for Show Details or
        /// the Debug pane. Writes from earlier steps are left in place — re-running the same
        /// plan is safe because every step is idempotent.
        case failed(step: String, problem: SetupProblem, detail: String)
    }

    /// Why an integration setup stopped, in terms owner copy can phrase without quoting the
    /// system's error text (#2292).
    public enum SetupProblem: String, Sendable, Equatable, CaseIterable {
        /// A file couldn't be written or read (disk full, no permission).
        case couldNotWriteFiles
        /// A page no longer has the marker where the integration goes — usually because the
        /// owner edited that part of the layout.
        case placeNotFound
        /// The site doesn't have the page where the integration goes. An imported site has its own home
        /// page in place of the one from the template.
        case pageNotFound
        /// The site's settings file couldn't be saved.
        case couldNotSaveSettings
        /// The site is no longer in Anglesite's list (removed or moved since the wizard opened).
        case siteNotFound
        /// The setup ended without reporting a result.
        case noResult
    }

    private let fileManager: FileManager
    /// Creates a scaffolder that writes through `fileManager` — injectable so tests can
    /// substitute a throwing or in-memory file manager.
    public init(fileManager: FileManager = .default) { self.fileManager = fileManager }

    /// Applies `plan`'s steps under `sourceDirectory`, yielding progress until a terminal
    /// `done` or `failed` event.
    ///
    /// Idempotent by design: a file that already exists with identical contents is rewritten
    /// harmlessly, while a file the owner has since edited is skipped with a `warning` rather
    /// than clobbered — the owner's copy always wins. All `.site-config` mutations across the
    /// plan are deferred and batched into one read-modify-write at the end, so two config
    /// steps in the same plan can't race each other into a lost update.
    ///
    /// `nonisolated` so callers get the stream synchronously; the actual work hops onto the
    /// actor inside the stream's backing task.
    public nonisolated func apply(_ plan: OperationPlan, in sourceDirectory: URL) -> AsyncStream<SetupStep> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            Task {
                await self.run(plan, in: sourceDirectory) { continuation.yield($0) }
                continuation.finish()
            }
        }
    }

    private func run(_ plan: OperationPlan, in source: URL, emit: @Sendable (SetupStep) -> Void) async {
        for w in plan.warnings { emit(.warning(step: "plan", message: w.message)) }
        // Check every injection before writing anything, so a missing place stops the setup
        // with the site unchanged rather than half-written (#2465 review).
        if let (problem, detail) = preflightInjections(plan, in: source) {
            return emit(.failed(step: "writingFiles", problem: problem, detail: detail))
        }
        emit(.writingFiles)
        for step in plan.steps {
            switch step {
            case .createFile(let rel, let contents):
                let url = source.appendingPathComponent(rel)
                do {
                    if fileManager.fileExists(atPath: url.path) {
                        let existing = try String(contentsOf: url, encoding: .utf8)
                        if existing != contents, !Self.isUneditedEarlierVersion(existing, of: rel) {
                            emit(.warning(step: "writingFiles", message: "Left your edited \(rel) untouched."))
                            continue
                        }
                    } else {
                        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    }
                    try contents.write(to: url, atomically: true, encoding: .utf8)
                } catch { return emit(.failed(step: "writingFiles", problem: .couldNotWriteFiles, detail: "\(rel): \(humanize(error))")) }

            case .injectAnchor(let rel, let anchor, let id, let snippet, let style):
                let url = source.appendingPathComponent(rel)
                do {
                    let content = try String(contentsOf: url, encoding: .utf8)
                    switch MarkerInjector.inject(snippet: snippet, withID: id, atAnchor: anchor, into: content, style: style) {
                    case .success(let updated): try updated.write(to: url, atomically: true, encoding: .utf8)
                    case .failure(let f): return emit(.failed(step: "writingFiles", problem: .placeNotFound, detail: "\(rel): \(f)"))
                    }
                } catch { return emit(.failed(step: "writingFiles", problem: .couldNotWriteFiles, detail: "\(rel): \(humanize(error))")) }

            case .appendLine(let rel, let line):
                let url = source.appendingPathComponent(rel)
                do {
                    var current = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    if !current.isEmpty, !current.hasSuffix("\n") { current += "\n" }
                    current += line
                    if !current.hasSuffix("\n") { current += "\n" }
                    try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try current.write(to: url, atomically: true, encoding: .utf8)
                } catch { return emit(.failed(step: "writingFiles", problem: .couldNotWriteFiles, detail: "\(rel): \(humanize(error))")) }

            case .upsertConfig, .addCSP, .enableInboxCapture:
                // Config mutations are batched below, and `IntegrationOperations` turns on
                // Inbox Capture; nothing to do per-step here.
                continue
            }
        }

        // One update for all config mutations, so the site never has only some of them.
        let configSteps = plan.steps.filter { if case .upsertConfig = $0 { return true }
                                              if case .addCSP = $0 { return true }
                                              return false }
        if !configSteps.isEmpty {
            emit(.configuring)
            do {
                try SiteConfigFile.update(in: source) { config in
                    for step in configSteps {
                        switch step {
                        case .upsertConfig(let kvs):
                            config = SiteConfigFile.upsert(kvs.map { ($0.key, $0.value) }, into: config)
                        case .addCSP(let domains):
                            config = SiteConfigFile.addCSPDomains(domains, into: config)
                        default: break
                        }
                    }
                }
            } catch { return emit(.failed(step: "configuring", problem: .couldNotSaveSettings, detail: ".site-config: \(humanize(error))")) }
        }

        emit(.done(integrationID: plan.integrationID.rawValue))
    }

    /// Runs every `.injectAnchor` step in memory, in plan order, against the files as they will
    /// be when that step runs: the file on disk, or the plan's own `.createFile` contents when it
    /// doesn't exist yet. Returns the first problem and its detail, or `nil` when every place exists.
    /// A file that exists and that it can't read is left to the real step, which reports the I/O error.
    private func preflightInjections(_ plan: OperationPlan, in source: URL) -> (SetupProblem, String)? {
        var files: [String: String] = [:]
        func current(_ rel: String) -> String? {
            files[rel] ?? (try? String(contentsOf: source.appendingPathComponent(rel), encoding: .utf8))
        }
        for step in plan.steps {
            switch step {
            case .createFile(let rel, let contents):
                // An existing file wins: the real step keeps the owner's copy.
                files[rel] = current(rel) ?? contents
            case .injectAnchor(let rel, let anchor, let id, let snippet, let style):
                guard let content = current(rel) else {
                    if fileManager.fileExists(atPath: source.appendingPathComponent(rel).path) { continue }
                    return (.pageNotFound, rel)
                }
                switch MarkerInjector.inject(snippet: snippet, withID: id, atAnchor: anchor, into: content, style: style) {
                case .success(let updated): files[rel] = updated
                case .failure(let failure): return (.placeNotFound, "\(rel): \(failure)")
                }
            case .appendLine, .upsertConfig, .addCSP, .enableInboxCapture:
                continue
            }
        }
        return nil
    }

    /// SHA-256 of the versions of a staged file that earlier releases shipped, for the files whose
    /// new version a setup needs: with the old contact form, a site that moves from Formspree to its
    /// own Worker would show a form that goes nowhere, and with the old menu, a site's folders of links
    /// would not show. With the old script of the cookie banner, a site has no answer to Escape.
    private static let earlierVersions: [String: Set<String>] = [
        "src/components/ContactForm.astro": ["d6fb17cafaa5e0a92c6764840c3193171890b366859b9fa5a887ab7fd355ad83"],
        "src/components/Nav.astro": ["a8c4fb2199808faa18f5fd3f87cf4ebbee8e83ead29a33f924930f437fb757c4"],
        PopUpPartsRepair.Part.consentBanner.scriptPath: PopUpPartsRepair.Part.consentBanner.earlierScripts,
    ]

    /// Whether `contents` is byte for byte a file that Anglesite shipped before, so replacing it loses
    /// no edit of the owner's.
    static func isUneditedEarlierVersion(_ contents: String, of relativePath: String) -> Bool {
        guard let known = earlierVersions[relativePath] else { return false }
        return known.contains(PortableSHA256.hexDigest(of: Array(contents.utf8)))
    }

    private func humanize(_ error: Error) -> String { OwnerPhrasing.technicalDetail(for: error) }
}
