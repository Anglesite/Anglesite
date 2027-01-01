import Foundation
import Testing
@testable import AnglesiteCore

/// The decoders of the Encoding standard. The sequences with an error are from the standard's own
/// tests (https://github.com/web-platform-tests/wpt/tree/master/encoding) or follow its steps.
struct WebEncodingTests {
    private func text(_ bytes: [UInt8], _ encoding: WebEncoding) -> String {
        encoding.decode(Data(bytes))
    }

    @Test("a label means the encoding that browsers use for it", arguments: [
        ("iso-8859-1", WebEncoding.windows1252), ("US-ASCII", .windows1252), ("latin1", .windows1252),
        (" UTF8\n", .utf8), ("iso-8859-9", .windows1254), ("gb2312", .gbk), ("ks_c_5601-1987", .eucKR),
        ("x-sjis", .shiftJIS), ("windows-31j", .shiftJIS), ("utf-16", .utf16LE), ("iso-2022-kr", .replacement),
        ("iso-8859-8-i", .iso8859x8i),
    ])
    func labels(label: String, encoding: WebEncoding) {
        #expect(WebEncoding(label: label) == encoding)
    }

    @Test("a label that the standard doesn't have means nothing", arguments: ["", "utf-7", "utf-32", "iso 8859 1", "\u{A0}utf-8"])
    func unknownLabels(label: String) {
        #expect(WebEncoding(label: label) == nil)
    }

    @Test("each encoding has a name that is also one of its labels, and decodes ASCII", arguments: WebEncoding.allCases)
    func everyEncoding(encoding: WebEncoding) {
        #expect(WebEncoding(label: encoding.rawValue) == encoding)
        let ascii = "<a href=\"/x\">It's 100% ~ok~ \\o/</a>"
        switch encoding {
        case .replacement: #expect(encoding.decode(Data(ascii.utf8)) == "\u{FFFD}")
        case .utf16BE, .utf16LE: break
        default: #expect(encoding.decode(Data(ascii.utf8)) == ascii)
        }
        #expect(encoding.decode(Data()) == "")
    }

    @Test("windows-1252 has the curly quotes that ISO Latin 1 doesn't")
    func curlyQuotes() {
        #expect(text([0x93, 0x49, 0x74, 0x92, 0x73, 0x94, 0x20, 0x97, 0x20, 0x80, 0x35], .windows1252) == "“It’s” — €5")
    }

    @Test("old texts in many languages", arguments: [
        (WebEncoding.windows1251, [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2], "Привет"),
        (.koi8r, [0xF0, 0xD2, 0xC9, 0xD7, 0xC5, 0xD4], "Привет"),
        (.iso8859x2, [0xA3, 0xF3, 0x64, 0xBC], "Łódź"),
        (.windows1250, [0xA3, 0xF3, 0x64, 0x9F], "Łódź"),
        (.windows1253, [0xC3, 0xE5, 0xE9, 0xDC], "Γειά"),
        (.iso8859x8i, [0xF9, 0xEC, 0xE5, 0xED], "שלום"),
        (.windows1256, [0xD3, 0xE1, 0xC7, 0xE3], "سلام"),
        (.windows874, [0xCA, 0xC7, 0xD1, 0xCA, 0xB4, 0xD5], "สวัสดี"),
        (.macintosh, [0xD2, 0x63, 0x61, 0x66, 0x8E, 0xD3], "“café”"),
        (.shiftJIS, [0x93, 0xFA, 0x96, 0x7B, 0x8C, 0xEA, 0xB6, 0xC5], "日本語ｶﾅ"),
        (.eucJP, [0xC6, 0xFC, 0xCB, 0xDC, 0xB8, 0xEC, 0x8E, 0xB6], "日本語ｶ"),
        (.iso2022JP, [0x1B, 0x24, 0x42, 0x46, 0x7C, 0x4B, 0x5C, 0x38, 0x6C, 0x1B, 0x28, 0x42, 0x21], "日本語!"),
        (.eucKR, [0xC7, 0xD1, 0xB1, 0xDB], "한글"),
        (.gbk, [0xD6, 0xD0, 0xCE, 0xC4, 0x80], "中文€"),
        (.gb18030, [0x95, 0x32, 0x82, 0x36], "𠀀"),
        (.big5, [0xA4, 0xA4, 0xA4, 0xE5, 0x88, 0x62], "中文\u{CA}\u{304}"),
        (.utf16LE, [0x3D, 0xD8, 0x00, 0xDE, 0xE9, 0x00], "😀é"),
        (.utf16BE, [0xD8, 0x3D, 0xDE, 0x00, 0x00, 0xE9], "😀é"),
        (.xUserDefined, [0x41, 0x80, 0xFF], "A\u{F780}\u{F7FF}"),
    ] as [(WebEncoding, [UInt8], String)])
    func languages(encoding: WebEncoding, bytes: [UInt8], expected: String) {
        #expect(text(bytes, encoding) == expected)
    }

