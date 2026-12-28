import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Business details in the site's profile")
struct BusinessDetailsStoreTests {
    private let site = FileManager.default.temporaryDirectory
        .appendingPathComponent("BusinessDetailsStoreTests-\(UUID().uuidString)", isDirectory: true)

    private var store: BusinessDetailsStore { BusinessDetailsStore(sourceDirectory: site) }

    private func write(_ text: String) throws {
        let file = site.appendingPathComponent(BusinessDetailsStore.relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func profile() throws -> [String: Any]? {
        let data = try Data(contentsOf: site.appendingPathComponent(BusinessDetailsStore.relativePath))
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    @Test("a site with no profile has no details, and gets no file for empty ones")
    func noProfile() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        #expect(try store.load() == BusinessDetails())
        #expect(try !store.save(BusinessDetails(name: "  ", hours: ["", " "])))
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent("src").path))
    }

    @Test("the first details make a business profile, without the space around them")
    func firstDetails() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        let details = BusinessDetails(
            name: "Juniper Table ", telephone: " (209) 555-0142", hours: ["Tuesday to Friday, 5 PM to 10 PM", ""])
        #expect(try store.save(details))
        #expect(try store.load() == BusinessDetails(
            name: "Juniper Table", telephone: "(209) 555-0142", hours: ["Tuesday to Friday, 5 PM to 10 PM"]))
        let saved = try #require(try profile())
        #expect(Set(saved.keys) == ["type", "name", "telephone", "hours"])
        #expect(saved["type"] as? String == "businessProfile")
        #expect(try !store.save(details))
    }

    @Test("a save keeps every key that it doesn't know, and takes out a field that is now empty")
    func otherKeysStay() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        try write(#"{"type": "personalProfile", "name": "Jo", "photo": "/images/jo.jpg", "url": "https://example.com/", "telephone": 2095550142, "links": [{"a": 1}]}"#)
        var details = try store.load()
        #expect(details == BusinessDetails(name: "Jo", telephone: "2095550142"))
        details.telephone = ""
        details.locality = "Stockton"
        #expect(try store.save(details))
        let saved = try #require(try profile())
        #expect(Set(saved.keys) == ["type", "name", "photo", "url", "links", "locality"])
        #expect(saved["type"] as? String == "personalProfile")
        #expect(saved["photo"] as? String == "/images/jo.jpg")
        let text = try String(contentsOf: site.appendingPathComponent(BusinessDetailsStore.relativePath), encoding: .utf8)
        #expect(text.contains("https://example.com/"))
        #expect(text.hasSuffix("}\n"))
    }

    @Test("a damaged profile is not read as empty, and a save doesn't replace it")
    func damagedProfile() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        for text in ["{ not json", "[]"] {
            try write(text)
            #expect(throws: BusinessDetailsStore.UnreadableProfile.self) { try store.load() }
            #expect(throws: BusinessDetailsStore.UnreadableProfile.self) { try store.save(BusinessDetails(name: "Jo")) }
            #expect(try String(contentsOf: site.appendingPathComponent(BusinessDetailsStore.relativePath), encoding: .utf8) == text)
        }
    }
}
