import Testing
import Foundation
@testable import AnglesiteCore

/// `anglesite.json`'s `typography` value (#2557): every shape the template's
/// `scripts/typography.ts` accepts must load without failing the document, round-trip as written,
/// and be written back in a shape the template reads the same way the Settings pane shows it.
@Suite("DomainConfig.typography")
struct DomainConfigTypographyTests {
    private typealias Typography = DomainConfig.Typography

    private func tempSourceDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DomainConfigTypographyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func decode(_ json: String) throws -> DomainConfig {
        try JSONDecoder().decode(DomainConfig.self, from: Data(json.utf8))
    }

    private func write(_ json: String, in dir: URL) throws {
        try json.write(to: dir.appendingPathComponent("anglesite.json"), atomically: true, encoding: .utf8)
    }

    /// The file's `typography` value as raw JSON, read without going through `DomainConfig`.
    private func rawTypography(in dir: URL) throws -> Any? {
        let data = try Data(contentsOf: dir.appendingPathComponent("anglesite.json"))
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return raw?["typography"]
    }

    // MARK: Decoding

    @Test("a missing typography key is nil and reads as on with the default rules")
    func missingIsOn() throws {
        let config = try decode(#"{"version":1}"#)
        #expect(config.typography == nil)
        #expect(config.typographyEnabled)
        #expect(config.typographyRuleEnabled("quotes"))
        #expect(!config.typographyRuleEnabled("quote-punctuation"))
    }

    @Test("the bare false shorthand decodes as off")
    func shorthandFalse() throws {
        let config = try decode(#"{"version":1,"typography":false}"#)
        #expect(config.typography == .shorthand(false))
        #expect(!config.typographyEnabled)
    }

    @Test("the bare true shorthand decodes as on")
    func shorthandTrue() throws {
        let config = try decode(#"{"version":1,"typography":true}"#)
        #expect(config.typography == .shorthand(true))
        #expect(config.typographyEnabled)
    }

    @Test("an object without rules decodes its enabled value")
    func objectWithoutRules() throws {
        let config = try decode(#"{"version":1,"typography":{"enabled":false}}"#)
        #expect(config.typography == .settings(enabled: false, rules: nil))
        #expect(!config.typographyEnabled)
    }

    @Test("an object without enabled is on, and its rules override the defaults")
    func objectWithRules() throws {
        let config = try decode(#"{"version":1,"typography":{"rules":{"dashes":false,"quote-punctuation":true}}}"#)
        #expect(config.typography == .settings(enabled: nil, rules: ["dashes": false, "quote-punctuation": true]))
        #expect(config.typographyEnabled)
        #expect(!config.typographyRuleEnabled("dashes"))
        #expect(config.typographyRuleEnabled("quote-punctuation"))
        #expect(config.typographyRuleEnabled("quotes"))
    }

    @Test("an unknown rule name with a boolean value is kept")
    func unknownRuleKept() throws {
        let config = try decode(#"{"version":1,"typography":{"rules":{"future-rule":false}}}"#)
        #expect(config.typography?.rules == ["future-rule": false])
    }

    @Test("a rule whose value isn't a boolean is skipped, not a decoding failure")
    func nonBooleanRuleSkipped() throws {
        let config = try decode(#"{"version":1,"typography":{"rules":{"dashes":"no","quotes":false}}}"#)
        #expect(config.typography?.rules == ["quotes": false])
        #expect(config.typographyRuleEnabled("dashes"))
    }

    @Test("an enabled value that isn't a boolean reads as on, like the template")
    func nonBooleanEnabledReadsAsOn() throws {
        let config = try decode(#"{"version":1,"typography":{"enabled":"no"}}"#)
        #expect(config.typographyEnabled)
    }

    @Test("a typography value of another type reads as nil (on) without failing the document")
    func otherShapesDoNotThrow() throws {
        for value in [#""off""#, "0", "[]", "null"] {
            let config = try decode(#"{"version":1,"domain":{"hostname":"example.com"},"typography":\#(value)}"#)
            #expect(config.typography == nil, "typography: \(value)")
            #expect(config.typographyEnabled)
            #expect(config.domain?.hostname == "example.com", "the rest of the document still loads")
        }
    }

    /// Reads the real `TYPOGRAPHY_RULES` from the in-repo template, so a polytypo bump that adds,
    /// drops or reorders a rule there fails here until `ruleNames` (and the Settings pane's rows
    /// and names) catch up.
    @Test("the Swift rule list matches the template's TYPOGRAPHY_RULES, in order")
    func ruleNamesMatchTemplate() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let scriptURL = repoRoot.appendingPathComponent("Resources/Template/scripts/typography-settings.ts")
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        let templateRules = try #require(
            Self.typographyRules(inScript: script),
            "no TYPOGRAPHY_RULES = [ … ] literal in scripts/typography-settings.ts")
        #expect(!templateRules.isEmpty)
        #expect(Typography.ruleNames == templateRules)
        #expect(Typography.ruleNames.filter { !Typography.defaultValue(forRule: $0) } == ["quote-punctuation"])
    }

    /// The quoted names inside `TYPOGRAPHY_RULES … = [ … ]`, in order; `nil` when the literal
    /// isn't there.
    static func typographyRules(inScript script: String) -> [String]? {
        guard let name = script.range(of: "const TYPOGRAPHY_RULES"),
            let open = script.range(of: "= [", range: name.upperBound..<script.endIndex),
            let close = script.range(of: "]", range: open.upperBound..<script.endIndex)
        else { return nil }
        let body = String(script[open.upperBound..<close.lowerBound])
        let quoted = try! NSRegularExpression(pattern: #"["']([^"']+)["']"#)
        return quoted.matches(in: body, range: NSRange(body.startIndex..., in: body)).compactMap {
            Range($0.range(at: 1), in: body).map { String(body[$0]) }
        }
    }

    // MARK: DomainConfigStore.updateIfReadable

    @Test("updateIfReadable leaves a file that doesn't load untouched")
    func updateIfReadableRefusesUnreadableFile() throws {
        let dir = try tempSourceDir()
        let json = #"{"version":1,"deployTarget":5,"typography":false}"#
        try write(json, in: dir)
        var ran = false

        let result = DomainConfigStore(sourceDirectory: dir).updateIfReadable { config in
            ran = true
            config.typography = .settings(enabled: nil, rules: ["dashes": false])
        }

        #expect(result == .unreadable)
        #expect(!ran)
        let onDisk = try String(contentsOf: dir.appendingPathComponent("anglesite.json"), encoding: .utf8)
        #expect(onDisk == json)
    }

    @Test("updateIfReadable saves over a readable or absent file")
    func updateIfReadableSaves() throws {
        let dir = try tempSourceDir()
        let store = DomainConfigStore(sourceDirectory: dir)
        #expect(store.updateIfReadable { $0.typography = .shorthand(false) } == .saved)
        #expect(try store.load().typography == .shorthand(false))
        #expect(store.updateIfReadable { $0.typography = .settings(enabled: true, rules: nil) } == .saved)
        #expect(try store.load().typography == .settings(enabled: true, rules: nil))
    }

    @Test("updateIfReadable reports a failed save")
    func updateIfReadableSaveFailed() throws {
        let dir = try tempSourceDir()
        try FileManager.default.removeItem(at: dir)
        #expect(DomainConfigStore(sourceDirectory: dir).updateIfReadable { $0.typography = .shorthand(false) } == .saveFailed)
    }

    // MARK: Round trips through DomainConfigStore

    @Test("each shape round-trips through save and load as written", arguments: [
        DomainConfig.Typography.shorthand(false),
        DomainConfig.Typography.shorthand(true),
        DomainConfig.Typography.settings(enabled: false, rules: nil),
        DomainConfig.Typography.settings(enabled: nil, rules: ["dashes": false]),
        DomainConfig.Typography.settings(enabled: true, rules: ["quote-punctuation": true, "future-rule": false]),
    ])
    func roundTrips(_ typography: DomainConfig.Typography) throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DomainConfigStore(sourceDirectory: dir)
        try store.save(DomainConfig(typography: typography))
        #expect(try store.load().typography == typography)
    }

    @Test("the bare false shorthand stays a bare boolean when another section is saved")
    func shorthandSurvivesOtherSaves() throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(#"{"version":1,"typography":false}"#, in: dir)
        DomainConfigStore.update(sourceDirectory: dir) { $0.deployTarget = "cloudflare" }
        #expect(try rawTypography(in: dir) as? Bool == false)
    }

    @Test("a typography value of another type survives a save of another section")
    func otherShapeSurvivesOtherSaves() throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(#"{"version":1,"typography":"off"}"#, in: dir)
        DomainConfigStore.update(sourceDirectory: dir) { $0.deployTarget = "cloudflare" }
        #expect(try rawTypography(in: dir) as? String == "off")
    }

    // MARK: Write-through

    @Test("turning typography on over the false shorthand writes an explicit enabled true")
    func turningOnOverShorthand() throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(#"{"version":1,"typography":false}"#, in: dir)
        let saved = DomainConfigStore.update(sourceDirectory: dir) { config in
            config.typography = (config.typography ?? .settings(enabled: nil, rules: nil)).settingEnabled(true)
        }
        #expect(saved)
        let raw = try rawTypography(in: dir) as? [String: Any]
        #expect(raw?["enabled"] as? Bool == true)
        #expect(try DomainConfigStore(sourceDirectory: dir).load().typographyEnabled)
    }

    @Test("turning typography on over enabled false keeps the rules already set")
    func turningOnKeepsRules() throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(#"{"version":1,"typography":{"enabled":false,"rules":{"dashes":false,"dashes-x":"no"}}}"#, in: dir)
        DomainConfigStore.update(sourceDirectory: dir) { config in
            config.typography = (config.typography ?? .settings(enabled: nil, rules: nil)).settingEnabled(true)
        }
        let raw = try rawTypography(in: dir) as? [String: Any]
        let rules = raw?["rules"] as? [String: Any]
        #expect(raw?["enabled"] as? Bool == true)
        #expect(rules?["dashes"] as? Bool == false)
        #expect(rules?["dashes-x"] as? String == "no", "a value the app can't read is left on disk")
    }

    @Test("switching a rule over the false shorthand keeps typography off")
    func ruleOverShorthandStaysOff() throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(#"{"version":1,"typography":false}"#, in: dir)
        DomainConfigStore.update(sourceDirectory: dir) { config in
            config.typography = (config.typography ?? .settings(enabled: nil, rules: nil))
                .settingRule("dashes", enabled: false)
        }
        let raw = try rawTypography(in: dir) as? [String: Any]
        #expect(raw?["enabled"] as? Bool == false, "an object without enabled would turn typography on")
        #expect((raw?["rules"] as? [String: Any])?["dashes"] as? Bool == false)
        let reloaded = try DomainConfigStore(sourceDirectory: dir).load()
        #expect(!reloaded.typographyEnabled)
        #expect(!reloaded.typographyRuleEnabled("dashes"))
    }

    @Test("switching a rule back to its default writes the default explicitly")
    func ruleBackToDefaultIsExplicit() throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(#"{"version":1,"typography":{"rules":{"dashes":false}}}"#, in: dir)
        DomainConfigStore.update(sourceDirectory: dir) { config in
            config.typography = (config.typography ?? .settings(enabled: nil, rules: nil))
                .settingRule("dashes", enabled: true)
        }
        let raw = try rawTypography(in: dir) as? [String: Any]
        #expect(raw?["enabled"] == nil, "an object that never said enabled still doesn't")
        #expect((raw?["rules"] as? [String: Any])?["dashes"] as? Bool == true)
        #expect(try DomainConfigStore(sourceDirectory: dir).load().typographyRuleEnabled("dashes"))
    }

    @Test("writing typography keeps unknown top-level keys and unknown typography keys")
    func writePreservesUnknownKeys() throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(#"{"version":1,"futureSection":{"a":1},"typography":{"futureField":"x"}}"#, in: dir)
        DomainConfigStore.update(sourceDirectory: dir) { config in
            config.typography = (config.typography ?? .settings(enabled: nil, rules: nil)).settingEnabled(false)
        }
        let data = try Data(contentsOf: dir.appendingPathComponent("anglesite.json"))
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect((raw?["futureSection"] as? [String: Any])?["a"] as? Int == 1)
        let typography = raw?["typography"] as? [String: Any]
        #expect(typography?["futureField"] as? String == "x")
        #expect(typography?["enabled"] as? Bool == false)
    }

    // MARK: Source check (#2557)

    @Test("the source check is off unless sourceCheck is true, and never while typography is off")
    func sourceCheckDecoding() throws {
        #expect(try !decode(#"{"version":1}"#).typographySourceCheckEnabled)
        #expect(try !decode(#"{"version":1,"typography":true}"#).typographySourceCheckEnabled)
        #expect(try !decode(#"{"version":1,"typography":{"rules":{}}}"#).typographySourceCheckEnabled)
        #expect(try !decode(#"{"version":1,"typography":{"sourceCheck":"yes"}}"#).typographySourceCheckEnabled)
        #expect(try !decode(#"{"version":1,"typography":{"enabled":false,"sourceCheck":true}}"#).typographySourceCheckEnabled)
        let on = try decode(#"{"version":1,"typography":{"sourceCheck":true}}"#)
        #expect(on.typography == .settings(enabled: nil, rules: nil, sourceCheck: true))
        #expect(on.typographySourceCheckEnabled)
        #expect(on.typographyEnabled)
    }

    @Test("turning the source check on writes it explicitly and keeps the rest")
    func sourceCheckWrite() throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(#"{"version":1,"typography":{"rules":{"dashes":false}}}"#, in: dir)
        DomainConfigStore.update(sourceDirectory: dir) { config in
            config.typography = (config.typography ?? .settings(enabled: nil, rules: nil)).settingSourceCheck(true)
        }
        let raw = try rawTypography(in: dir) as? [String: Any]
        #expect(raw?["sourceCheck"] as? Bool == true)
        #expect(raw?["enabled"] == nil)
        #expect((raw?["rules"] as? [String: Any])?["dashes"] as? Bool == false)

        // Switching a rule or the whole site afterwards keeps the source check.
        DomainConfigStore.update(sourceDirectory: dir) { config in
            config.typography = config.typography?.settingRule("quotes", enabled: false).settingEnabled(true)
        }
        let loaded = try DomainConfigStore(sourceDirectory: dir).load()
        #expect(loaded.typographySourceCheckEnabled)
        #expect(!loaded.typographyRuleEnabled("quotes"))

        DomainConfigStore.update(sourceDirectory: dir) { config in
            config.typography = config.typography?.settingSourceCheck(false)
        }
        #expect((try rawTypography(in: dir) as? [String: Any])?["sourceCheck"] as? Bool == false)
    }

    @Test("turning the source check on over the false shorthand keeps typography off")
    func sourceCheckOverShorthand() {
        #expect(Typography.shorthand(false).settingSourceCheck(true) == .settings(enabled: false, rules: nil, sourceCheck: true))
        #expect(!Typography.shorthand(false).settingSourceCheck(true).isSourceCheckEnabled)
        #expect(Typography.shorthand(true).settingSourceCheck(true).isSourceCheckEnabled)
    }
}
