import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// Tests for the Website tab's Typography group (#2557) — automatic typography, persisted to
/// `anglesite.json`'s `typography`. Immediate-persist, like the deploy-target picker.
@Suite("PlistEditorModel typography (#2557)")
@MainActor
struct PlistEditorModelTypographyTests {
    private static let emptyPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict/></plist>
        """

    private func makeModel(
        anglesiteJSON: String? = nil, onTypographyChanged: @escaping () -> Void = {}
    ) throws -> PlistEditorModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlistEditorModelTypographyTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plistURL = directory.appendingPathComponent("Info.plist")
        try Self.emptyPlist.write(to: plistURL, atomically: true, encoding: .utf8)
        if let anglesiteJSON {
            try anglesiteJSON.write(
                to: directory.appendingPathComponent("anglesite.json"), atomically: true, encoding: .utf8)
        }
        return PlistEditorModel(
            file: FileRef(url: plistURL, group: .metadata, name: "Info.plist"),
            websiteTitle: "Test Site", sourceDirectory: directory,
            onTypographyChanged: onTypographyChanged)
    }

    private func reopen(_ model: PlistEditorModel) async -> PlistEditorModel {
        let reopened = PlistEditorModel(
            file: model.file, websiteTitle: "Test Site", sourceDirectory: model.sourceDirectory)
        await reopened.load()
        return reopened
    }

    @Test("a site with no typography setting loads as on with the default rules")
    func undeclaredSiteLoadsAsOn() async throws {
        let model = try makeModel()
        await model.load()
        #expect(model.typographyEnabled)
        #expect(model.typographyRuleEnabled("quotes"))
        #expect(!model.typographyRuleEnabled("quote-punctuation"))
    }

    @Test("a site with the false shorthand loads as off")
    func shorthandFalseLoadsAsOff() async throws {
        let model = try makeModel(anglesiteJSON: #"{"version":1,"typography":false}"#)
        await model.load()
        #expect(!model.typographyEnabled)
    }

    @Test("turning typography off persists and is reflected on the next open")
    func turningOffRoundTrips() async throws {
        let model = try makeModel()
        await model.load()
        model.setTypographyEnabled(false)

        #expect(!model.typographyEnabled)
        #expect(model.typographyError == nil)
        let onDisk = try DomainConfigStore(sourceDirectory: model.sourceDirectory).load()
        #expect(onDisk.typography == .settings(enabled: false, rules: nil))
        let reopened = await reopen(model)
        #expect(!reopened.typographyEnabled)
    }

    @Test("turning typography back on writes enabled true explicitly")
    func turningBackOnIsExplicit() async throws {
        let model = try makeModel(anglesiteJSON: #"{"version":1,"typography":false}"#)
        await model.load()
        model.setTypographyEnabled(true)

        let onDisk = try DomainConfigStore(sourceDirectory: model.sourceDirectory).load()
        #expect(onDisk.typography == .settings(enabled: true, rules: nil))
        #expect(model.typographyEnabled)
        let reopened = await reopen(model)
        #expect(reopened.typographyEnabled)
    }

    @Test("switching a rule persists it, and switching it back writes its default explicitly")
    func ruleRoundTrips() async throws {
        let model = try makeModel()
        await model.load()
        model.setTypographyRule("dashes", enabled: false)
        #expect(!model.typographyRuleEnabled("dashes"))
        let reopened = await reopen(model)
        #expect(!reopened.typographyRuleEnabled("dashes"))

        model.setTypographyRule("dashes", enabled: true)
        let onDisk = try DomainConfigStore(sourceDirectory: model.sourceDirectory).load()
        #expect(onDisk.typography?.rules["dashes"] == true)
        let reopenedAgain = await reopen(model)
        #expect(reopenedAgain.typographyRuleEnabled("dashes"))
    }

    @Test("turning on the off-by-default rule persists")
    func quotePunctuationOptIn() async throws {
        let model = try makeModel()
        await model.load()
        model.setTypographyRule("quote-punctuation", enabled: true)
        let reopened = await reopen(model)
        #expect(reopened.typographyRuleEnabled("quote-punctuation"))
    }

    @Test("a failed write leaves the switch where it was and shows an error")
    func failedWriteShowsError() async throws {
        let model = try makeModel()
        await model.load()
        try FileManager.default.removeItem(at: model.sourceDirectory)

        model.setTypographyEnabled(false)

        #expect(model.typographyEnabled, "the switch snaps back when nothing was saved")
        #expect(model.typographyError != nil)
    }

    @Test("a file that doesn't load locks the group, and a rule change can't turn typography on")
    func unreadableFileRefusesWrites() async throws {
        // Another section's value has the wrong type, so the whole file fails to load and
        // `typography` reads nil (on). Writing a rule over that would replace the `false`.
        let json = #"{"version":1,"deployTarget":5,"typography":false}"#
        let model = try makeModel(anglesiteJSON: json)
        await model.load()
        #expect(model.typographyLoadFailed)
        #expect(model.typographyError != nil)

        model.setTypographyRule("dashes", enabled: false)

        let fileURL = model.sourceDirectory.appendingPathComponent("anglesite.json")
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == json, "nothing was written")
        #expect(model.typographyLoadFailed)
        #expect(model.typographyError != nil)
    }

    @Test("a file that stops loading after the pane opened refuses the write")
    func fileBrokenAfterLoadRefusesWrite() async throws {
        let model = try makeModel(anglesiteJSON: #"{"version":1,"typography":false}"#)
        await model.load()
        #expect(!model.typographyLoadFailed)
        #expect(!model.typographyEnabled)

        let broken = #"{"version":1,"deployTarget":5,"typography":false}"#
        let fileURL = model.sourceDirectory.appendingPathComponent("anglesite.json")
        try broken.write(to: fileURL, atomically: true, encoding: .utf8)
        model.setTypographyRule("dashes", enabled: false)

        #expect(try String(contentsOf: fileURL, encoding: .utf8) == broken, "nothing was written")
        #expect(model.typographyLoadFailed)
        #expect(model.typographyError != nil)
        #expect(!model.typographyEnabled, "the switch still shows what was loaded")
    }

    @Test("each saved change asks for one preview restart; an unchanged value asks for none")
    func savedChangesAskForRestart() async throws {
        var restarts = 0
        let model = try makeModel(onTypographyChanged: { restarts += 1 })
        await model.load()

        model.setTypographyEnabled(false)
        #expect(restarts == 1)
        model.setTypographyEnabled(false)
        #expect(restarts == 1, "nothing was written, so nothing to restart for")
        model.setTypographyEnabled(true)
        model.setTypographyRule("dashes", enabled: false)
        model.setTypographyRule("quote-punctuation", enabled: true)
        #expect(restarts == 4)
    }

    @Test("a failed or refused write asks for no restart")
    func unsavedChangesAskForNoRestart() async throws {
        var restarts = 0
        let failing = try makeModel(onTypographyChanged: { restarts += 1 })
        await failing.load()
        try FileManager.default.removeItem(at: failing.sourceDirectory)
        failing.setTypographyEnabled(false)
        #expect(failing.typographyError != nil)

        let unreadable = try makeModel(
            anglesiteJSON: #"{"version":1,"deployTarget":5,"typography":false}"#,
            onTypographyChanged: { restarts += 1 })
        await unreadable.load()
        unreadable.setTypographyRule("dashes", enabled: false)
        #expect(unreadable.typographyLoadFailed)

        let brokenLater = try makeModel(
            anglesiteJSON: #"{"version":1,"typography":false}"#, onTypographyChanged: { restarts += 1 })
        await brokenLater.load()
        try #"{"version":1,"deployTarget":5,"typography":false}"#.write(
            to: brokenLater.sourceDirectory.appendingPathComponent("anglesite.json"),
            atomically: true, encoding: .utf8)
        brokenLater.setTypographyRule("dashes", enabled: false)
        #expect(brokenLater.typographyLoadFailed)

        #expect(restarts == 0)
    }

    @Test("the rule rows hold every rule the template knows, once")
    func ruleRowsCoverEveryRule() {
        let flattened = PlistEditorModel.typographyRuleRows.flatMap { $0 }
        #expect(flattened.count == DomainConfig.Typography.ruleNames.count)
        #expect(Set(flattened) == Set(DomainConfig.Typography.ruleNames))
    }

    @Test("the source check is off by default, and turning it on persists (#2557)")
    func sourceCheckRoundTrips() async throws {
        let model = try makeModel()
        await model.load()
        #expect(!model.typographySourceCheckEnabled)

        model.setTypographySourceCheck(true)
        #expect(model.typographySourceCheckEnabled)
        #expect(model.typographyError == nil)
        let onDisk = try DomainConfigStore(sourceDirectory: model.sourceDirectory).load()
        #expect(onDisk.typography == .settings(enabled: nil, rules: nil, sourceCheck: true))
        let reopened = await reopen(model)
        #expect(reopened.typographySourceCheckEnabled)

        reopened.setTypographySourceCheck(false)
        let reopenedAgain = await reopen(reopened)
        #expect(!reopenedAgain.typographySourceCheckEnabled)
        #expect(try DomainConfigStore(sourceDirectory: model.sourceDirectory).load().typography?.isSourceCheckEnabled == false)
    }

    @Test("turning typography off reads the source check as off, and keeps it for later")
    func sourceCheckFollowsTypography() async throws {
        let model = try makeModel(anglesiteJSON: #"{"version":1,"typography":{"sourceCheck":true}}"#)
        await model.load()
        #expect(model.typographySourceCheckEnabled)
        model.setTypographyEnabled(false)
        #expect(!model.typographySourceCheckEnabled)
        model.setTypographyEnabled(true)
        #expect(model.typographySourceCheckEnabled)
    }
}
