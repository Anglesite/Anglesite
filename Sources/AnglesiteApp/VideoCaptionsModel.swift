import AnglesiteCore
import Foundation
import Observation

/// The sheet in which the owner makes the captions of a video, or corrects the ones it has.
///
/// The Mac writes a draft from the speech in the video. Nothing of it is on the site until the owner
/// checked it and chose **Add Captions**.
@MainActor
@Observable
final class VideoCaptionsModel {
    enum Step: Equatable {
        /// Choosing the language.
        case setup
        /// The Mac listens to the video.
        case listening
        case checking
        case adding
    }

    /// The video that gets captions.
    struct Subject: Identifiable, Equatable {
        let video: URL
        let title: String
        /// Whether the Mac writes the captions. If not, the video has them already.
        let isDraft: Bool
        var id: URL { video }
    }

    /// The captions that show at one time.
    struct Row: Identifiable, Equatable {
        let id: Int
        var cue: WebVTT.Cue
    }

    @ObservationIgnored private weak var inspector: WYSIWYGInspectorModel?
    @ObservationIgnored private let siteDirectory: URL?
    @ObservationIgnored private let reader: any SpeechReading

    init(inspector: WYSIWYGInspectorModel, siteDirectory: URL?, reader: any SpeechReading = MacSpeechReader()) {
        self.inspector = inspector
        self.siteDirectory = siteDirectory
        self.reader = reader
    }

    // MARK: - The inspector

    /// The block's video on this Mac, if it is on the site.
    var videoFile: URL? { file(of: "src") }
    /// The block's captions on this Mac, if they are on the site.
    var captionsFile: URL? { file(of: "captions") }

    private func file(of prop: String) -> URL? {
        guard let inspector, let siteDirectory, case .onSite = inspector.fileStatus(for: prop) else { return nil }
        return WYSIWYGAssetLocator.resolve(src: inspector.stringValue(for: prop), siteDirectory: siteDirectory)
    }

    // MARK: - The sheet

    /// Non-nil while the sheet is open.
    var subject: Subject?
    private(set) var step = Step.setup
    private(set) var failure: OwnerFacingCopy.Failure?
    /// The languages that the Mac understands, by name. `nil` while it is being asked.
    private(set) var languages: [(tag: String, name: String)]?
    /// The language that people speak in the video, as a tag.
    var language = ""
    var rows: [Row] = []
    /// The owner says that they checked the draft against the video.
    var isChecked = false

    @ObservationIgnored private var original = WebVTT()
    @ObservationIgnored private var firstRows: [Row] = []
    @ObservationIgnored private var listening: Task<[CaptionDraft.Word], any Error>?

