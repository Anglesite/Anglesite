import Testing
import Foundation
@testable import AnglesiteCore

@Suite("MovedFromAccounts (#2568)")
struct MovedFromAccountsTests {
    private let alice = "https://mastodon.social/users/alice"
    private let old = "https://old.example/ap/users/1"

    @Test("adding appends to the list and changes only its own line")
    func addingChangesOnlyItsLine() {
        let start = "# my site\nSITE_URL=https://example.com\nAP_USERNAME=alice\n"

        let one = MovedFromAccounts.adding(alice, to: start)
        #expect(one == start + "AP_ALSO_KNOWN_AS=https://mastodon.social/users/alice\n")

        let two = MovedFromAccounts.adding(old, to: one)
        #expect(two == start + "AP_ALSO_KNOWN_AS=https://mastodon.social/users/alice,https://old.example/ap/users/1\n")
        #expect(MovedFromAccounts.entries(in: two) == [alice, old])
    }

    @Test("an IRI that isn't plain ASCII is stored as its server spells it")
    func keepsServerSpelling() {
        let jose = "https://old.example/users/jos\u{E9}"
        #expect(MovedFromAccounts.adding(jose, to: "") == "AP_ALSO_KNOWN_AS=\(jose)\n")
    }

    @Test("adding an account that is already listed changes nothing")
    func addingTwiceIsNoOp() {
        let contents = MovedFromAccounts.adding(alice, to: "")
        #expect(MovedFromAccounts.adding(alice, to: contents) == contents)
    }

    @Test("adding refuses an actor that isn't https or that would split the list")
    func addingRefusesUnusableActors() {
        for address in ["http://mastodon.social/users/alice", "https://old.example/users/a,b", "acct:alice@mastodon.social", "https://old.example/users/a b"] {
            #expect(!MovedFromAccounts.canList(address), "\(address)")
            #expect(MovedFromAccounts.adding(address, to: "SITE_URL=https://example.com\n") == "SITE_URL=https://example.com\n")
        }
    }

    @Test("removing takes out one account, and the whole line with the last one")
    func removing() {
        let start = "SITE_URL=https://example.com\n"
        let both = MovedFromAccounts.adding(old, to: MovedFromAccounts.adding(alice, to: start))

        let one = MovedFromAccounts.removing(alice, from: both)
        #expect(MovedFromAccounts.entries(in: one) == [old])
        #expect(MovedFromAccounts.removing(old, from: one) == start)
        #expect(MovedFromAccounts.removing("https://not.listed/", from: both) == both)
    }

    @Test("reading keeps hand-typed entries, and skips blanks and repeats, in a CRLF file too")
    func entriesFromHandEditedFile() {
        let contents = "SITE_URL=https://example.com\r\nAP_ALSO_KNOWN_AS= http://old.example/u/a, ,https://b.example/u/b,https://b.example/u/b\r\nAP_USERNAME=alice\r\n"
        #expect(MovedFromAccounts.entries(in: contents) == ["http://old.example/u/a", "https://b.example/u/b"])
        #expect(MovedFromAccounts.entries(in: "SITE_URL=https://example.com\n").isEmpty)
    }

    @Test("an indented line can be added to and removed from, and stays one line")
    func editsIndentedLine() {
        let contents = "  AP_ALSO_KNOWN_AS=https://a.example/u/a\n  AP_USERNAME=alice\n"

        let added = MovedFromAccounts.adding(alice, to: contents)
        #expect(added == "AP_ALSO_KNOWN_AS=https://a.example/u/a,https://mastodon.social/users/alice\n  AP_USERNAME=alice\n")
        #expect(MovedFromAccounts.removing("https://a.example/u/a", from: contents) == "  AP_USERNAME=alice\n")
    }

    @Test("load reads the site's .site-config, and is empty when there is none")
    func load() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MovedFromAccountsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(MovedFromAccounts.load(siteDirectory: dir).isEmpty)
        try MovedFromAccounts.adding(alice, to: "").write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        #expect(MovedFromAccounts.load(siteDirectory: dir) == [alice])
    }
}