    @Test("wrong bytes give a replacement character and never hide the ASCII after them", arguments: [
        (WebEncoding.utf8, [0xF0, 0x90, 0x80, 0x22], "\u{FFFD}\""),
        (.utf8, [0xF0, 0x80, 0x80], "\u{FFFD}\u{FFFD}\u{FFFD}"),
        (.shiftJIS, [0x81, 0x22, 0x3E], "\u{FFFD}\">"),
        (.eucJP, [0x8F, 0xA1, 0x3C], "\u{FFFD}<"),
        (.eucJP, [0xFF, 0xA1], "\u{FFFD}\u{FFFD}"),
        (.eucKR, [0x81, 0x3C], "\u{FFFD}<"),
        (.big5, [0x81, 0x40, 0x81], "\u{FFFD}@\u{FFFD}"),
        (.gb18030, [0x81, 0x30, 0x22], "\u{FFFD}0\""),
        (.gb18030, [0x81, 0x30, 0x81, 0x22], "\u{FFFD}0\u{FFFD}\""),
        (.gb18030, [0x81, 0x30, 0x81], "\u{FFFD}"),
        (.iso2022JP, [0x1B, 0x28, 0x42, 0x1B, 0x28, 0x42, 0x50], "\u{FFFD}P"),
        (.iso2022JP, [0x1B, 0x28, 0x49, 0x1B, 0x24, 0x50], "\u{FFFD}､ﾐ"),
        (.iso2022JP, [0x1B, 0x24, 0x40, 0x50, 0x1B, 0x24, 0x40, 0x50, 0x50], "\u{FFFD}佩"),
        (.iso2022JP, [0x50, 0x1B, 0x24], "P\u{FFFD}$"),
        (.utf16LE, [0x00, 0xD8, 0x77, 0x00], "\u{FFFD}w"),
        (.utf16LE, [0x61, 0x00, 0x00, 0xD8, 0x77], "a\u{FFFD}"),
        (.windows1253, [0xAA], "\u{FFFD}"),
    ] as [(WebEncoding, [UInt8], String)])
    func errors(encoding: WebEncoding, bytes: [UInt8], expected: String) {
        #expect(text(bytes, encoding) == expected)
    }

    @Test("a byte order mark counts for more than the encoding, and isn't in the text")
    func byteOrderMark() {
        #expect(text([0xEF, 0xBB, 0xBF, 0xC3, 0xA9], .windows1252) == "é")
        #expect(text([0xFE, 0xFF, 0x00, 0xE9], .utf8) == "é")
        #expect(text([0xFF, 0xFE, 0xE9, 0x00], .utf8) == "é")
    }

    @Test("the indexes have all the entries of the standard")
    func indexes() {
        func entries(_ index: [UInt32]) -> Int { index.filter { $0 != 0 }.count }
        #expect(entries(WebEncodingIndex.big5) == 18_590)
        #expect(entries(WebEncodingIndex.eucKR) == 17_048)
        #expect(entries(WebEncodingIndex.gb18030) == 23_940)
        #expect(entries(WebEncodingIndex.jis0208) == 7_724)
        #expect(entries(WebEncodingIndex.jis0212) == 6_067)
        #expect(WebEncodingIndex.singleByte.count == 28)
        #expect(WebEncodingIndex.singleByte.values.allSatisfy { $0.count == 128 })
    }
}
