import Foundation

/// Gives an existing site the template's `.env.schema` (#2374, ``EnvSchemaFile``): the committed,
/// names-only list of the secrets and settings its Worker reads. New sites get it from the
/// scaffold; this is the step of ``ExistingSiteMigration`` that brings it to older ones.
///
/// It isn't an app-owned file (`TemplateScriptsManifest`), because those are restored whenever the
/// site's copy differs, and the owner may keep their own list for [Varlock](https://varlock.dev/).
/// So the app writes it only while it is the app's:
///
/// - **The site has none:** it is created. If the app made one before and it is gone, the owner
///   deleted it, and it stays deleted.
/// - **The copy is still the one the app wrote:** it follows the template. The hash of what the app
///   last wrote is kept with the app-owned files' in ``TemplateScriptsBaseline``.
/// - **Any other copy:** it is the owner's, and is never written.
///
/// A `.gitignore` that names the file is the owner's choice to keep it out of the repo, so the app
/// writes nothing then. Nothing is written either until the site has the template's safety check, since an older one stops a
/// publish on any `.env` file. Best-effort, like every step of ``ExistingSiteMigration``: a file
/// that can't be read or written is left as it was and tried again on the next open.
public enum EnvSchemaMigration {
    /// The safety check that lets a names-only schema through. The template sync brings it.
    private static let safetyCheckPath = "scripts/pre-deploy-check.ts"
    private static let ignoreException = "!/\(EnvSchemaFile.path)"
    private static let ignoreHeader =
        "# The list of the site's secrets holds names only, so it is committed with the site (#2374)."

    /// `contents` (a `.gitignore`) with a line that keeps the root `.env.schema` committed, added
    /// at the end unless one is already in effect. It is added even when no rule here hides the
    /// file, because the owner's own Git settings can hide every `.env` file, and a site's
    /// `.gitignore` wins over those.
    public static func addingIgnoreException(to contents: String) -> String {
        let lines = contents.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        // Git goes by the last matching line, so an exception above a rule that hides the file
        // has no effect.
        let exceptions = [ignoreException, "!\(EnvSchemaFile.path)"]
        if let exception = lines.lastIndex(where: { exceptions.contains($0) }),
           !lines[exception...].contains(where: { hidesSchema($0) }) {
            return contents
        }
        // Appended to the text as it is, so the owner's lines and line endings stay.
        var updated = contents
        if let last = updated.last, !last.isNewline { updated += "\n" }
        if !updated.isEmpty { updated += "\n" }
        return updated + "\(ignoreHeader)\n\(ignoreException)\n"
    }

    /// Whether `contents` (a `.gitignore`) names the schema itself as a file to ignore: the
    /// owner's own choice to keep it out of the repo.
    public static func ignoresSchemaByName(_ contents: String) -> Bool {
        contents.split(whereSeparator: \.isNewline)
            .contains { line in
                ["", "/", "**/"].contains { "\($0)\(EnvSchemaFile.path)" == line.trimmingCharacters(in: .whitespaces) }
            }
    }

    /// Creates or refreshes the schema in the site whose `Source/` is `sourceDirectory`, and
    /// returns the `Source/`-relative paths it wrote, for ``ExistingSiteMigration`` to commit.
    @discardableResult
    public static func apply(sourceDirectory: URL, configDirectory: URL, templateDirectory: URL) -> [String] {
        let path = EnvSchemaFile.path
        func read(_ path: String, in directory: URL) -> String? {
            try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
        }
        guard let template = read(path, in: templateDirectory),
              EnvSchemaFile.firstValueLine(in: template) == nil,
              let safetyCheck = read(safetyCheckPath, in: templateDirectory),
              read(safetyCheckPath, in: sourceDirectory) == safetyCheck
        else { return [] }

        var baseline = TemplateScriptsBaseline.load(from: configDirectory)
        let lastWritten = baseline.files[path]?.baselineHash
        func record() {
            baseline.files[path] = TemplateScriptsBaseline.Entry(baselineHash: VectorMath.stableHash(template))
            try? baseline.save(to: configDirectory)
        }

        if isPresent(path, in: sourceDirectory) {
            // Unreadable: left alone, rather than guessing whose it is.
            guard let site = read(path, in: sourceDirectory) else { return [] }
            let siteHash = VectorMath.stableHash(site)
            if site == template {
                // A new site's copy, on its first open: recorded, so it can follow the template.
                if lastWritten != siteHash { record() }
                return []
            }
            guard lastWritten == siteHash else { return [] }
        } else {
            // The app wrote one before: the owner deleted it.
            guard lastWritten == nil else { return [] }
        }

        var touched: [String] = []
        // Before the schema: committing a file that is ignored would fail the whole migration
        // commit. A site with no `.gitignore` is not given one, as in `DeployStateRelocation`.
        if isPresent(".gitignore", in: sourceDirectory) {
            guard let gitignore = read(".gitignore", in: sourceDirectory),
                  !ignoresSchemaByName(gitignore) else { return [] }
            let updated = addingIgnoreException(to: gitignore)
            if updated != gitignore {
                let url = sourceDirectory.appendingPathComponent(".gitignore")
                guard (try? updated.write(to: url, atomically: true, encoding: .utf8)) != nil else { return [] }
                touched.append(".gitignore")
            }
        }
        let url = sourceDirectory.appendingPathComponent(path)
        guard (try? template.write(to: url, atomically: true, encoding: .utf8)) != nil else { return touched }
        record()
        return touched + [path]
    }

    /// Whether anything is at `path`, a broken symbolic link included.
    private static func isPresent(_ path: String, in directory: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(path).path)) != nil
    }

    /// Whether one `.gitignore` line hides the root `.env.schema`. Rules with a folder in them, or
    /// for folders only, don't. A `[…]` set isn't understood, and counts as not hiding it.
    private static func hidesSchema(_ line: String) -> Bool {
        guard !line.hasPrefix("#"), !line.hasPrefix("!") else { return false }
        let prefix = ["**/", "/"].first { line.hasPrefix($0) } ?? ""
        let pattern = line.dropFirst(prefix.count)
        return !pattern.isEmpty && !pattern.contains("/") && glob(pattern, matches: Substring(EnvSchemaFile.path))
    }

    private static func glob(_ pattern: Substring, matches name: Substring) -> Bool {
        guard let first = pattern.first else { return name.isEmpty }
        if first == "*" {
            return glob(pattern.dropFirst(), matches: name) || (!name.isEmpty && glob(pattern, matches: name.dropFirst()))
        }
        guard let character = name.first, first == "?" || first == character else { return false }
        return glob(pattern.dropFirst(), matches: name.dropFirst())
    }
}
