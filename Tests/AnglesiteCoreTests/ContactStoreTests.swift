import Testing
import Foundation
@testable import AnglesiteCore

@Suite("ContactStore")
struct ContactStoreTests {
    private static func makeConfigDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContactStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func contact(
        me: String = "https://alice.example", name: String = "Alice"
    ) -> Contact {
        Contact(
            me: URL(string: me)!, displayName: name,
            addedDate: Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test("returns empty when no file exists yet")
    func returnsEmptyForMissingFile() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactStore(configDirectory: directory)
        #expect(try await store.load() == [])
    }

    @Test("round-trips a contact through add and load")
    func roundTrips() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactStore(configDirectory: directory)
        let contact = Self.contact()
        try await store.add(contact)

        let loaded = try await store.load()
        #expect(loaded.count == 1)
        #expect(loaded.first?.id == contact.id)
        #expect(loaded.first?.displayName == "Alice")
    }

    @Test("adding a contact with a matching me URL replaces the existing entry")
    func addReplacesOnMatchingIdentity() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactStore(configDirectory: directory)
        try await store.add(Self.contact(me: "https://alice.example", name: "Alice"))
        try await store.add(Self.contact(me: "https://alice.example/", name: "Alice Renamed"))

        let loaded = try await store.load()
        #expect(loaded.count == 1)
        #expect(loaded.first?.displayName == "Alice Renamed")
    }

    @Test("update rekeys a contact whose me URL changed")
    func updateRekeys() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactStore(configDirectory: directory)
        var contact = Self.contact(me: "https://old.example")
        try await store.add(contact)

        contact.me = URL(string: "https://new.example")!
        try await store.update(contact)

        let loaded = try await store.load()
        #expect(loaded.count == 1)
        #expect(loaded.first?.me?.absoluteString == "https://new.example")
    }

    @Test("remove deletes by id")
    func removeDeletes() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactStore(configDirectory: directory)
        let contact = Self.contact()
        try await store.add(contact)
        try await store.remove(id: contact.id)

        #expect(try await store.load() == [])
    }

    @Test("throws instead of silently discarding a corrupt file")
    func throwsOnCorruptFile() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("{ not json".utf8).write(
            to: directory.appendingPathComponent(ContactStore.filename))
        let store = ContactStore(configDirectory: directory)

        await #expect(throws: (any Error).self) {
            try await store.load()
        }
    }

    @Test("the allowlist normalizes scheme and trailing slash")
    func allowlistNormalizes() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactStore(configDirectory: directory)
        try await store.add(Self.contact(me: "https://alice.example/"))

        let known = try await store.allowlist()
        #expect(known.contains(normalizedIdentityKey(for: URL(string: "http://alice.example")!)))
    }

    // MARK: - Byte-compatibility with the pre-`CodableFileStore` encoder (#1917)

    private struct LegacyEnvelope: Codable { let contacts: [Contact] }

    @Test("an old-encoder contacts.json round-trips to identical bytes through the migrated store")
    func byteCompatibilityRoundTrip() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent(ContactStore.filename)

        let contact = Self.contact()
        let oldEncoder = JSONEncoder()
        oldEncoder.dateEncodingStrategy = .iso8601
        oldEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let fixtureBytes = try oldEncoder.encode(LegacyEnvelope(contacts: [contact]))
        try fixtureBytes.write(to: fileURL)

        let store = ContactStore(configDirectory: directory)
        let loaded = try await store.load()
        #expect(loaded.count == 1)
        #expect(loaded.first?.id == contact.id)

        // Re-save through the only public write path (update rewrites the whole file) and
        // confirm the migrated store still produces identical bytes for identical content.
        try await store.update(loaded[0])

        let resavedBytes = try Data(contentsOf: fileURL)
        #expect(resavedBytes == fixtureBytes)
    }

    // MARK: - Bluesky accounts (#1237)

    private static let account = ContactAccount(did: "did:plc:ewvi7nxzyoun6zhxrhs64oiz", handle: "alice.example.com")

    @Test("a contact with only a Bluesky account round-trips, and its DID is on the allowlist")
    func accountOnly() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactStore(configDirectory: directory)
        try await store.add(Contact(me: nil, account: Self.account, displayName: "Alice"))
        try await store.add(Self.contact(me: "https://bob.example", name: "Bob"))

        let alice = try #require(try await store.load().first)
        #expect(alice.me == nil)
        #expect(alice.account == Self.account)
        #expect(try await store.allowlist() == [Self.account.did, "bob.example"])
    }

    @Test("a contacts file from before accounts still loads")
    func loadsOlderFile() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactStore(configDirectory: directory)
        try Data("""
            {"contacts": [{"addedDate": "2026-12-01T00:00:00Z", "displayName": "Alice",
              "id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "me": "https://alice.example"}]}
            """.utf8).write(to: await store.fileURL)

        let alice = try #require(try await store.load().first)
        #expect(alice.me?.absoluteString == "https://alice.example")
        #expect(alice.account == nil)
    }

    @Test("adding the same person's account again keeps the website that only the old entry has")
    func addKeepsOtherIdentity() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactStore(configDirectory: directory)
        try await store.add(Contact(me: URL(string: "https://alice.example")!, account: Self.account, displayName: "Alice"))
        // The handle changed since, but it is the same account.
        try await store.add(Contact(
            me: nil, account: ContactAccount(did: Self.account.did, handle: "alice.example.net"), displayName: "Alice B."))

        let loaded = try await store.load()
        #expect(loaded.map(\.displayName) == ["Alice B."])
        #expect(loaded.first?.account?.handle == "alice.example.net")
        #expect(try await store.allowlist() == [Self.account.did, "alice.example"])
    }

    @Test("two contacts with accounts and no website stay two contacts")
    func accountsDoNotCollide() async throws {
        let directory = try Self.makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ContactStore(configDirectory: directory)
        try await store.add(Contact(me: nil, account: Self.account, displayName: "Alice"))
        try await store.add(Contact(
            me: nil, account: ContactAccount(did: "did:plc:ragtjsm2j2vknwkz3zp4oxrd"), displayName: "Bob"))
        #expect(try await store.load().count == 2)
    }
}
