import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Read an SVG file and make it safe")
struct SVGCleanerTests {
    private static let start = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">"#

    private func clean(_ content: String) throws -> SVGCleaner.Result { try SVGCleaner.clean(Data((Self.start + content + "</svg>").utf8)) }

    // MARK: - Reading

    @Test("A file that nobody changed is written letter for letter", arguments: [
        #"<?xml version="1.0"?>"# + "\n<!-- by hand -->\n<svg  xmlns='http://www.w3.org/2000/svg'\n  viewBox = \"0 0 1 1\" >\r\n\t<path d='M0 0' /><text>a &amp; b &#xE9; <![CDATA[<c>]]></text >\n</svg >\n",
        "<svg/>", "<svg><g></g><g/></svg>", "<svg><text>日本語 \"quotes\" 'too' \u{600}&amp;\u{301}</text></svg>",
    ] as [String])
    func roundTrip(source: String) throws { #expect(try SVGDocument(source: source).source == source) }

    @Test("A changed attribute keeps its place, and the rest of the file stays")
    func changeOneAttribute() throws {
        var document = try SVGDocument(source: "<svg>\n  <g a='1'\n     b='2'   c='3'/>\n</svg>")
        guard case .element(var group) = document.root.children[1] else { Issue.record("no group"); return }
        group["b"] = "\"<&\n"
        group["d"] = "4"
        document.root.children[1] = .element(group)
        #expect(document.source == "<svg>\n  <g a='1'\n     b=\"&quot;&lt;&amp;&#10;\"   c='3' d=\"4\"/>\n</svg>")
    }

    @Test("A file with a mistake in its XML is refused", arguments: [
        "<svg>", "<svg></g></svg>", "<svg><g></svg></g>", "<svg a=1/>", "<svg a='1' a='2'/>", "<svg a='1'b='2'/>", "<svg a='<'/>", "<svg>&nbsp;</svg>",
        "<svg/><svg/>", "<svg/>text", "<svg><!-- a -- b --></svg>", "<svg><!-- a", "<svg>]]></svg>", "<svg>\u{0}</svg>", "<svg>&#0;</svg>", "<svg><-g/></svg>",
        "<svg><![CDATA[a</svg>", "<svg a='1/>", "<svg><!DOCTYPE svg></svg>", "<svg>&\u{301}</svg>", "<svg><!-- --\u{301} --></svg>", "<svg><!-- a ---></svg>", "<!DOCTYPE svg [<!ENTITY a '<g/>'>]><svg>&a;</svg>",
        "<!DOCTYPE svg [<!ENTITY a SYSTEM 'file:///etc/passwd'>]><svg>&a;</svg>",
    ] as [String])
    func damaged(source: String) { #expect(throws: SVGReadError.damaged) { try SVGDocument(source: source) } }

    @Test("Something else than SVG is refused", arguments: ["", "hello", "<html><svg/></html>", "{}"] as [String])
    func notSVG(source: String) { #expect(throws: SVGReadError.notSVG) { try SVGDocument(source: source) } }

    @Test("A file that is too large or too deep is refused, also when it only gets large with its names")
    func tooLarge() {
        let deep = String(repeating: "<g>", count: 300)
        #expect(throws: SVGReadError.tooLarge) { try SVGDocument(source: "<svg>\(deep)") }
        #expect(throws: SVGReadError.tooLarge) { try SVGDocument(data: Data(count: SVGDocument.maximumBytes + 1)) }
        let value = String(repeating: "x", count: 300), many = String(repeating: "&a;", count: 100_000)
        #expect(throws: SVGReadError.tooLarge) { try SVGDocument(source: "<!DOCTYPE svg [<!ENTITY a '\(value)'>]><svg>\(many)</svg>") }
    }

    @Test("The names that older Illustrator files declare are replaced")
    func declaredNames() throws {
        let source = """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" [
                <!ENTITY ns_svg "http://www.w3.org/2000/svg">
            ]>
            <svg xmlns="&ns_svg;"><path d="M0 0"/></svg>
            """
        let result = try SVGCleaner.clean(Data(source.utf8))
        #expect(result.document.source == #"<svg xmlns="http://www.w3.org/2000/svg"><path d="M0 0"/></svg>"#)
        #expect(result.removed.isEmpty)
    }

    @Test("UTF-16 and a byte order mark are read")
    func encodings() throws {
        let source = "<svg><text>é</text></svg>"
        for data in [Data("\u{FEFF}\(source)".utf8), source.data(using: .utf16) ?? Data()] { #expect(try SVGDocument(data: data).source == source) }
    }

    // MARK: - Making it safe

    @Test("What only draws stays, letter for letter", arguments: [
        #"<defs><linearGradient id="a"><stop offset="0" stop-color="red"/></linearGradient></defs><rect fill="url(#a)" style="stroke: url('#a')"/>"#,
        ##"<title>A</title><desc>B</desc><use href="#a"/><image href="data:image/png;base64,AAAA"/>"##,
        #"<style>.a{fill:red} @media (prefers-color-scheme:dark){.a{fill:blue}} @font-face{src:url(data:font/woff2;base64,AA)}</style>"#,
        #"<animateTransform attributeName="transform" type="rotate" from="0" to="360" dur="2s"/><!-- a note -->"#,
        #"<metadata xmlns:cc="http://creativecommons.org/ns#"><cc:Work cc:about="">CC BY</cc:Work></metadata>"#,
    ] as [String])
    func keeps(content: String) throws {
        let result = try clean(content)
        #expect(result.document.source == Self.start + content + "</svg>")
        #expect(result.removed.isEmpty)
    }

    struct Attack: Sendable, CustomTestStringConvertible {
        let content: String
        let safe: String
        let removal: SVGCleaner.Removal?
        init(_ content: String, _ safe: String, _ removal: SVGCleaner.Removal?) { (self.content, self.safe, self.removal) = (content, safe, removal) }
        var testDescription: String { content }
    }

    private static let attacks: [Attack] = [
        Attack("<script>alert(1)</script>", "", .script),
        Attack("<script href='data:,alert(1)'/>", "", .script),
        Attack("<g onclick='a()' ONLOAD='b()'/>", "<g/>", .handler),
        Attack("<a href='javascript:a()'><path/></a>", "<g><path/></g>", .address),
        Attack("<a xlink:href='https://example.com'><path/></a>", "<g><path/></g>", .address),
        Attack("<foreignObject><p>x</p></foreignObject>", "", .webPage),
        Attack("<title><p>x</p></title>", "<title></title>", .webPage),
        Attack("<g xmlns='http://www.w3.org/1999/xhtml'><path/></g>", "", .webPage),
        Attack("<h:script xmlns:h='http://www.w3.org/1999/xhtml'>a()</h:script>", "", .unknown),
        Attack("<s:script xmlns:s='http://www.w3.org/2000/svg'>a()</s:script>", "", .unknown),
        Attack("<Script>a()</Script>", "", .unknown),
        Attack("<use href='https://example.com/a.svg#b'/>", "", .address),
        Attack("<use href='data:image/svg+xml;base64,AAAA#b'/>", "", .address),
        Attack("<image href='https://example.com/a.png'/>", "", .address),
        Attack("<image href='data:image/svg+xml;base64,AAAA'/>", "", .address),
        Attack("<rect fill='url(https://example.com/a#b)'/>", "<rect/>", .address),
        Attack("<rect style='fill: u\\72l(//example.com)'/>", "<rect/>", .address),
        Attack("<rect style='fill: url/**/(&quot;//example.com&quot;)'/>", "<rect/>", .address),
        Attack("<style>@import 'https://example.com/a.css';</style>", "", .address),
        Attack("<style>@\\69mport '//example.com';</style>", "", .address),
        Attack("<style>a{background:image-set('//example.com/a' 1x)}</style>", "", .address),
        Attack("<style><![CDATA[a{b:url(//example.com)}]]></style>", "", .address),
        Attack("<style>a<g>{b:url(//example.com)}</g></style>", "", .address),
        Attack("<animate attributeName='href' to='javascript:a()'/>", "", .animation),
        Attack("<set attributeName=' XLINK:HREF ' to='javascript:a()'/>", "", .animation),
        Attack("<set attributeName='onclick' to='a()'/>", "", .animation),
        // What looks like a comment in CSS, and isn't one.
        Attack("<style>a{content:&quot;/*&quot;}rect{fill:url(//example.com)}</style>", "", .address),
        Attack("<rect style='font-family:&quot;/*&quot;;fill:url(//example.com)'/>", "<rect/>", .address),
        Attack("<rect style='a:\\/*;fill:url(//example.com)'/>", "<rect/>", .address),
        Attack("<rect style='/* url(//example.com) */'/>", "<rect/>", .address),
        // An accent after a mark, or another character that Swift joins with it.
        Attack("<rect style='a:/**/\u{301};fill:url(//example.com)'/>", "<rect/>", .address),
        Attack("<rect style='/*\u{600}&#42;/fill:url(//example.com)'/>", "<rect/>", .address),
        Attack("<rect style='fill:url(\u{301}//example.com)'/>", "<rect/>", .address),
        Attack("<rect style='fill:\u{600}url(//example.com)'/>", "<rect/>", .address),
        Attack("<rect style='fill:\\75\r\nrl(//example.com)'/>", "<rect/>", .address),
        Attack("<use href='https://example.com/#a'/>", "", .address),
        Attack("<!-->\u{301}\u{600}<img src=x onerror=a() \u{600}>-->", "", nil),
        Attack("<set attributename='href' to='//example.com/a.png'/>", "", .animation),
        Attack("<set attributeName='fill' AttributeName='href' to='//example.com/a.png'/>", "", .animation),
        Attack("<set attributeName='\u{600}href' to='//example.com/a.png'/>", "", .animation),
        // A web page ends these comments at once, and would run what comes after.
        Attack("<!--><script>a()</script>-->", "", nil),
        Attack("<!---><script>a()</script>-->", "", nil),
        Attack("<?xml-stylesheet href='//example.com'?>", "", nil),
    ]

    @Test("What can run code or load something goes", arguments: attacks)
    func removes(attack: Attack) throws {
        let result = try clean(attack.content)
        #expect(result.document.source.replacingOccurrences(of: #" xmlns:xlink="http://www.w3.org/1999/xlink""#, with: "") == Self.start + attack.safe + "</svg>")
        #expect(result.removed == (attack.removal.map { [$0] } ?? []))
    }

    @Test("A prefix that means two things isn't a note")
    func prefixWithTwoMeanings() throws {
        let result = try clean("<g xmlns:cc='http://creativecommons.org/ns#'><cc:script/></g><g xmlns:cc='http://www.w3.org/1999/xhtml'><cc:script/></g>")
        #expect(result.document.source == Self.start + "<g></g><g></g></svg>")
    }

    @Test("SVG from a web page gets its namespace, so a browser shows it as a picture")
    func addsNamespace() throws {
        #expect(try SVGCleaner.clean(Data("<svg><path/></svg>".utf8)).document.source == #"<svg xmlns="http://www.w3.org/2000/svg"><path/></svg>"#)
        #expect(throws: SVGReadError.notSVG) { try SVGCleaner.clean(Data("<svg xmlns='http://www.w3.org/1999/xhtml'/>".utf8)) }
    }

    @Test("A safe file is safe the second time too, with no change", arguments: attacks)
    func isStable(attack: Attack) throws {
        let first = try clean(attack.content).document
        let second = try SVGCleaner.clean(SVGDocument(source: first.source))
        #expect(second.document.source == first.source)
        #expect(second.removed.isEmpty)
    }
}
