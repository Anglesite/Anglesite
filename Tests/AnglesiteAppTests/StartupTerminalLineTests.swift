import Testing
import Foundation
import CoreText
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

@Suite("Startup terminal line")
@MainActor
struct StartupTerminalLineTests {
    private final class SilentSound: DialupSoundEffectPlaying {
        func play() {}
        func stop() {}
    }

    private static let fontURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Fonts/SyneMono-Regular.ttf")

    private static var allQuips: [String] { StartupPhase.allCases.flatMap { StartupQuips.lines(for: $0) } }

    private static func logLines(_ ids: ClosedRange<UInt64>) -> [LogCenter.LogLine] {
        ids.map { .init(id: $0, timestamp: Date(timeIntervalSince1970: 0), source: "container:a", stream: .stdout, text: "line \($0)") }
    }

    @Test("Every phase that the owner waits through has jokes, and no joke comes twice")
    func quips() {
        for phase in [StartupPhase.launching, .building, .connecting] {
            #expect(StartupQuips.lines(for: phase).count >= 5)
        }
        #expect(StartupQuips.lines(for: .idle).isEmpty)
        #expect(StartupQuips.lines(for: .failed).isEmpty)
        #expect(Set(Self.allQuips).count == Self.allQuips.count)
    }

    @Test("The terminal font has the name that the app asks for, and every character of the jokes")
    func font() throws {
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(Self.fontURL as CFURL) as? [CTFontDescriptor]
        let font = CTFontCreateWithFontDescriptor(try #require(descriptors?.first), 12, nil)
        #expect(CTFontCopyPostScriptName(font) as String == TerminalFont.name)
        for quip in Self.allQuips {
            let characters = Array("> \(quip)".utf16)
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            #expect(CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count), "\(quip)")
            // The longest joke has to fit the line of the loading screen.
            #expect(characters.count <= 47, "\(quip)")
        }
    }

    @Test("The log plays from its first line and stops at its last")
    func playback() {
        let log = Self.logLines(3...5)
        var shown: [UInt64] = []
        var line: LogCenter.LogLine?
        for _ in 0..<5 {
            line = StartupTerminalLine.line(after: line, in: log)
            if let line { shown.append(line.id) }
        }
        #expect(shown == [3, 4, 5, 5, 5])
        #expect(StartupTerminalLine.line(after: nil, in: []) == nil)
    }

    @Test("A long log reaches its end within ten seconds")
    func longPlayback() {
        let log = Self.logLines(1...UInt64(StartupProgressModel.logCapacity))
        var line: LogCenter.LogLine?
        var steps = 0
        while line?.id != log.last?.id, steps < 1000 {
            line = StartupTerminalLine.line(after: line, in: log)
            steps += 1
        }
        #expect(steps <= 100)
    }

    @Test("The model keeps this site's lines from both streams, without the empty ones")
    func modelLog() async throws {
        let scratch = TemporaryUserDefaults()
        defer { scratch.cleanup() }
        let center = LogCenter()
        let model = StartupProgressModel(
            timingStore: StartupTimingStore(defaults: scratch.defaults), logCenter: center, soundEffect: SilentSound())
        model.ingest(state: .starting(siteID: "a"))
        try await waitUntil("the model listens") { await center.subscriberCount() == 1 }
        await center.append(source: "container:b", stream: .stdout, text: "another site")
        await center.append(source: "container:a", stream: .stdout, text: "\u{001B}[32mready\u{001B}[0m")
        await center.append(source: "container:a", stream: .stdout, text: "\u{001B}[0m ")
        await center.append(source: "container:a", stream: .stderr, text: "warning")
        try await waitUntil("both lines are in the log") { model.log.count == 2 }
        #expect(model.log.map(\.plainText) == ["ready", "warning"])
        model.stop()
    }

    @Test("The model shows the unpack of a new image from its log lines")
    func modelPreparation() async throws {
        let scratch = TemporaryUserDefaults()
        defer { scratch.cleanup() }
        let center = LogCenter()
        let model = StartupProgressModel(
            timingStore: StartupTimingStore(defaults: scratch.defaults), logCenter: center, soundEffect: SilentSound())
        model.ingest(state: .starting(siteID: "a"))
        try await waitUntil("the model listens") { await center.subscriberCount() == 1 }
        await center.append(source: "container:a", stream: .stdout, text: ImagePreparationLog.started)
        await center.append(source: "container:a", stream: .stdout, text: ImagePreparationLog.progress(30))
        try await waitUntil("the progress arrives") { model.preparation?.percent == 30 }
        await center.append(source: "container:a", stream: .stdout, text: ImagePreparationLog.finished)
        try await waitUntil("the unpack ends") { model.preparation == nil }
        model.stop()
    }
}
