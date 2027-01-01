import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import AnglesiteCore

/// How a page or an XML file from another site names its encoding.
struct WebTextTests {
    /// `text` with one byte for each character, which is right for ASCII and for `\u{80}` to `\u{FF}`.
    private func bytes(_ text: String) -> Data {
        Data(text.unicodeScalars.map { UInt8($0.value) })
    }

    // MARK: - HTML

    @Test("the page's own name for its encoding counts", arguments: [
        #"<meta charset="iso-8859-1">"#,
        #"<META CHARSET=ISO-8859-1>"#,
        #"<meta http-equiv="Content-Type" content="text/html; charset=iso-8859-1">"#,
        #"<meta content='text/html; charset="iso-8859-1"' http-equiv=content-type>"#,
        #"<!-- <meta charset="utf-8"> --><title>x</title><meta/charset='latin1'/>"#,
        #"<meta name="description" content="charset=utf-8"><meta charset="windows-1252">"#,
        #"<meta charset="nonsense"><meta charset="windows-1252">"#,
        #"<link title="<meta charset=utf-8>"><meta charset="windows-1252">"#,
        #"<script>'<meta charset=utf-8>'</script><meta charset="windows-1252">"#,
        #"<TEXTAREA rows=2><meta charset=utf-8></textarea><meta charset="windows-1252">"#,
        #"<?xml version="1.0" encoding="iso-8859-1"?><html>"#,
    ])
    func metaElement(head: String) {
        // 0xC3 0xA9 is "é" in UTF-8, so only the name makes this windows-1252.
        #expect(WebText.html(bytes(head + "\u{C3}\u{A9}"), contentType: "text/html").hasSuffix("Ã©"))
    }

    @Test("the header counts for more than the page, and the byte order mark for more than both")
    func order() {
        let page = bytes("<meta charset=\"iso-8859-2\">\u{B1}")
        #expect(WebText.html(page, contentType: nil).hasSuffix("ą"))
        #expect(WebText.html(page, contentType: "text/html; Charset=\"windows-1252\"").hasSuffix("±"))
        #expect(WebText.html(page, contentType: "text/html;charset=latin1, text/html").hasSuffix("±"))
        #expect(WebText.html(page, contentType: "text/html; charset=nonsense").hasSuffix("ą"))
        let marked = Data([0xEF, 0xBB, 0xBF]) + Data("<meta charset=\"iso-8859-2\">é".utf8)
        #expect(WebText.html(marked, contentType: "text/html; charset=windows-1252") == "<meta charset=\"iso-8859-2\">é")
    }

    @Test("a page that says UTF-16 in ASCII is UTF-8")
    func utf16InASCII() {
        #expect(WebText.html(Data("<meta charset=utf-16>é".utf8), contentType: nil).hasSuffix("é"))
    }

    @Test("the element also counts after the first 1024 bytes, but only in the head")
    func lateMetaElement() {
        let style = "<style>" + String(repeating: "a{}", count: 400) + "</style>"
        let meta = "<meta charset=iso-8859-2>"
        #expect(WebText.html(bytes("<head>" + style + meta + "</head>\u{B1}"), contentType: nil).hasSuffix("ą"))
        #expect(WebText.html(bytes("<head>" + style + "</head><body>" + meta + "\u{B1}"), contentType: nil).hasSuffix("±"))
    }

    @Test("a page that names nothing is UTF-8 if it can be, and windows-1252 if not")
    func noName() {
        #expect(WebText.html(Data("<p>“é”".utf8), contentType: nil) == "<p>“é”")
        #expect(WebText.html(bytes("<p>\u{93}caf\u{E9}\u{94}"), contentType: "text/html") == "<p>“café”")
        #expect(WebText.html(bytes("<p>caf\u{E9}"), contentType: nil) == "<p>café")
    }

    @Test("the start of a UTF-8 page can end in the middle of a character")
    func cutPage() {
        let page = Data("<p>é and 😀".utf8)
        for length in page.count - 3..<page.count {
            #expect(WebText.html(page.prefix(length), contentType: nil) == "<p>é and \u{FFFD}")
        }
    }

