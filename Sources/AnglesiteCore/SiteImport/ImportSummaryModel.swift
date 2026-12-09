import Foundation

/// Produces owner-language strings describing an import plan: item counts, problem summary, and
/// skipped-URL summary — never using internal terms ("collection", "frontmatter", "markdown",
/// rung names).
public struct ImportSummaryModel: Sendable, Equatable {
    /// e.g. `["42 blog posts", "6 pages", "3 notes", "310 images"]` — non-zero counts only,
    /// fixed order: blog, pages, notes, photos, bookmarks, replies, likes, then images.
    public var countLines: [String]

    /// e.g. `"3 pages couldn't be brought over cleanly"` — nil when problems is empty.
    public var attentionLine: String?

    /// e.g. `"12 archive pages were left behind (tags, categories)"` — nil when skippedURLs is empty.
    public var skippedLine: String?

    /// e.g. `"2 parts of the import couldn't be saved"` — nil when nothing failed to write. Only
    /// ``init(report:)`` sets it: a plan alone has written nothing (#2292).
    public var notSavedLine: String?

    /// Every problem behind ``attentionLine`` and ``notSavedLine``, one per line, for Show
    /// Details (#2292) — nil when there are none. The messages can hold paths and raw error
    /// text, so they belong here and never in the summary lines.
    public var problemDetail: String?

    /// Creates an import summary from a finished import: the plan's summary, plus the parts
    /// that failed to write (``ImportReport/writeProblems``), which the plan can't know about.
    /// - Parameters:
    ///   - report: The report ``ImportTransform`` returned.
    public init(report: ImportReport) {
        self.init(plan: report.plan)
        let failed = report.writeProblems.count
        if failed > 0 {
            self.notSavedLine = failed == 1
                ? "1 part of the import couldn't be saved"
                : "\(failed) parts of the import couldn't be saved"
        }
        let lines = (report.plan.problems + report.writeProblems).map { "\($0.sourceURL): \($0.message)" }
        self.problemDetail = lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Creates an import summary from a plan.
    /// - Parameters:
    ///   - plan: The import plan to summarize.
    public init(plan: ImportPlan) {
        // Fixed order of count keys to display
        let countOrder = ["blog", "pages", "notes", "photos", "bookmarks", "replies", "likes"]

        var lines: [String] = []

        // Build count lines in fixed order, skipping zero counts
        for key in countOrder {
            if let count = plan.counts[key], count > 0 {
                let displayName = Self.displayName(for: key, count: count)
                lines.append("\(count) \(displayName)")
            }
        }

        // Add images at the end if imageCount > 0
        if plan.imageCount > 0 {
            let displayName = Self.displayName(for: "images", count: plan.imageCount)
            lines.append("\(plan.imageCount) \(displayName)")
        }

        self.countLines = lines

        // Build attention line if there are problems
        if !plan.problems.isEmpty {
            let displayName = Self.displayName(for: "pages", count: plan.problems.count)
            self.attentionLine = "\(plan.problems.count) \(displayName) couldn't be brought over cleanly"
        } else {
            self.attentionLine = nil
        }

        // Build skipped line if there are skipped URLs
        if !plan.skippedURLs.isEmpty {
            let displayName = Self.displayName(for: "archive-page", count: plan.skippedURLs.count)
            let verb = plan.skippedURLs.count == 1 ? "was" : "were"
            self.skippedLine = "\(plan.skippedURLs.count) \(displayName) \(verb) left behind (tags, categories)"
        } else {
            self.skippedLine = nil
        }

        self.notSavedLine = nil
        let problemLines = plan.problems.map { "\($0.sourceURL): \($0.message)" }
        self.problemDetail = problemLines.isEmpty ? nil : problemLines.joined(separator: "\n")
    }

    /// Returns the display name for a category with correct singular/plural.
    private static func displayName(for category: String, count: Int) -> String {
        let singular: String
        switch category {
        case "blog":
            singular = "blog post"
        case "pages":
            singular = "page"
        case "notes":
            singular = "note"
        case "photos":
            singular = "photo"
        case "bookmarks":
            singular = "bookmark"
        case "replies":
            singular = "reply"
        case "likes":
            singular = "like"
        case "images":
            singular = "image"
        case "archive-page":
            singular = "archive page"
        case _:
            singular = "page"
        }

        if count == 1 {
            return singular
        } else {
            // Pluralize: most just add 's', 'reply' → 'replies'
            if category == "replies" {
                return "replies"
            }
            return singular + "s"
        }
    }
}
