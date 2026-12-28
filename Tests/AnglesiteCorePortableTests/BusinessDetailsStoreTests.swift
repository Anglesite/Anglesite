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

    private func text() throws -> String {
        try String(contentsOf: site.appendingPathComponent(BusinessDetailsStore.relativePath), encoding: .utf8)
    }

    private func profile() throws -> [String: Any]? {
        let data = try Data(contentsOf: site.appendingPathComponent(BusinessDetailsStore.relativePath))
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    @Test("a site with no profile has no details, and gets no file for empty ones")
    func noProfile() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        #expect(try store.load() == BusinessDetails())
        #expect(try !store.save(BusinessDetails(name: "  ", hours: ["", " "]), changedFrom: BusinessDetails()))
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent("src").path))
    }

    @Test("the first details make a business profile, without the space around them")
    func firstDetails() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        let details = BusinessDetails(
            name: "Juniper Table ", telephone: " (209) 555-0142", hours: ["Tuesday to Friday, 5 PM to 10 PM", ""])
        #expect(try store.save(details, changedFrom: BusinessDetails()))
        #expect(try store.load() == BusinessDetails(
            name: "Juniper Table", telephone: "(209) 555-0142", hours: ["Tuesday to Friday, 5 PM to 10 PM"]))
        #expect(try text() == """
            {
              "type": "businessProfile",
              "name": "Juniper Table",
              "telephone": "(209) 555-0142",
              "hours": [
                "Tuesday to Friday, 5 PM to 10 PM"
              ]
            }

            """)
        #expect(try !store.save(details, changedFrom: details))
    }

    @Test("a save keeps every key that it doesn't know, and takes out a field that is now empty")
    func otherKeysStay() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        try write(#"{"type": "personalProfile", "name": "Jo", "photo": "/images/jo.jpg", "url": "https://example.com/", "telephone": 2095550142, "links": [{"a": 1}]}"#)
        let loaded = try store.load()
        #expect(loaded == BusinessDetails(name: "Jo", telephone: "2095550142"))
        var details = loaded
        details.telephone = ""
        details.locality = "Stockton"
        #expect(try store.save(details, changedFrom: loaded))
        #expect(try text() == #"{"type": "personalProfile", "name": "Jo", "photo": "/images/jo.jpg", "url": "https://example.com/", "links": [{"a": 1}], "locality": "Stockton"}"#)
    }

    /// The form of a profile that the app made, edited by hand since.
    private static let ownersProfile = """
        {
            "type" : "businessProfile",
            "telephone": "209-555-0142",
            "name": "Juniper \\"J\\" {Table}, [est]",\r
            "description": "",
            "hours": ["Mon", "Tue"],
            "links": { "name": "Not this one", "hours": [1, 2.5e3] },
            "email": "", "url": "https://example.com/",
            "naïve": true
        }
        """

    @Test("a save changes the text of the edited value and nothing else")
    func onlyTheEdit() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        func result(_ edit: (inout BusinessDetails) -> Void) throws -> String {
            try write(Self.ownersProfile)
            let loaded = try store.load()
            var details = loaded
            edit(&details)
            #expect(try store.save(details, changedFrom: loaded))
            return try text()
        }
        let file = Self.ownersProfile
        #expect(try result { $0.telephone = "209-555-0199" } == file.replacingOccurrences(of: "209-555-0142", with: "209-555-0199"))
        #expect(try result { $0.name = "A/B \"C\"" }
            == file.replacingOccurrences(of: #""Juniper \"J\" {Table}, [est]""#, with: #""A/B \"C\"""#))
        #expect(try result { $0.email = "hello@example.com" }
            == file.replacingOccurrences(of: #""email": """#, with: #""email": "hello@example.com""#))
        #expect(try result { $0.telephone = "" }
            == file.replacingOccurrences(of: ",\n    \"telephone\": \"209-555-0142\"", with: ""))
        #expect(try result { $0.locality = "Stockton" }
            == file.replacingOccurrences(of: "true\n}", with: "true,\n    \"locality\": \"Stockton\"\n}"))
        #expect(try result { $0.hours = ["Mon", "Wed"] }
            == file.replacingOccurrences(of: #"["Mon", "Tue"]"#, with: "[\n        \"Mon\",\n        \"Wed\"\n    ]"))
        #expect(try result { $0.hours = [] } == file.replacingOccurrences(of: ",\n    \"hours\": [\"Mon\", \"Tue\"]", with: ""))
    }

    @Test("the first and the only key come out cleanly")
    func removals() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        try write("{\n  \"name\": \"Jo\",\n  \"email\": \"jo@example.com\"\n}\n")
        #expect(try store.save(BusinessDetails(email: "jo@example.com"), changedFrom: BusinessDetails(name: "Jo", email: "jo@example.com")))
        #expect(try text() == "{\n  \"email\": \"jo@example.com\"\n}\n")
        #expect(try store.save(BusinessDetails(), changedFrom: BusinessDetails(email: "jo@example.com")))
        #expect(try store.load() == BusinessDetails())
        #expect(try store.save(BusinessDetails(name: "Jo"), changedFrom: BusinessDetails()))
        #expect(try text() == "{\n  \"name\": \"Jo\"\n}\n")
    }

    @Test("a value that changed on disk since the owner opened Settings stays")
    func changedOnDisk() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        try write(#"{"email": "old@example.com", "telephone": "209-555-0142"}"#)
        let loaded = try store.load()
        try write(#"{"email": "new@example.com", "telephone": "209-555-0142"}"#)
        var details = loaded
        details.telephone = "209-555-0199"
        #expect(try store.save(details, changedFrom: loaded))
        #expect(try text() == #"{"email": "new@example.com", "telephone": "209-555-0199"}"#)
    }

    @Test("a value of a form that the app can't show is reported, and stays when another one changes")
    func unsupportedValues() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        for (value, field) in [
            (#""hours": "Mon-Fri 9-5""#, BusinessDetails.Field.hours), (#""hours": [{"day": "Mon"}]"#, .hours),
            (#""email": ["a@example.com"]"#, .email),
        ] {
            try write("{\(value), \"name\": null}")
            let (details, unsupported) = try store.read()
            #expect(details == BusinessDetails())
            #expect(unsupported == [field])
            #expect(try store.save(BusinessDetails(telephone: "209-555-0142"), changedFrom: details))
            #expect(try text() == "{\(value), \"name\": null, \"telephone\": \"209-555-0142\"}")
        }
    }

    @Test("a phone number and an email address that the publish check can't let pass are found", arguments: [
        ("209-555-0142", true), ("(209) 555-0142", true), ("+1 209.555.0142 ext. 12", true), ("209-555-0142 x12", true),
        ("+44 20 7946 0958", true), ("", true),
        ("209-555-0142 or 209-555-0199", false), ("209-555-0142 209-555-0199", false), ("Text 209-555-0142", false),
        ("209-555-0142, press 2", false), ("209-555-0142 x", false), ("call us", false),
    ])
    func onePhoneNumber(value: String, passes: Bool) {
        #expect(BusinessDetails(telephone: value).unpublishableFields == (passes ? [] : [.telephone]))
    }

    @Test("only one bare email address passes", arguments: [
        ("info@example.com", true), (" info@mail.example.com ", true), ("", true),
        ("info@example.com, events@example.com", false), ("info@example.com events@example.com", false),
        ("Jo <jo@example.com>", false), ("mailto:jo@example.com", false), ("jo", false), ("jo@example", false),
        ("jo@example.com.", false),
    ])
    func oneEmailAddress(value: String, passes: Bool) {
        #expect(BusinessDetails(email: value).unpublishableFields == (passes ? [] : [.email]))
    }

    @Test("a damaged profile is not read as empty, and a save doesn't replace it")
    func damagedProfile() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        for text in ["{ not json", "[]"] {
            try write(text)
            #expect(throws: BusinessDetailsStore.UnreadableProfile.self) { try store.load() }
            #expect(throws: BusinessDetailsStore.UnreadableProfile.self) { try store.save(BusinessDetails(name: "Jo"), changedFrom: BusinessDetails()) }
            #expect(try String(contentsOf: site.appendingPathComponent(BusinessDetailsStore.relativePath), encoding: .utf8) == text)
        }
    }
}
