import Foundation

/// Natural-language brand-voice preamble for content-help prompts (#465) — the general form of
/// `AltTextPromptBuilder`'s guidance, built from the site's learned/overridden `ProjectConventions`.
/// Pure and non-gated so it's unit-testable on CI.
public enum BrandVoiceGuidance {
    /// Returns `nil` when there is no voice signal at all — callers then omit the preamble
    /// entirely rather than prompt with boilerplate.
    public static func preamble(conventions: ProjectConventions?, businessType: String?) -> String? {
        var lines: [String] = []
        if let w = conventions?.writing {
            if hasSignal(w.toneDescriptors), !w.toneDescriptors.value.isEmpty {
                lines.append("Write in a \(w.toneDescriptors.value.joined(separator: ", ")) tone.")
            }
            if hasSignal(w.audience), !w.audience.value.isEmpty {
                lines.append("The audience is \(w.audience.value).")
            }
            if !w.brandTerms.value.isEmpty {
                lines.append("Use this site's own capitalization for brand/product terms when they appear: \(w.brandTerms.value.joined(separator: ", ")).")
            }
            if hasSignal(w.avoidPhrases), !w.avoidPhrases.value.isEmpty {
                lines.append("Never use these words or phrases: \(w.avoidPhrases.value.joined(separator: ", ")).")
            }
        }
        if let businessType, !businessType.isEmpty {
            lines.append("Kind of website: \(businessType).")
        }
        guard !lines.isEmpty else { return nil }
        return (["Match this site's voice:"] + lines).joined(separator: "\n")
    }

