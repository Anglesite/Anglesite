import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// Insert ▸ Image… failure copy (#2292): each summary says what happened and the next step, and
/// the raw reason — a file path, an embedder error, the edit router's message — stays in
/// `detail`, behind the alert's Show Details button.
@Suite struct InsertImageFailureTests {
    @Test("an unreadable file keeps its path under Show Details only")
    func unreadable() {
        let error = CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: "/Users/owner/Pictures/cat.png"])

        let failure = InsertImageFailure.unreadable(error)

        #expect(failure.summary == "Anglesite couldn't open that image file. Your page is unchanged. Choose the image again, or pick a different file.")
        #expect(!failure.summary.contains("/Users/"))
        #expect(failure.detail != nil)
    }

    @Test("a license that can't be embedded names the license checkbox to uncheck")
    func licenseNotEmbedded() {
        let failure = InsertImageFailure.licenseNotEmbedded(CocoaError(.fileWriteUnknown))

        #expect(failure.summary == "Anglesite couldn't add the license to that image. Your page is unchanged. Uncheck “Embed a license in this file” and insert the image again, or pick a different image.")
        #expect(failure.detail != nil)
    }

    /// The router may have copied the image before the page edit failed, so this summary makes
    /// no "unchanged" promise.
    @Test("a refused insert keeps the router's message under Show Details and promises nothing")
    func notApplied() {
        let reply = EditReply(id: "1", status: .failed, message: "insert-image: no <main> landmark in src/pages/index.astro")

        let failure = InsertImageFailure.notApplied(reply)

        #expect(failure.summary == "Anglesite couldn't add the image to this page. Try again.")
        #expect(failure.detail == "failed: insert-image: no <main> landmark in src/pages/index.astro")
    }

    @Test("a refused insert with no message still has a detail")
    func notAppliedWithoutMessage() {
        let failure = InsertImageFailure.notApplied(EditReply(id: "1", status: .ambiguous, message: nil))

        #expect(failure.detail == "ambiguous: no reason given")
    }

    @Test("an image with the extension of another kind is sent with its own, and any other name stays")
    func fileName() {
        let photo = URL(fileURLWithPath: "/tmp/My photo.png")

        #expect(InsertCommands.fileName(of: photo, claimedType: "image/png", type: "image/jpeg") == "My photo.jpeg")
        #expect(InsertCommands.fileName(of: photo, claimedType: "image/png", type: "image/png") == "My photo.png")
        #expect(InsertCommands.fileName(
            of: URL(fileURLWithPath: "/tmp/photo"), claimedType: nil, type: "image/webp") == "photo.webp")
    }
}
