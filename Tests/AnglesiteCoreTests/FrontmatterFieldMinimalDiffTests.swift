// Tests/AnglesiteCoreTests/FrontmatterFieldMinimalDiffTests.swift
import Foundation
import Testing
@testable import AnglesiteCore

/// Golden tests for #2362: a frontmatter field edit changes exactly that field's line. Each case
/// edits one field of a hand-formatted file (comments, a blank line, single quotes, an unknown
/// key, a block list) through an app-side writer and asserts the whole result, so a reorder, a
/// re-quoted neighbour or a reflowed body fails here. The edited line itself may switch to the
/// canonical double-quoted form; nothing else may change.
@Suite("Frontmatter field edits are minimal (#2362)")
struct FrontmatterFieldMinimalDiffTests {
    private var review: ContentTypeDescriptor { ContentTypeRegistry().descriptor(id: "review")! }

    private let page = """
        ---
        # Page settings
        title: 'Our hours'
        description: "Open daily."

        layout: ../layouts/Base.astro
        tags:
          - hours
          - visit
        ---

        # Hours

        We open at 9.

        """

    private let reviewSource = """
        ---
        itemReviewed: 'Widget'
        # out of 5
        rating: 5
        publishDate: 2026-01-01T00:00:00.000Z
        syndication: [https://example.social/@me/1]
        ---

        A fine widget.

        """

    /// Indices of the lines that differ between two texts with the same number of lines (the
    /// `git diff --numstat` view of an in-place edit); `nil` when the line count changed.
    private func changedLines(_ before: String, _ after: String) -> [Int]? {
        let a = before.components(separatedBy: "\n")
        let b = after.components(separatedBy: "\n")
        guard a.count == b.count else { return nil }
        return a.indices.filter { a[$0] != b[$0] }
    }

    @Test("PageMetadataEditor: a description edit changes only the description line")
    func pageDescription() {
        let current = PageMetadataEditor.read(page)
        var edited = current
        edited.description = "Open every day."
        let out = PageMetadataEditor.write(edited, into: page)
        #expect(out == page.replacingOccurrences(of: "description: \"Open daily.\"", with: "description: \"Open every day.\""))
        #expect(changedLines(page, out) == [3])
    }

    @Test("PageMetadataEditor: a title edit re-quotes only the title line")
    func pageTitle() {
        var edited = PageMetadataEditor.read(page)
        edited.title = "Opening hours"
        let out = PageMetadataEditor.write(edited, into: page)
        #expect(out == page.replacingOccurrences(of: "title: 'Our hours'", with: "title: \"Opening hours\""))
        #expect(changedLines(page, out) == [2])
    }

    @Test("PageMetadataEditor: a CRLF file keeps its line endings")
    func pageCRLF() {
        let crlf = page.replacingOccurrences(of: "\n", with: "\r\n")
        var edited = PageMetadataEditor.read(crlf)
        edited.description = "Open every day."
        let out = PageMetadataEditor.write(edited, into: crlf)
        #expect(out == crlf.replacingOccurrences(of: "description: \"Open daily.\"", with: "description: \"Open every day.\""))
    }

    @Test("TypedContentEditor: a number edit changes only that line")
    func typedNumber() {
        var values = TypedContentEditor.read(reviewSource, descriptor: review)
        values["rating"] = .number(4)
        let out = TypedContentEditor.write(values, into: reviewSource, descriptor: review)
        #expect(out == reviewSource.replacingOccurrences(of: "rating: 5", with: "rating: 4"))
        #expect(changedLines(reviewSource, out) == [3])
    }

    @Test("TypedContentEditor: a string edit changes only that line")
    func typedString() {
        var values = TypedContentEditor.read(reviewSource, descriptor: review)
        values["itemReviewed"] = .text("Gadget")
        let out = TypedContentEditor.write(values, into: reviewSource, descriptor: review)
        #expect(out == reviewSource.replacingOccurrences(of: "itemReviewed: 'Widget'", with: "itemReviewed: \"Gadget\""))
        #expect(changedLines(reviewSource, out) == [1])
    }
}