    /// Opens the sheet to make captions.
    func draft() async {
        guard let inspector, let video = videoFile else { return }
        reset()
        subject = Subject(video: video, title: title(of: video), isDraft: true)
        var tag = inspector.stringValue(for: "captionsLanguage")
        if tag.isEmpty, let siteDirectory {
            tag = await Task.detached { PageTranslationsEditor(sourceDirectory: siteDirectory).siteLanguage }.value
        }
        let locales = await reader.languages()
        let nearest = await reader.language(nearestTo: tag)
        languages = locales.map { locale in
            let tag = locale.identifier(.bcp47)
            return (tag, Locale.current.localizedString(forIdentifier: locale.identifier) ?? tag)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if language.isEmpty { language = nearest?.identifier(.bcp47) ?? "" }
    }

    /// Opens the sheet with the captions that the video has.
    func edit() async {
        guard let video = videoFile, let file = captionsFile else { return }
        reset()
        let captions = await Task.detached(priority: .userInitiated) {
            (try? String(contentsOf: file, encoding: .utf8)).flatMap(WebVTT.init)
        }.value
        original = captions ?? WebVTT()
        show(original.cues)
        if captions == nil {
            failure = ContentActionFailure.plain(String(
                localized: "Anglesite can't read these captions. If you write new ones here, they take the place of the file."))
        }
        subject = Subject(video: video, title: title(of: video), isDraft: false)
    }

    private func title(of video: URL) -> String {
        let title = inspector?.stringValue(for: "title") ?? ""
        return title.isEmpty ? video.lastPathComponent : title
    }

    private func reset() {
        listening?.cancel()
        listening = nil
        step = .setup
        failure = nil
        language = ""
        rows = []
        firstRows = []
        original = WebVTT()
        isChecked = false
    }

    private func show(_ cues: [WebVTT.Cue]) {
        rows = cues.enumerated().map { Row(id: $0.offset, cue: $0.element) }
        firstRows = rows
        step = .checking
    }

    // MARK: - The draft

    var canListen: Bool { step == .setup && !language.isEmpty && subject?.isDraft == true }

    /// Writes the draft.
    func listen() async {
        guard canListen, let asked = subject else { return }
        step = .listening
        failure = nil
        let reader = reader, locale = Locale(identifier: language)
        let task = Task.detached(priority: .userInitiated) { try await reader.words(in: asked.video, language: locale) }
        listening = task
        let result = await task.result
        // The owner can close the sheet, and open it again, before the answer.
        guard listening == task else { return }
        listening = nil
        step = .setup
        switch result {
        case .success(let words):
            let cues = CaptionDraft.cues(from: words)
            if cues.isEmpty {
                failure = ContentActionFailure.plain(String(
                    localized: "Your Mac heard no words in this video. If people speak in it, choose the language that they speak."))
            } else {
                show(cues)
            }
        case .failure(SpeechReadingError.noSound):
            failure = ContentActionFailure.plain(String(localized: "This video has no sound, so it needs no captions."))
        case .failure(SpeechReadingError.unreadable):
            failure = ContentActionFailure.plain(String(
                localized: "Your Mac can't read this kind of video. Choose a captions file for it, or use an MP4 or MOV video."))
        case .failure(let error):
            failure = OwnerFacingCopy.Failure(
                summary: String(localized: "Your Mac couldn't write these captions. Your site is unchanged."),
                detail: OwnerPhrasing.technicalDetail(for: error))
        }
    }

    // MARK: - Correcting

    /// Adds empty captions at a time in the video, for words that the Mac missed or a sound that matters.
    ///
    /// - Returns: The new row, which gets the cursor.
    @discardableResult
    func addRow(at time: TimeInterval) -> Row.ID {
        let index = rows.firstIndex { $0.cue.start > time } ?? rows.endIndex
        let limit = index < rows.endIndex ? rows[index].cue.start : .infinity
        let row = Row(
            id: (rows.map(\.id).max() ?? -1) + 1,
            cue: .init(start: time, end: max(min(time + 3, limit), time + 0.5), text: ""))
        rows.insert(row, at: index)
        return row.id
    }

    func remove(_ id: Row.ID) {
        rows.removeAll { $0.id == id }
    }

    /// Whether the owner would lose work if the sheet closes now.
    var hasUnsavedWork: Bool { step == .checking && (subject?.isDraft == true || rows != firstRows) }

    var canAdd: Bool {
        step == .checking && (subject?.isDraft == true ? isChecked : rows != firstRows)
            && rows.contains { !$0.cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Puts the captions on the site and closes the sheet. Or says why it can't.
    func add() async {
        guard canAdd, let inspector, let siteDirectory, let subject else { return }
        step = .adding
        failure = nil
        var captions = original
        captions.cues = rows.map(\.cue)
        let text = captions.fileText, videoPath = inspector.stringValue(for: "src")
        do {
            let file = try await Task.detached(priority: .userInitiated) {
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("anglesite-captions-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = WYSIWYGMediaHolding.newCaptionsFileName(forVideo: videoPath, siteDirectory: siteDirectory)
                let file = folder.appendingPathComponent(name)
                try text.write(to: file, atomically: true, encoding: .utf8)
                return file
            }.value
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            let isAdded = await inspector.setCaptions(
                fileAt: file, language: subject.isDraft ? language : nil,
                undoActionName: subject.isDraft ? String(localized: "Add Captions") : String(localized: "Edit Captions"))
            if isAdded { return close() }
            failure = ContentActionFailure.plain(
                inspector.fileChoiceProblems["captions"] ?? String(localized: "The file couldn't be added. Try again."))
        } catch {
            failure = OwnerFacingCopy.Failure(
                summary: String(localized: "The file couldn't be added. Try again."),
                detail: OwnerPhrasing.technicalDetail(for: error))
        }
        step = .checking
    }

    /// Closes the sheet. A draft goes away.
    func close() {
        reset()
        subject = nil
    }
}
