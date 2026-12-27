import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("PlistEditorModel Moved From list (#2568)")
@MainActor
struct PlistEditorModelMovedFromTests {
    private static let webfingerURL =
        "https://mastodon.social/.well-known/webfinger?resource=acct:alice@mastodon.social"
    private static let webfinger = """
        {"links":[{"rel":"self","type":"application/activity+json","href":"https://mastodon.social/users/alice"}]}
        """

    private func makeModel(_ fake: FakeTransport, siteConfig: String = "SITE_URL=https://example.com\n") throws -> PlistEditorModel {
        let sourceDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlistEditorModelMovedFromTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try siteConfig.write(to: sourceDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        return PlistEditorModel(
            file: FileRef(url: sourceDir.appendingPathComponent("Info.plist"), group: .metadata, name: "Info.plist"),
            websiteTitle: "My Test Site",
            sourceDirectory: sourceDir,
            accountResolverTransport: fake.transport
        )
    }

    private func siteConfig(of model: PlistEditorModel) throws -> String {
        try String(contentsOf: model.sourceDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
    }

    @Test("adding a handle stores the account's actor IRI and clears the field; removing takes it out")
    func addThenRemove() async throws {
        let model = try makeModel(FakeTransport([Self.webfingerURL: (200, Self.webfinger)]))
        defer { try? FileManager.default.removeItem(at: model.sourceDirectory) }

        model.newMovedFromAccount = " @alice@mastodon.social "
        await model.addMovedFromAccount()

        #expect(model.movedFromAccounts == ["https://mastodon.social/users/alice"])
        #expect(model.newMovedFromAccount.isEmpty)
        #expect(model.movedFromError == nil)
        #expect(!model.isCheckingMovedFromAccount)
        #expect(try siteConfig(of: model)
            == "SITE_URL=https://example.com\nAP_ALSO_KNOWN_AS=https://mastodon.social/users/alice\n")

        model.removeMovedFromAccount("https://mastodon.social/users/alice")

        #expect(model.movedFromAccounts.isEmpty)
        #expect(try siteConfig(of: model) == "SITE_URL=https://example.com\n")
    }

    @Test("a handle that can't be saved keeps what the owner typed, and says so (#1239)")
    func handleNotSaved() throws {
        let model = try makeModel(FakeTransport([:]))
        defer { try? FileManager.default.removeItem(at: model.sourceDirectory) }
        let config = model.sourceDirectory.appendingPathComponent(".site-config")
        // Not UTF-8, so the file can't be read, and must not be replaced either.
        let unreadable = Data([0x53, 0xFF, 0xFE, 0x0A])
        try unreadable.write(to: config)

        model.activityPubUsername = "Alice"
        model.saveActivityPubUsername("Alice")

        #expect(model.activityPubUsernameError != nil)
        #expect(model.activityPubUsername == "Alice")
        #expect(try Data(contentsOf: config) == unreadable)

        try "SITE_URL=https://example.com\n".write(to: config, atomically: true, encoding: .utf8)
        model.saveActivityPubUsername("Alice")
        #expect(model.activityPubUsernameError == nil)
        #expect(model.activityPubUsername == "alice")
        #expect(try siteConfig(of: model) == "SITE_URL=https://example.com\nAP_USERNAME=alice\n")
    }

    @Test("an account that can't be found keeps the field and the file as they were, and says why")
    func addUnknownAccount() async throws {
        let model = try makeModel(FakeTransport([:]))
        defer { try? FileManager.default.removeItem(at: model.sourceDirectory) }

        model.newMovedFromAccount = "@nobody@mastodon.social"
        await model.addMovedFromAccount()

        #expect(model.movedFromError
            == "Anglesite couldn't find the account @nobody@mastodon.social. Nothing was added. Enter it like @you@mastodon.social, then try again.")
        #expect(model.newMovedFromAccount == "@nobody@mastodon.social")
        #expect(model.movedFromAccounts.isEmpty)
        #expect(try siteConfig(of: model) == "SITE_URL=https://example.com\n")
    }

    @Test("a failed connection points at the connection")
    func addWhileOffline() async throws {
        let model = try makeModel(FakeTransport(throwing: URLError(.notConnectedToInternet)))
        defer { try? FileManager.default.removeItem(at: model.sourceDirectory) }

        model.newMovedFromAccount = "@alice@mastodon.social"
        await model.addMovedFromAccount()

        #expect(model.movedFromError
            == "Anglesite couldn't find the account @alice@mastodon.social. Nothing was added. Check the address and your internet connection, then try again.")
    }

    @Test("the list names an account by its handle, or by its IRI when that shows no handle")
    func displayNames() {
        #expect(PlistEditorModel.movedFromDisplayName("https://mastodon.social/users/alice") == "@alice@mastodon.social")
        let numeric = "https://mastodon.social/ap/users/115790224489321651"
        #expect(PlistEditorModel.movedFromDisplayName(numeric) == numeric)
    }
}
