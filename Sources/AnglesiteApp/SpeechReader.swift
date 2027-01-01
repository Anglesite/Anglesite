import AnglesiteCore
import AVFoundation
import Speech

/// Writes down what people say in a video. A test has its own.
protocol SpeechReading: Sendable {
    /// The languages that it understands. Empty when this Mac can't do it.
    func languages() async -> [Locale]
    /// The one of `languages()` that is nearest to a language tag.
    func language(nearestTo tag: String) async -> Locale?
    func words(in video: URL, language: Locale) async throws -> [CaptionDraft.Word]
}

enum SpeechReadingError: Error, Equatable {
    case noSound
    /// The file is in a format that the Mac doesn't read, such as WebM.
    case unreadable
}

/// The speech recognition of the Mac. It runs on the Mac and sends no sound to a service. The system gets
/// the model of a language from Apple the first time.
struct MacSpeechReader: SpeechReading {
    func languages() async -> [Locale] {
        await SpeechTranscriber.supportedLocales
    }

    func language(nearestTo tag: String) async -> Locale? {
        await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: tag))
    }

    func words(in video: URL, language: Locale) async throws -> [CaptionDraft.Word] {
        let asset = AVURLAsset(url: video)
        let hasSound: Bool
        do {
            hasSound = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SpeechReadingError.unreadable
        }
        guard hasSound else { throw SpeechReadingError.noSound }

        let transcriber = SpeechTranscriber(
            locale: language, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        try await Self.install(language, for: transcriber)
        let input = try await AssetInputSequenceProvider.provider(from: asset, compatibleWith: [transcriber])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        async let words = Self.words(from: transcriber)
        do {
            let end = try await analyzer.analyzeSequence(input.analyzerInputs)
            // A cancelled analysis ends early, with no error.
            try Task.checkCancellation()
            if let end {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            // Otherwise the results never end.
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await words
    }

    /// Gets the model of `language` if the Mac doesn't have it. An app can hold only some languages at a
    /// time, so the others go first.
    private static func install(_ language: Locale, for transcriber: SpeechTranscriber) async throws {
        let held = await AssetInventory.reservedLocales
        if held.count >= AssetInventory.maximumReservedLocales {
            for other in held where other.identifier(.bcp47) != language.identifier(.bcp47) {
                _ = await AssetInventory.release(reservedLocale: other)
            }
        }
        try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
    }

    private static func words(from transcriber: SpeechTranscriber) async throws -> [CaptionDraft.Word] {
        var words: [CaptionDraft.Word] = []
        for try await result in transcriber.results {
            for run in result.text.runs {
                let text = String(result.text[run.range].characters)
                if let time = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] {
                    words.append(.init(text: text, start: time.start.seconds, end: time.end.seconds))
                } else if words.isEmpty {
                    words.append(.init(text: text, start: result.range.start.seconds, end: result.range.start.seconds))
                } else {
                    // A space or a mark between two words has no time.
                    words[words.count - 1].text += text
                }
            }
            // Two results are two phrases, and the space between them is in neither.
            if let last = words.indices.last, words[last].text.last?.isWhitespace == false { words[last].text += " " }
        }
        return words
    }
}
