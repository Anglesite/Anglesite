import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("PlistEditorModel business details")
@MainActor
struct PlistEditorModelBusinessDetailsTests {
    private static let emptyPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict/></plist>
        """

    private func makeModel(profile: String? = nil) throws -> PlistEditorModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlistEditorModelBusinessDetailsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plistURL = directory.appendingPathComponent("Info.plist")
        try Self.emptyPlist.write(to: plistURL, atomically: true, encoding: .utf8)
        if let profile {
            let file = directory.appendingPathComponent(BusinessDetailsStore.relativePath)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try profile.write(to: file, atomically: true, encoding: .utf8)
        }
        return PlistEditorModel(
            file: FileRef(url: plistURL, group: .metadata, name: "Info.plist"),
            websiteTitle: "Test Site", sourceDirectory: directory)
    }

    @Test("a site with no profile shows empty fields, and leaving them empty saves nothing")
    func noProfile() async throws {
        let model = try makeModel()
        await model.load()
        #expect(model.businessDetails == BusinessDetails())
        model.businessHoursText = "\n"
        #expect(!model.isBusinessDetailsDirty)
        #expect(await model.saveBusinessDetails())
        #expect(!FileManager.default.fileExists(
            atPath: model.sourceDirectory.appendingPathComponent(BusinessDetailsStore.relativePath).path))
    }

    @Test("the phone number and the hours save with the other settings")
    func save() async throws {
        let model = try makeModel(profile: #"{"type": "businessProfile", "name": "Juniper Table", "url": "https://example.com/"}"#)
        await model.load()
        #expect(model.businessDetails.name == "Juniper Table")
        model.businessDetails.telephone = "(209) 555-0142"
        model.businessHoursText = "Tuesday to Friday, 5 PM to 10 PM\nSaturday, 4 PM to 11 PM\n"
        #expect(model.isBusinessDetailsDirty)
        #expect(model.hasAnyUnsavedEdits)
        await model.saveAllDirty()
        #expect(!model.hasAnyUnsavedEdits)
        #expect(try BusinessDetailsStore(sourceDirectory: model.sourceDirectory).load() == BusinessDetails(
            name: "Juniper Table", telephone: "(209) 555-0142",
            hours: ["Tuesday to Friday, 5 PM to 10 PM", "Saturday, 4 PM to 11 PM"]))
    }

    private func write(_ profile: String, for model: PlistEditorModel) throws {
        try profile.write(
            to: model.sourceDirectory.appendingPathComponent(BusinessDetailsStore.relativePath),
            atomically: true, encoding: .utf8)
    }

    @Test("a change on disk shows when the window gets the focus, and the owner's edit stays")
    func changedOnDisk() async throws {
        let model = try makeModel(profile: #"{"email": "old@example.com"}"#)
        await model.load()
        model.businessDetails.telephone = "209-555-0142"
        try write(#"{"email": "new@example.com", "telephone": "209-555-0199"}"#, for: model)
        await model.checkExternalChange()
        #expect(model.businessDetails == BusinessDetails(telephone: "209-555-0142", email: "new@example.com"))
        #expect(model.isBusinessDetailsDirty)
    }

    @Test("a save keeps an address that changed on disk, and shows it")
    func changedOnDiskBeforeSave() async throws {
        let model = try makeModel(profile: #"{"email": "old@example.com"}"#)
        await model.load()
        model.businessDetails.telephone = "209-555-0142"
        try write(#"{"email": "new@example.com"}"#, for: model)
        #expect(await model.saveBusinessDetails())
        let expected = BusinessDetails(telephone: "209-555-0142", email: "new@example.com")
        #expect(model.businessDetails == expected)
        #expect(!model.isBusinessDetailsDirty)
        #expect(try BusinessDetailsStore(sourceDirectory: model.sourceDirectory).load() == expected)
    }

    @Test("two phone numbers in one field don't save, and the text stays for the owner to correct")
    func twoNumbers() async throws {
        let model = try makeModel()
        await model.load()
        model.businessDetails.telephone = "209-555-0142 or 209-555-0199"
        #expect(await !model.saveBusinessDetails())
        #expect(model.businessDetailsError != nil)
        #expect(model.isBusinessDetailsDirty)
        model.businessDetails.telephone = "209-555-0142"
        #expect(await model.saveBusinessDetails())
        #expect(model.businessDetailsError == nil)
    }

    @Test("hours that the app can't show are locked, and stay in the file")
    func unsupportedHours() async throws {
        let model = try makeModel(profile: #"{"hours": "Mon-Fri 9-5"}"#)
        await model.load()
        #expect(model.unsupportedBusinessFields == [.hours])
        model.businessDetails.telephone = "209-555-0142"
        #expect(await model.saveBusinessDetails())
        #expect(try String(
            contentsOf: model.sourceDirectory.appendingPathComponent(BusinessDetailsStore.relativePath),
            encoding: .utf8) == #"{"hours": "Mon-Fri 9-5", "telephone": "209-555-0142"}"#)
    }

    @Test("a damaged profile shows an error, and nothing replaces it")
    func damagedProfile() async throws {
        let model = try makeModel(profile: "{ not json")
        await model.load()
        #expect(model.businessDetailsLoadFailed)
        #expect(model.businessDetailsError != nil)
        model.businessDetails.name = "Juniper Table"
        #expect(!model.isBusinessDetailsDirty)
        await model.saveAllDirty()
        #expect(try String(
            contentsOf: model.sourceDirectory.appendingPathComponent(BusinessDetailsStore.relativePath),
            encoding: .utf8) == "{ not json")
    }
}
