import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteIntents

/// `EditIntentDialogs` (#2292): the Add Effect, Add Text Block and Edit Content dialogs switch on
/// a typed failure and never quote the router's or preview server's message.
@Suite struct EditIntentDialogsTests {
    private static let raw = "MCPError.timeout /Users/x/Site.anglesite/Source"
    private static let change = "add Sparkles to Acme"

    private func reply(_ reason: String?, status: EditReply.Status = .failed) -> EditReply {
        EditReply(id: "x", status: status, message: Self.raw, reason: reason)
    }

    @Test("no edit dialog quotes the raw message", arguments: [
        "canceled", "stale", "not-saved", "preview-not-running", "unsupported-op", "unreachable",
        "already-exists", "dynamic-expression", "nests-itself", "invalid-input", "no-match",
    ])
    func editFailedNeverQuotesTheMessage(reason: String) {
        let text = EditIntentDialogs.editFailed(reply(reason), change: Self.change)
        #expect(!text.contains("MCPError"))
        #expect(!text.contains("/Users"))
    }

    @Test("a component that would contain itself gives the reason and no retry (#2625)")
    func nestsItselfHasNoRetry() {
        #expect(EditIntentDialogs.editFailed(reply("nests-itself"), change: Self.change)
            == "Anglesite didn't add Sparkles to Acme, because a component can't contain itself. Nothing was changed.")
    }

    @Test("a lost connection makes no unchanged claim; a refusal does")
    func unchangedClaims() {
        #expect(!EditIntentDialogs.editFailed(reply("unreachable"), change: Self.change).contains("Nothing was changed"))
        #expect(EditIntentDialogs.editFailed(reply("no-match"), change: Self.change)
            == "Anglesite couldn't add Sparkles to Acme. Nothing was changed. Try again.")
    }

    @Test("a set-aside keeps the router's owner message")
    func setAsideKeepsMessage() {
        let setAside = EditReply(id: "x", status: .failed, message: "Your change wasn't saved. A copy is kept.", reason: "set-aside")
        #expect(EditIntentDialogs.editFailed(setAside, change: Self.change) == "Your change wasn't saved. A copy is kept.")
    }

    @Test("a stopped preview reads the same from a fetch error and from a reply")
    func stoppedPreview() {
        let fromModel = EditIntentDialogs.pageUnreadable(PageModelClient.ModelError.notConnected, change: Self.change)
        let fromMCP = EditIntentDialogs.pageUnreadable(MCPClient.MCPError.notInitialized, change: Self.change)
        let fromReply = EditIntentDialogs.editFailed(reply("preview-not-running"), change: Self.change)
        #expect(fromModel == fromMCP)
        #expect(fromModel == fromReply)
        #expect(fromModel.contains("isn't running yet") && fromModel.contains("Nothing was changed"))
    }

    @Test("page fetch errors map to owner copy without the detail")
    func pageUnreadable() {
        let parse = EditIntentDialogs.pageUnreadable(
            PageModelClient.ModelError.toolFailed(reason: "parse-failed", detail: Self.raw), change: Self.change)
        #expect(parse.contains("isn't written in a way Anglesite understands"))
        #expect(!parse.contains("Try again"))
        #expect(!parse.contains("MCPError"))
        let stale = EditIntentDialogs.pageUnreadable(MCPClient.MCPError.staleSidecarProtocol(detail: "old"), change: Self.change)
        #expect(stale.contains("Update Anglesite"))
        let other = EditIntentDialogs.pageUnreadable(MCPClient.MCPError.timeout, change: Self.change)
        #expect(other.contains("couldn't read the page"))
    }

    @Test("an op host error makes no unchanged claim; a conflict asks to try again")
    func opRejected() {
        let host = EditIntentDialogs.opRejected(.hostError, message: Self.raw, change: "add a paragraph to Acme")
        #expect(!host.contains("Nothing was changed"))
        #expect(!host.contains("MCPError"))
        #expect(EditIntentDialogs.opRejected(.versionMismatch, message: Self.raw, change: "add a paragraph to Acme")
            .contains("changed in another app"))
        #expect(EditIntentDialogs.opRejected(.setAside, message: "Kept a copy.", change: "x") == "Kept a copy.")
    }

    @Test("a dry-run that lost the connection says nothing changed, not 'check' (#2471 review)")
    func dryRunUnreachable() {
        let text = EditIntentDialogs.editFailed(reply("unreachable"), change: Self.change, wrote: false)
        #expect(text.contains("Nothing was changed"))
        #expect(!text.contains("check"))
        #expect(!text.contains("MCPError"))
    }
}
