import Foundation

/// Makes the cookie banner and the install prompt of a site from before January 2027 close.
///
/// Their own `display` was stronger than `hidden`, so neither went away after a visitor's answer
/// (#2994 corrected the template). Both are copies that the site owns (`IntegrationCatalog`), so the
/// correction never reached a site that already had one.
///
/// A copy that is, byte for byte, one that Anglesite shipped becomes the template's current one. A
/// copy that its owner changed stays, and gets only the rule that closes it. One that already has a
/// rule for `[hidden]`, or that is too different to change safely, is left alone. The script that each
/// part loads comes first: a site from before August 17, 2026 doesn't have it, and without it no
/// button works. Where the owner changed the script, the part gets only the rule too, because the
/// template's part needs the template's script: another one doesn't open the preferences.
/// Best-effort, like every step of ``ExistingSiteMigration``.
public enum PopUpPartsRepair {
    /// The two parts.
    public enum Part: String, Sendable, CaseIterable {
        /// The cookie banner with its preferences.
        case consentBanner = "ConsentBanner"
        /// The prompt to put the site on the home screen.
        case installPrompt = "InstallPrompt"

        /// The part's file, relative to `Source/`.
        var componentPath: String { "src/components/\(rawValue).astro" }
        /// Its file in the template.
        var templatePath: String { "integrations/components/\(rawValue).astro" }
        /// The script that it loads, in the site and in the template.
        var scriptPath: String { "public/scripts/\(scriptName)" }

        private var scriptName: String {
            switch self {
            case .consentBanner: "consent-banner.js"
            case .installPrompt: "install-prompt.js"
            }
        }

        /// What the file has when it loads the script. The first version had the script in the page,
        /// where a published site's security policy stops it.
        var loadsScript: String { "src=\"/scripts/\(scriptName)\"" }

        /// SHA-256 of each earlier copy that Anglesite shipped. When a correction must reach existing
        /// sites, add the hash of the copy that it replaces.
        var earlierComponents: Set<String> {
            switch self {
            case .consentBanner: [
                "5558effe549cbe76d9accfa0593fb57737109870bf6a63f238ab88cedd836489",
                "73430efad7f954ea1af11d3e85b4b099175eb84ad10dba48a83015b8a4197a0d",
                "e51700e845ea0680e1801af4292fdfc2c5af536eb1a04439ce7afb6131f1fefd",
            ]
            case .installPrompt: [
                "7dee6d6ae4f550f6fdc8a62cce1d76a61054d85155bdb9f77d59133b578aaa21",
                "cf9b4697791940b5b9309c67ee54535a823a246f15232d38e21364961a8fe101",
                "98f1855ff9389205a0d5414b7beef3117578e1d5264175d69bd250bee9adb064",
            ]
            }
        }

        /// SHA-256 of each earlier copy of the script.
        var earlierScripts: Set<String> {
            switch self {
            case .consentBanner: [
                "6bcb965c14354e450498d9dbee9ac3df0563d09c30851db6190c07248bfafaf4",
                "73132b76bfeb3a60e59f6a2a9df0f613174eca9d668c8e84af5d6b72dbe5ccc3",
            ]
            case .installPrompt: []
            }
        }

        /// The rule that closes a copy that its owner changed.
        var closingRule: String {
            let selector = switch self {
            case .consentBanner: ".consent-banner[hidden],\n  .consent-modal[hidden]"
            case .installPrompt: ".install-prompt[hidden]"
            }
            return "\n  /* The `display` below is stronger than what a browser does for `hidden`. */"
                + "\n  \(selector) {\n    display: none;\n  }"
        }
    }

    /// What one pass did. Every path is relative to `Source/`.
    struct Outcome: Equatable {
        /// The files that were written.
        var changed: [String] = []
        /// The parts that close now and didn't before.
        var closes: [Part] = []
        /// Those of `closes` whose part or script has its owner's changes, which are still there.
        var keptChanges: [Part] = []
        /// The files that are too different to change.
        var left: [String] = []
        /// The files that couldn't be written.
        var failed: [String] = []
    }

    /// Repairs each part that the site whose `Source/` is `sourceDirectory` has. Without the template it
    /// does nothing.
    static func apply(sourceDirectory: URL, templateDirectory: URL?) -> Outcome {
        var outcome = Outcome()
        guard let templateDirectory else { return outcome }
        for part in Part.allCases {
            let file = sourceDirectory.appendingPathComponent(part.componentPath)
            guard let copy = try? String(contentsOf: file, encoding: .utf8),
                  let current = try? String(
                      contentsOf: templateDirectory.appendingPathComponent(part.templatePath), encoding: .utf8),
                  let script = try? String(
                      contentsOf: templateDirectory.appendingPathComponent(part.scriptPath), encoding: .utf8)
            else { continue }

            let isShipped = part.earlierComponents.contains(hash(copy))
            guard isShipped || copy.contains(part.loadsScript) else {
                outcome.left.append(part.componentPath)
                continue
            }
            let scriptBefore: ScriptBefore
            do {
                scriptBefore = try updateScript(of: part, to: script, in: sourceDirectory, outcome: &outcome)
            } catch {
                outcome.failed.append(part.scriptPath)
                continue
            }

            let replaces = isShipped && scriptBefore != .ownersOwn
            // Without the script nothing shows a part again, so the rule alone would hide it for good.
            let corrected = copy.contains(part.loadsScript) ? closing(copy, part) : nil
            guard let repaired = replaces ? current : corrected else {
                outcome.left.append(part.componentPath)
                continue
            }
            guard repaired != copy else {
                if scriptBefore == .missing { outcome.closes.append(part) }
                continue
            }
            do {
                try repaired.write(to: file, atomically: true, encoding: .utf8)
                outcome.changed.append(part.componentPath)
                outcome.closes.append(part)
                if !replaces { outcome.keptChanges.append(part) }
            } catch {
                outcome.failed.append(part.componentPath)
            }
        }
        return outcome
    }

    /// `copy` with the rule that closes it, `copy` itself when it has such a rule, or `nil` when it has no
    /// place for one: the part's own class and exactly one `<style>` are necessary.
    static func closing(_ copy: String, _ part: Part) -> String? {
        if copy.contains("[hidden]") { return copy }
        let pieces = copy.components(separatedBy: "<style")
        guard pieces.count == 2, let end = pieces[1].firstIndex(of: ">"),
              pieces[1].contains(part == .consentBanner ? ".consent-banner" : ".install-prompt") else { return nil }
        return pieces[0] + "<style" + pieces[1][...end] + part.closingRule + pieces[1][pieces[1].index(after: end)...]
    }

    /// The site's copy of a part's script before the repair.
    private enum ScriptBefore { case missing, shipped, ownersOwn }

    /// Writes the script when the site doesn't have it, or has an earlier one that its owner didn't
    /// change.
    private static func updateScript(
        of part: Part, to current: String, in sourceDirectory: URL, outcome: inout Outcome
    ) throws -> ScriptBefore {
        let url = sourceDirectory.appendingPathComponent(part.scriptPath)
        let exists = FileManager.default.fileExists(atPath: url.path)
        if exists {
            guard let copy = try? String(contentsOf: url, encoding: .utf8) else { return .ownersOwn }
            if copy == current { return .shipped }
            guard part.earlierScripts.contains(hash(copy)) else { return .ownersOwn }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try current.write(to: url, atomically: true, encoding: .utf8)
        outcome.changed.append(part.scriptPath)
        return exists ? .shipped : .missing
    }

    private static func hash(_ contents: String) -> String { PortableSHA256.hexDigest(of: Array(contents.utf8)) }
}
