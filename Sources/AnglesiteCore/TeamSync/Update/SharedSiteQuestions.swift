import Foundation

/// The same text, or the same file, that two people changed. Only one of them can be on the site, so
/// the person who publishes second chooses.
public struct SharedSiteQuestion: Sendable, Hashable, Identifiable {
    /// One person's version.
    public struct Version: Sendable, Hashable {
        /// The text; `nil` for a file that isn't text, and for what was deleted.
        public let text: String?
        /// The whole file, when the question is about it; `nil` when it was deleted.
        public let contents: Data?
        /// When the person changed it. `nil` when the history doesn't say.
        public let date: Date?
        /// Who changed it. `nil` for this person's own version, and when the history doesn't say.
        public let author: String?

        /// Whether the person took the part, or the file, away.
        public var isDeleted: Bool { text == nil && contents == nil }
    }

    /// The file, in `Source/`.
    public let path: String
    /// The name of the page; `nil` when the file isn't one page.
    public let page: String?
    /// The field, setting or style, from the outside in, as in ``SharedTextMerge/Question/place``.
    public let place: [String]
    /// This person's version.
    public let ours: Version
    /// The version that is already in the shared copy.
    public let theirs: Version
    /// Whether the page can have both, one after the other.
    public let canKeepBoth: Bool
    /// The question's place in the file; `nil` for the whole file.
    let index: Int?

    public var id: String { "\(path)#\(index.map(String.init) ?? "")" }

    /// Both texts as a person reads them, without the marks of the file. When only those differ, the
    /// texts are as they are in the file.
    public var readableTexts: (ours: String?, theirs: String?) {
        func plain(_ text: String?) -> String? {
            guard let text else { return nil }
            return switch path.split(separator: ".").last?.lowercased() {
            case "md", "mdx", "mdoc", "markdown": SiteContentChunker.plainText(markdown: text)
            case "astro", "html": SiteContentChunker.plainText(astro: text)
            default: text
            }
        }
        let mine = plain(ours.text), other = plain(theirs.text)
        return mine == other || mine == "" || other == "" ? (ours.text, theirs.text) : (mine, other)
    }

    /// What stands chosen before the person looks: the newer one.
    public var suggestion: SharedTextMerge.Choice {
        guard let mine = ours.date, let other = theirs.date else { return .ours }
        return mine >= other ? .ours : .theirs
    }

    /// Whether `other` asks the same about the same texts. The dates don't count.
    fileprivate func asksTheSame(as other: SharedSiteQuestion) -> Bool {
        id == other.id && ours.text == other.ours.text && ours.contents == other.ours.contents
            && theirs.text == other.theirs.text && theirs.contents == other.theirs.contents
    }
}

extension SharedSiteUpdater {
    /// How many publishes are read to find who changed a file.
    private static let historyLimit = 200

    /// What this person must choose before a publish, sorted by file. It uses no network.
    func questions() async throws -> [SharedSiteQuestion] {
        await SettingsCommitter.settled(in: copy.directory)
        guard let state = try SharedSiteState.load(from: configDirectory), !state.open.isEmpty,
              let newest = state.version.flatMap(SharedCopyVersion.init), let saved = try await copy.saved() else { return [] }
        let paths = Set(state.open.keys)
        let theirs = try await lastChanges(of: paths, upTo: newest)
        // What came from the team is in this computer's history too, and isn't this person's change.
        let ours = try await lastChanges(of: paths, upTo: saved) { $0.message != Self.teamMessage }
        var questions: [SharedSiteQuestion] = []
        for path in paths.sorted() {
            var date = ours[path]?.date
            if try await read(path)?.contents != copy.contents(of: path, at: saved) {
                let attributes = try? FileManager.default.attributesOfItem(atPath: copy.directory.appendingPathComponent(path).path)
                date = attributes?[.modificationDate] as? Date ?? date
            }
            questions += try await merge(path, state: state, newest: newest).questions(date, theirs[path])
        }
        return questions
    }