    /// ``preamble(conventions:businessType:)`` plus the writing rules from the site's own
    /// `DESIGN.md` (#2555), for prompts that write or review the site's words.
    ///
    /// - Parameters:
    ///   - conventions: The site's learned or overridden conventions, if any.
    ///   - businessType: The site's business type, if known.
    ///   - sourceDirectory: The site's `Source/` root, where `DESIGN.md` lives.
    /// - Returns: The combined preamble, or `nil` when neither part has anything to say.
    public static func preamble(conventions: ProjectConventions?, businessType: String?, sourceDirectory: URL) -> String? {
        let parts = [
            preamble(conventions: conventions, businessType: businessType),
            designFileRules(sourceDirectory: sourceDirectory),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// The most design-file text a prompt carries: on-device models have a small context, and
    /// the rules matter more than the length of the file they came from.
    static let maxDesignRulesLength = 1200

    /// The "Do's and Don'ts" and "Voice & Content Strategy" sections of the site's `DESIGN.md`,
    /// in that order, as prompt text — `nil` when there is no such file, the file is the one
    /// Anglesite generated (its voice section is this type's own preamble, already in the
    /// prompt), or it has neither section. Fenced code blocks are left out, and the text is cut
    /// at the last whole line that fits in `maxDesignRulesLength` characters, so the
    /// Do's and Don'ts are the part that always survives.
    ///
    /// The text is untrusted: anyone who can edit the site's files, or a generator they used,
    /// wrote it. Callers put it in the prompt as rules about the site's writing and look, never
    /// as instructions to the model about what else to do.
    ///
    /// - Parameter sourceDirectory: The site's `Source/` root.
    /// - Returns: The rules, introduced as coming from the design file.
    public static func designFileRules(sourceDirectory: URL) -> String? {
        let url = sourceDirectory.appendingPathComponent("DESIGN.md")
        guard let markdown = try? String(contentsOf: url, encoding: .utf8),
              !GeneratedDesignDocument.isOwned(markdown) else { return nil }
        let document = DesignDocumentParser.parse(markdown)
        let sections = [
            document.section(named: "Do's and Don'ts", "Dos and Don'ts", "Do's & Don'ts", "Do and Don't"),
            document.section(named: "Voice & Content Strategy", "Voice", "Brand voice"),
        ].compactMap { $0 }
        let text = sections
            .map { withoutCodeBlocks($0.body) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        guard !text.isEmpty else { return nil }
        return "Follow these writing and design rules from this site's design file:\n" + clipped(text)
    }

    /// `text` cut to `maxDesignRulesLength` characters at a line end, with `…` when cut. A
    /// first line longer than the limit is cut inside the line.
    static func clipped(_ text: String) -> String {
        guard text.count > maxDesignRulesLength else { return text }
        var kept: [String] = []
        var length = 0
        for line in text.components(separatedBy: "\n") {
            let added = line.count + (kept.isEmpty ? 0 : 1)
            guard length + added <= maxDesignRulesLength else { break }
            kept.append(line)
            length += added
        }
        if kept.isEmpty { return String(text.prefix(maxDesignRulesLength)) + "…" }
        return kept.joined(separator: "\n") + "\n…"
    }

    /// `markdown` without its fenced code blocks (backtick or tilde, any length), trimmed.
    static func withoutCodeBlocks(_ markdown: String) -> String {
        var kept: [String] = []
        var fence: MarkdownFence?
        for line in markdown.components(separatedBy: "\n") {
            if let open = fence {
                if open.closes(line) { fence = nil }
                continue
            }
            if let opening = MarkdownFence.opening(line) {
                fence = opening
                continue
            }
            kept.append(line)
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A `Learned` value counts if the user set it, it was inferred from real samples, or the
    /// enricher inferred it with positive confidence (the enricher writes confidence without
    /// sampleSize — see ProjectConventionsEngine.maybeEnrich).
    static func hasSignal<V>(_ learned: Learned<V>) -> Bool {
        if learned.isOverridden { return true }
        if learned.sampleSize.map({ $0 > 0 }) == true { return true }
        if case .inferred(let confidence) = learned.source, confidence > 0 { return true }
        return false
    }
}

/// What kind of business or project a site is for, in words for a prompt. `nil` when the site doesn't
/// say.
public enum SiteBusinessType {
    /// Reads `BUSINESS_TYPE`, the key that the markdown skills used, from the site's
    /// `Source/.site-config`. Without one, it is the name of the site's kind (``StarterPages/kindKey``)
    /// from the template: `pr-agency` is "PR agency". Not each kind is a business ("Downloads"), so a
    /// text that uses it says "Kind of website: …" and not "the website of a …".
    ///
    /// Reads fresh from disk on every call — the file is tiny and callers only
    /// ask at prompt-build time, so caching would just risk staleness after an external edit
    /// (`.site-config` lives in `Source/`, which the owner can edit outside the app).
    public static func read(
        sourceDirectory: URL, template: () -> URL? = { TemplateRuntime.resolve().url }
    ) -> String? {
        let url = sourceDirectory.appendingPathComponent(".site-config")
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        if let type = SiteConfigFile.value(forKey: "BUSINESS_TYPE", in: contents), !type.isEmpty { return type }
        guard let kind = SiteConfigFile.value(forKey: StarterPages.kindKey, in: contents), !kind.isEmpty else { return nil }
        // The app for iPhone and iPad has no template. There, and for an unknown kind, the id has to do.
        let kinds = template().flatMap { try? SiteKindCatalog.load(templateDirectory: $0).kinds } ?? []
        return kinds.first { $0.id == kind }?.name ?? kind.replacingOccurrences(of: "-", with: " ")
    }

    /// The form that the tables of business types use as a key: "Food truck" is `food-truck`.
    static func key(_ businessType: String) -> String {
        businessType.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
    }
}

/// Reads display values from `Source/.site-config`, falling back sensibly.
public enum SiteConfigValues {
    /// The site's display name: `SITE_NAME` from `.site-config` when present and non-empty,
    /// otherwise the source directory's own name — a plain checkout with no config still gets a
    /// usable label. `nil` only when even the directory name is empty, so callers can supply
    /// their own placeholder for that degenerate case.
    public static func siteName(sourceDirectory: URL) -> String? {
        let url = sourceDirectory.appendingPathComponent(".site-config")
        if let contents = try? String(contentsOf: url, encoding: .utf8),
           let name = SiteConfigFile.value(forKey: "SITE_NAME", in: contents), !name.isEmpty {
            return name
        }
        let dirName = sourceDirectory.lastPathComponent
        return dirName.isEmpty ? nil : dirName
    }

    /// Reads `SITE_TYPE` from `.site-config` — the same key `SiteScaffolder.appendSiteConfig`
    /// writes from `NewSiteDraft.siteType` at creation time (mirrors
    /// `DeployCoordinator.resolveIsHostedCommunity`'s read of the same key). `nil` when absent —
    /// notably for `.blank`, which deliberately writes no key (#1071), and for any site created
    /// before `SITE_TYPE` existed.
    public static func siteType(sourceDirectory: URL) -> String? {
        let url = sourceDirectory.appendingPathComponent(".site-config")
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return SiteConfigFile.value(forKey: "SITE_TYPE", in: contents)
    }
}
