import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("SharedSiteAttributes")
struct SharedSiteAttributesTests {
    private static let template = """
    # Why.
    * text=auto eol=lf

    *.png binary
    *.ics -text

    """

    @Test("a site with no rules gets the template's file as it is")
    func newFile() {
        #expect(SharedSiteAttributes.addingRules(of: Self.template, to: nil) == Self.template)
        #expect(SharedSiteAttributes.addingRules(of: Self.template, to: "\n  \n") == Self.template)
    }

    @Test("the owner's rules stay, after the template's")
    func ownerRulesWin() {
        let own = "*.ics text eol=crlf\r\n*.csv -diff"
        let updated = SharedSiteAttributes.addingRules(of: Self.template, to: own)
        #expect(updated == Self.template + "\n" + own)
        #expect(SharedSiteAttributes.addingRules(of: Self.template, to: updated) == updated)
    }

    @Test("rules that a later template adds go after the general one", arguments: [
        ("* text=auto  eol=lf\n*.png\tbinary\n*.csv -diff\n", "* text=auto  eol=lf\n*.ics -text\n*.png\tbinary\n*.csv -diff\n"),
        ("# Mine\n*.png binary\n* text=auto eol=lf", "# Mine\n*.png binary\n* text=auto eol=lf\n*.ics -text\n"),
        ("# Mine\n* text=auto\n*.ics text\n", "* text=auto eol=lf\n# Mine\n* text=auto\n*.png binary\n*.ics -text\n*.ics text\n"),
    ])
    func laterRules(contents: String, expected: String) {
        #expect(SharedSiteAttributes.addingRules(of: Self.template, to: contents) == expected)
        #expect(SharedSiteAttributes.addingRules(of: Self.template, to: expected) == expected)
    }

    @Test("apply writes the file once and names it for the commit")
    func apply() throws {
        let site = try writeSiteTree(prefix: "shared-attributes", ["src/pages/about.md": "# About\n"])
        defer { try? FileManager.default.removeItem(at: site) }
        #expect(try SharedSiteAttributes.apply(sourceDirectory: site, templateDirectory: templateRoot()) == [".gitattributes"])
        #expect(try SharedSiteAttributes.apply(sourceDirectory: site, templateDirectory: templateRoot()).isEmpty)
    }

    /// Git for Windows is normally set to change line ends, so a PC is a clone with that setting.
    @Test("a PC gets the same bytes as a Mac, and what it saves with other line ends isn't a change",
          arguments: [nil, "* text=auto\n", "*.md text\n* text=auto\n*.txt text\n"])
    func sameBytesOnWindows(ownRules: String?) throws {
        let files = [
            "src/pages/about.md": "# About\n\nHello.\n",
            "public/menu.pdf": "%PDF-1.7\r\n1 0 obj\r\n",
            "public/calendar.ics": "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n",
        ]
        let base = try makeTempDir(prefix: "shared-attributes-git")
        defer { try? FileManager.default.removeItem(at: base) }
        let mac = base.appendingPathComponent("mac"), pc = base.appendingPathComponent("pc")
        for (path, text) in files { try PublishCheckoutTests.Fixture.write(text, mac, path) }
        if let ownRules { try PublishCheckoutTests.Fixture.write(ownRules, mac, ".gitattributes") }
        _ = try SharedSiteAttributes.apply(sourceDirectory: mac, templateDirectory: templateRoot())
        let git = PublishCheckoutTests.Fixture.git
        _ = try git(["init", "-q", "-b", "main"], mac)
        _ = try git(["add", "-A"], mac)
        _ = try git(["commit", "-q", "-m", "init"], mac)

        let windows = ["-c", "core.autocrlf=true", "-c", "core.eol=crlf"]
        _ = try git(windows + ["clone", "-q", mac.path, pc.path], base)
        for (path, text) in files {
            #expect(try Data(contentsOf: pc.appendingPathComponent(path)) == Data(text.utf8), "\(path)")
        }

        try PublishCheckoutTests.Fixture.write("# About\r\n\r\nHello.\r\n", pc, "src/pages/about.md")
        _ = try git(windows + ["add", "-A"], pc)
        #expect(try git(windows + ["status", "--porcelain"], pc).isEmpty)
    }
}
