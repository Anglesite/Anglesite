import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Captions")
struct CaptionsTests {
    private static let file = """
        WEBVTT - Shop tour
        Kind: captions

        STYLE
        ::cue { color: yellow }

        NOTE Ana checked these

        intro
        00:01.000 --> 00:03.500 line:0 align:start
        <v Ana><i>Hello</i> &amp; welcome
        to the shop

        01:02:05.250 --> 01:02:07.000
        2 &lt; 3

        """

    // MARK: The file

    /// Files as other apps write them. Each one is valid for a browser.
    private static let files = [
        file,
        file.replacing("\n", with: "\r\n"),
        "\u{FEFF}WEBVTT\n\n\n00:01.000 --> 00:02.000\nOne\n\n\n\n00:03.000 --> 00:04.000\nTwo",
        "WEBVTT\n\n00:01.000 --> 00:02.000\nOne\n\nNOTE about the second\n\n00:03.000 --> 00:04.000\n<v Ana>Good by\n\nNOTE the end\n",
        "WEBVTT\nKind: captions\nLanguage: en\n00:01.000 --> 00:02.000\nOne\n00:03.000 --> 00:04.000\nTwo\n",
        "WEBVTT - Title\n00:01.000 --> 00:02.000\nOne\n",
        "WEBVTT",
        "WEBVTT\n",
        "WEBVTT\n\n00:03.000 --> 00:04.000\nLater\n\n00:01.000 --> 00:02.000\nEarlier\n",
    ]

    @Test("a file from another app is the same after it was read and written", arguments: files)
    func roundTrip(file: String) throws {
        #expect(try #require(WebVTT(file)).fileText == file)
    }

    @Test("the words, the times and the voices")
    func reading() throws {
        let captions = try #require(WebVTT(Self.file))
        #expect(captions.cues.map(\.text) == ["Hello & welcome\nto the shop", "2 < 3"])
        #expect(captions.cues.map(\.start) == [1, 3725.25])
        #expect(captions.cues.map(\.end) == [3.5, 3727])
        // A cue can follow the header with no blank line.
        #expect(Self.files.map { WebVTT($0)?.cues.count } == [2, 2, 2, 2, 2, 1, 0, 0, 2])
    }

