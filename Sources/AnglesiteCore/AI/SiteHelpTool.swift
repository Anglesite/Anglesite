import Foundation

// Gated on canImport: FoundationModels exists only on Apple platforms (cross-platform port
// design §5).
#if canImport(FoundationModels)
import FoundationModels

/// FoundationModels tool that gives the chat the steps of the help book, with examples for the
/// site's kind (``SiteHelpTopics``). So the model answers "how do I …" with commands that the app
/// has, and doesn't invent them.
public struct SiteHelpTool: Tool, Sendable {
    /// The tool's stable name.
    public static let toolName = "appHelp"
    /// `Tool` conformance — always ``SiteHelpTool/toolName``.
    public let name = SiteHelpTool.toolName
    /// Short, because every tool's text is in the on-device model's small window.
    public let description = "Steps for how the user can do something in this app. Repeat only commands from the result."

    /// The model-supplied question.
    @Generable
    public struct Arguments {
        /// What the owner asked.
        @Guide(description: "What the user wants to do, in the user's words.")
        public var question: String
    }

    private let siteDirectory: URL
    private let book: URL

    /// Binds the tool to a site's `Source/` directory and the app's help book.
    public init(siteDirectory: URL, book: URL) {
        self.siteDirectory = siteDirectory
        self.book = book
    }

    /// The closest topic's steps and example, or the topics that the help has. The search compares words,
    /// so the result tells the model to check that the topic fits.
    public func call(arguments: Arguments) async throws -> String {
        do {
            let help = try SiteHelpTopics.load(forSiteAt: siteDirectory, book: book)
            let answer = help.answer(to: arguments.question)
            guard help.topic(for: arguments.question) != nil else { return answer }
            return "Closest help topic. If it doesn't fit the question, say that the help has no steps for it.\n" + answer
        } catch {
            await LogCenter.shared.append(source: "help", stream: .stderr, text: "couldn't read the help topics: \(error)")
            return "The help can't be read. Tell the user to choose Help ▸ Anglesite Help."
        }
    }
}
#endif