    /// Puts the chosen texts into the files.
    ///
    /// - Returns: The files that it changed, or `nil` when a question isn't among the answers, or has
    ///   other texts now. It changes nothing then.
    func answer(_ answers: [(question: SharedSiteQuestion, choice: SharedTextMerge.Choice)]) async throws -> Update? {
        await SettingsCommitter.settled(in: copy.directory)
        return try await SiteHistoryQueue.run(in: copy.directory) {
            guard var state = try SharedSiteState.load(from: configDirectory), let newest = state.version.flatMap(SharedCopyVersion.init) else {
                throw SharedCopyFailure(reason: "the site isn't shared")
            }
            var plan = Plan()
            for path in state.open.keys.sorted() {
                let open = try await merge(path, state: state, newest: newest)
                var choices: [Int?: SharedTextMerge.Choice] = [:]
                for question in open.questions(nil, nil) {
                    guard let answer = answers.first(where: { $0.question.asksTheSame(as: question) }) else { return nil }
                    choices[question.index] = answer.choice
                }
                switch open.result {
                case .parts(let merge):
                    let data = Data(merge.text { choices[$0.id] ?? .ours }.utf8)
                    if data != open.ours { plan.writes.append(Write(path: path, contents: .merged(data))) }
                case .wholeFile where choices[nil] != .ours:
                    plan.writes.append(Write(path: path, contents: open.theirs == nil ? .none : .theirs))
                // This person's file stays, or an edit after the merge already settled it.
                case .wholeFile, .contents, .deleted, .appOwned: break
                }
            }
            try await carryOut(plan, from: newest, message: "anglesite: one of two texts")
            state.open = [:]
            try state.save(to: configDirectory)
            return Update(paths: plan.writes.map(\.path))
        }
    }

    /// One file with a question, as it is now.
    private struct OpenFile {
        let path: String
        let ours: Data?
        let theirs: Data?
        let result: SharedFileMerge.Result

        func questions(_ date: Date?, _ publish: SharedCopyPublish?) -> [SharedSiteQuestion] {
            func question(
                _ index: Int?, _ place: [String], _ ours: (String?, Data?), _ theirs: (String?, Data?), canKeepBoth: Bool
            ) -> SharedSiteQuestion {
                SharedSiteQuestion(
                    path: path, page: SharedSiteSchedule.Subject.pageName(of: path), place: place,
                    ours: .init(text: ours.0, contents: ours.1, date: date, author: nil),
                    theirs: .init(text: theirs.0, contents: theirs.1, date: publish?.date, author: publish?.author),
                    canKeepBoth: canKeepBoth, index: index)
            }
            switch result {
            case .parts(let merge):
                return merge.questions.map { question($0.id, $0.place, ($0.ours, nil), ($0.theirs, nil), canKeepBoth: $0.canKeepBoth) }
            case .wholeFile:
                return [question(nil, [], (ours.flatMap(Self.text), ours), (theirs.flatMap(Self.text), theirs), canKeepBoth: false)]
            case .contents, .deleted, .appOwned: return []
            }
        }

        private static func text(_ data: Data) -> String? { data.contains(0) ? nil : String(data: data, encoding: .utf8) }
    }

    /// The same merge as in the last ``update(unless:ownerIsPresent:)``, with what this person changed after it.
    private func merge(_ path: String, state: SharedSiteState, newest: SharedCopyVersion) async throws -> OpenFile {
        let held = state.open[path]
        let base = if let text = held?.text { Data(text.utf8) } else { try await contents(of: path, at: held?.version.flatMap(SharedCopyVersion.init)) }
        let ours = try read(path)?.contents, theirs = try await copy.contents(of: path, at: newest)
        return OpenFile(
            path: path, ours: ours, theirs: theirs,
            result: SharedFileMerge.merge(path: path, base: base, ours: ours, theirs: theirs, appOwnedPaths: appOwnedPaths))
    }

    /// The newest entry of a history that changed each file.
    private func lastChanges(
        of paths: Set<String>, upTo newest: SharedCopyVersion, where counts: (SharedCopyPublish) -> Bool = { _ in true }
    ) async throws -> [String: SharedCopyPublish] {
        let publishes = try await copy.publishes(after: nil, upTo: newest, limit: Self.historyLimit)
        var found: [String: SharedCopyPublish] = [:]
        for (index, publish) in publishes.enumerated() where found.count < paths.count {
            // The one before the last that was read isn't known, apart from the first of the site.
            if index + 1 == publishes.count, publishes.count == Self.historyLimit { break }
            guard counts(publish) else { continue }
            let before = index + 1 < publishes.count ? publishes[index + 1].version : nil
            for change in try await copy.changes(from: before, to: publish.version) where paths.contains(change.path) && found[change.path] == nil {
                found[change.path] = publish
            }
        }
        return found
    }
}