    @Test("a page with broken markup still ends", arguments: [
        "<", "<!--", "<!-->", "<meta", "<meta ", "<meta charset", "<meta charset=", "<meta charset=\"utf-8", "<a b='", "</", "<?", "<!", "<a =",
    ])
    func brokenMarkup(page: String) {
        #expect(WebText.html(Data(page.utf8), contentType: nil) == page)
    }

    @Test("the encoding in the content of a meta element", arguments: [
        ("text/html; charset=koi8-r", WebEncoding.koi8r), ("charset charset = 'big5'", .big5), ("charset=\"big5", nil),
        ("charset=", nil), ("text/html", nil), ("charset=euc-jp;x", .eucJP),
    ] as [(String, WebEncoding?)])
    func contentAttribute(content: String, encoding: WebEncoding?) {
        #expect(HTMLEncodingScan.encoding(inContent: content) == encoding)
    }

    // MARK: - XML

    @Test("an XML file without a declaration for its encoding is UTF-8, or UTF-16 if it looks like it")
    func xmlWithoutName() {
        #expect(parsed(WebText.forXMLParser(Data("<a>é</a>".utf8))) == "é")
        // Without a byte order mark, "<?x" is enough to see UTF-16.
        let utf16 = "<?xml version=\"1.0\" encoding=\"utf-16\"?><a>é</a>".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        #expect(parsed(WebText.forXMLParser(Data(utf16))) == "é")
    }

    @Test("an XML parser gets the correct text of a file in any encoding", arguments: [
        ("iso-8859-1", [0x93, 0x63, 0x61, 0x66, 0xE9, 0x94], "“café”"),
        ("windows-1251", [0xCC, 0xE8, 0xF0], "Мир"),
        ("Shift_JIS", [0x93, 0xFA, 0x96, 0x7B], "日本"),
        ("euc-kr", [0xC7, 0xD1, 0xB1, 0xDB], "한글"),
        ("UTF-8", [0xC3, 0xA9], "é"),
        ("utf-16", [0xC3, 0xA9], "é"),
        ("nonsense", [0xC3, 0xA9], "é"),
    ] as [(String, [UInt8], String)])
    func xmlParser(label: String, content: [UInt8], expected: String) {
        let file = Data("<?xml version=\"1.0\" encoding=\"\(label)\"?>\n<a>".utf8) + Data(content) + Data("</a>".utf8)
        #expect(parsed(WebText.forXMLParser(file)) == expected)
        let marked = Data([0xEF, 0xBB, 0xBF]) + Data("<?xml version=\"1.0\" encoding=\"\(label)\"?>\n<a>\(expected)</a>".utf8)
        #expect(parsed(WebText.forXMLParser(marked)) == expected)
    }

    @Test("a UTF-8 file for an XML parser stays as it is, so a damaged one is still refused")
    func utf8FileIsUnchanged() {
        let file = bytes("<?xml version=\"1.0\" encoding=\"utf-8\"?><a>\u{E9}</a>")
        #expect(WebText.forXMLParser(file) == file)
        #expect(parsed(file) == nil)
        let plain = Data("<a>é</a>".utf8)
        #expect(WebText.forXMLParser(plain) == plain)
    }

    @Test("a file with a label that the standard doesn't have goes to the parser as it is, unless it is UTF-8")
    func unknownLabel() {
        for label in ["nonsense", "cp437"] {
            let file = bytes("<?xml version=\"1.0\" encoding=\"\(label)\"?><a>\u{82}</a>")
            #expect(WebText.forXMLParser(file) == file)
        }
        #expect(parsed(bytes("<?xml version=\"1.0\" encoding=\"nonsense\"?><a>\u{82}</a>")) == nil)
    }

    @Test("one wrong byte in an old file becomes a replacement character")
    func damagedOldFile() {
        let file = bytes("<?xml version=\"1.0\" encoding=\"euc-kr\"?><a>\u{C7}\u{D1}\u{FF}!</a>")
        #expect(parsed(WebText.forXMLParser(file)) == "한\u{FFFD}!")
    }

    private func parsed(_ data: Data) -> String? {
        final class Reader: NSObject, XMLParserDelegate {
            var text = ""
            func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        return parser.parse() ? reader.text : nil
    }
}
