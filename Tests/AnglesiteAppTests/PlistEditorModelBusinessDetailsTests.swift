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
