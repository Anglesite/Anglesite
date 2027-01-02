import Foundation
import Testing
@testable import AnglesiteCore

/// `robots.txt` as RFC 9309 says (#1615).
@Suite("The robots.txt of an old website")
struct RobotsRulesTests {
    private func allows(_ path: String, _ text: String) -> Bool {
        RobotsRules(text).allows(URL(string: "https://old.example\(path)")!)
    }

    @Test("A site without rules lets everything be opened")
    func empty() {
        #expect(RobotsRules().allows(URL(string: "https://old.example/a")!))
        #expect(allows("/a", "User-agent: *\nDisallow:"))
        #expect(allows("/robots.txt", "User-agent: *\nDisallow: /"))
    }

    @Test("The group with the name wins over the one for all programs")
    func groups() {
        let text = "User-agent: *\r\nDisallow: /\r\n\r\nuser-agent: OtherBot\r\nUser-Agent: anglesite/2.0 # us\r\nDisallow: /private\r\n"
        #expect(allows("/a", text))
        #expect(!allows("/private/a", text))
        #expect(!allows("/a", "User-agent: AnglesiteTwo\nAllow: /\n\nUser-agent: *\nDisallow: /a"))
        // Two groups with the name count as one.
        let twice = "User-agent: Anglesite\nDisallow: /a\n\nUser-agent: *\nDisallow: /\n\nUser-agent: Anglesite\nDisallow: /b"
        #expect(!allows("/a", twice) && !allows("/b", twice) && allows("/c", twice))
    }

    @Test("The longest rule decides, and allow between two that are as long", arguments: [
        ("/page", true), ("/page.htm", false), ("/folder/page", true), ("/folder/other", false),
    ])
    func longest(path: String, isAllowed: Bool) {
        #expect(allows(path, "User-agent: *\nDisallow: /folder\nAllow: /folder/page\nAllow: /page\nDisallow: /*.htm") == isAllowed)
    }

    @Test("Stars, the end of an address and escapes", arguments: [
        ("/fish*", "/fish.html", false), ("/*.php$", "/a/index.php", false), ("/*.php$", "/index.php?x=1", true), ("/fish$", "/fish", false),
        ("/fish$", "/fishing", true), ("/a*b*c", "/a1b2c3", false), ("/a*b*c", "/a1c2b", true), ("/*?", "/a?b", false), ("/*?", "/a", true),
        ("/caf%c3%a9", "/caf%C3%A9/x", false), ("/café", "/caf%C3%A9", false), ("/%7Eme", "/~me/", false), ("/a%2Fb", "/a/b", true),
        ("/*a$", "/ba", false), ("/ba$", "/ba/a", true),
    ])
    func patterns(rule: String, path: String, isAllowed: Bool) {
        #expect(allows(path, "User-agent: *\nDisallow: \(rule)") == isAllowed)
    }

    @Test("The pause and the site maps")
    func others() {
        let rules = RobotsRules("\u{FEFF}User-agent: *\nCrawl-delay: 2.5\nSitemap: https://old.example/a.xml\n\nsitemap:https://old.example/b.xml")
        #expect(rules.delay == 2.5)
        #expect(rules.siteMaps == ["https://old.example/a.xml", "https://old.example/b.xml"])
        #expect(RobotsRules("User-agent: *\nCrawl-delay: -1").delay == nil)
    }

    @Test("A rule with many stars is read in a short time")
    func manyStars() {
        let rule = String(repeating: "*a", count: 2_000) + "b$"
        #expect(allows("/" + String(repeating: "a", count: 4_000), "User-agent: *\nDisallow: /\(rule)"))
    }
}