    @Test("a correction changes one cue and nothing else", arguments: files)
    func correction(file: String) throws {
        var captions = try #require(WebVTT(file))
        guard let last = captions.cues.last else { return }
        captions.cues[captions.cues.count - 1].text = "Fish & chips --> £3"
        let text = captions.fileText
        #expect(WebVTT(text)?.cues.map(\.text) == captions.cues.map(\.text))
        let end = try #require(last.text.split(separator: "\n").last).replacing("<", with: "&lt;")
        // The times of a changed cue get hours.
        #expect(text.replacing(/00:(00:0\d\.000)/) { String($0.output.1) }
                == file.replacing(end, with: "Fish &amp; chips --&gt; £3"))
    }

    @Test("a changed cue keeps who speaks, its name and its place on the video")
    func changedCue() throws {
        var captions = try #require(WebVTT(Self.file))
        captions.cues[0].text = "Hi\nto the shop"
        #expect(captions.fileText.contains("\n\nintro\n00:00:01.000 --> 00:00:03.500 line:0 align:start\n<v Ana>Hi\nto the shop\n\n"))
        captions.cues[0].text = "Hello & welcome\nto the shop"
        #expect(captions.fileText == Self.file, "the owner took the change back")
    }

    @Test("a new cue at the start comes after the styles, and a removed one takes only itself away")
    func addedAndRemoved() throws {
        var captions = try #require(WebVTT(Self.file))
        captions.cues.insert(.init(start: 0, end: 1, text: "[music]"), at: 0)
        #expect(captions.fileText == Self.file.replacing(
            "\nintro\n", with: "\n00:00:00.000 --> 00:00:01.000\n[music]\n\nintro\n"))
        var note = try #require(WebVTT(Self.files[3]))
        note.cues.removeFirst()
        #expect(note.fileText == Self.files[3].replacing("00:01.000 --> 00:02.000\nOne\n\n", with: ""))
        var tight = try #require(WebVTT(Self.files[4]))
        tight.cues[0].text = ""
        #expect(tight.fileText == "WEBVTT\nKind: captions\nLanguage: en\n00:03.000 --> 00:04.000\nTwo\n")
    }

    @Test("blank lines can't cut a cue, and a cue with no words isn't in the file")
    func blankLines() {
        let captions = WebVTT(cues: [
            .init(start: 1, end: 2, text: " \n "), .init(start: 3, end: 3, text: "First"), .init(start: 5, end: 6, text: "Second\n\n  line \n"),
        ])
        #expect(captions.fileText == """
            WEBVTT

            00:00:03.000 --> 00:00:03.001
            First

            00:00:05.000 --> 00:00:06.000
            Second
            line

            """)
    }

    @Test("only a WebVTT file is read", arguments: [
        ("", false), ("1\n00:00:01,000 --> 00:00:02,000\nHi", false), ("WEBVTTX\n\n", false), ("<html>", false),
        ("WEBVTT", true), ("WEBVTT\tTitle", true),
    ])
    func detection(text: String, isCaptions: Bool) {
        #expect((WebVTT(text) != nil) == isCaptions)
    }

    @Test("times", arguments: [(0.0, "00:00:00.000"), (59.9996, "00:01:00.000"), (3725.5, "01:02:05.500"), (-1, "00:00:00.000")])
    func times(seconds: Double, text: String) {
        #expect(WebVTT.timestamp(seconds) == text)
    }

    @Test("a cue with a time that no browser reads is kept as it is")
    func badTime() throws {
        let text = "WEBVTT\n\n00:99.000 --> 00:02.000\nHi\n"
        let captions = try #require(WebVTT(text))
        #expect(captions.cues.isEmpty)
        #expect(captions.fileText == text)
    }

    // MARK: The draft

    /// Each word takes 0.3 seconds, and `|` is a silence of two seconds.
    private func words(_ text: String, every duration: Double = 0.3) -> [CaptionDraft.Word] {
        var time = 0.0
        return text.split(separator: " ").compactMap { word in
            if word == "|" { time += 2; return nil }
            defer { time += duration }
            return .init(text: word + " ", start: time, end: time + duration)
        }
    }

    @Test("a sentence or a silence starts new captions, and short sentences stay together")
    func sentences() {
        let cues = CaptionDraft.cues(from: words("Hi. I'm Ana, and this is my bakery. We open at seven. | Come in."))
        #expect(cues.map(\.text) == ["Hi. I'm Ana, and this is my bakery.", "We open at seven.", "Come in."])
        #expect(cues[0].start == 0)
        #expect(cues[2].start > cues[1].end, "nothing shows in the silence")
    }

    @Test("no captions are too long to read, and they don't overlap", arguments: [0.3, 0.9])
    func limits(duration: Double) {
        let spoken = words(Array(repeating: "every morning we bake bread and rolls, then the shop opens", count: 12).joined(separator: " "), every: duration)
        let cues = CaptionDraft.cues(from: spoken)
        #expect(cues.map(\.text).joined(separator: " ") == spoken.map(\.text).joined().trimmingCharacters(in: .whitespaces), "no word is lost")
        #expect(cues.allSatisfy { $0.text.count <= CaptionDraft.maximumWidth })
        #expect(cues.allSatisfy { $0.end - $0.start <= CaptionDraft.maximumDuration + 0.001 })
        #expect(zip(cues, cues.dropFirst()).allSatisfy { $0.end <= $1.start + 0.001 })
    }

    @Test("a short word stays long enough to read, but not over the next one")
    func shortWords() {
        let cues = CaptionDraft.cues(from: [.init(text: "Yes.", start: 1, end: 1.2), .init(text: "No.", start: 2.15, end: 2.3)])
        #expect(cues.map(\.end) == [2.15, 2.15 + CaptionDraft.minimumDuration])
    }

    @Test("the space after a phrase takes no time from its last word")
    func spaceAtEnd() {
        let cues = CaptionDraft.cues(from: [
            .init(text: "Welcome to Blue Door Bakery. ", start: 0.5, end: 2), .init(text: "Come in.", start: 4, end: 5),
        ])
        #expect(cues.map(\.text) == ["Welcome to Blue Door Bakery.", "Come in."])
        #expect(WebVTT(cues: cues).fileText.contains("00:00:00.500 --> 00:00:02.000\nWelcome to Blue Door Bakery.\n"))
    }

    @Test("a phrase with one time, and a language with no spaces, are cut")
    func phrases() {
        let text = String(repeating: "毎朝パンを焼いています", count: 12)
        let cues = CaptionDraft.cues(from: [.init(text: text, start: 0, end: 26.4)])
        #expect(cues.map(\.text).joined() == text)
        #expect(cues.count >= 4)
        #expect(cues.allSatisfy { $0.text.count <= CaptionDraft.maximumWidth / 2 })
        #expect(CaptionDraft.cues(from: []).isEmpty)
        #expect(CaptionDraft.cues(from: [.init(text: " ", start: 0, end: 1)]).isEmpty)
    }

    // MARK: The name

    @Test("new captions don't take the name of older ones, also of ones that Undo can put back")
    func fileName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appendingPathComponent("Site.anglesite/Source")
        func name() -> String { WYSIWYGMediaHolding.newCaptionsFileName(forVideo: "/video/Shop Tour.mp4", siteDirectory: site) }
        #expect(name() == "shop-tour.vtt")
        for (folder, next) in [("Source/public/video", "shop-tour-2.vtt"), ("Config/media-holding/video", "shop-tour-3.vtt")] {
            let directory = root.appendingPathComponent("Site.anglesite/\(folder)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: directory.appendingPathComponent(name()))
            #expect(name() == next)
        }
    }
}
