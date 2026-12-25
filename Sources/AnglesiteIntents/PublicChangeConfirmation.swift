import AppIntents

/// Words that every question about a change on the public website shares (#2755).
///
/// An open site starts to publish a few seconds after a change in `Source/` (#357), with no
/// question of its own. So the intent's question is the last one before visitors see the change,
/// and it has to say so.
public enum PublicChangeDialogs {
    /// The sentence that follows the question. It names no time, because a site that is closed,
    /// paused or offline publishes later.
    public static let visitorsWillSee = "Visitors will see this as soon as your site publishes."

    /// `question` with ``visitorsWillSee`` after it.
    public static func ask(_ question: String) -> String {
        "\(question) \(visitorsWillSee)"
    }

    /// Cuts text that comes from the owner or from a web page, so that Siri doesn't read a
    /// paragraph and one value can't push the rest of the question out of sight.
    static func clip(_ text: String, to limit: Int = 60) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "\u{2026}"
    }

    /// Like ``clip(_:to:)``, but keeps the end. The end of a host name says whose site it is, so
    /// `harborbakery.com.<long label>.example.net` must not show as `harborbakery.com.…`.
    static func clipHost(_ host: String, to limit: Int = 60) -> String {
        host.count <= limit ? host : "\u{2026}" + String(host.suffix(limit))
    }
}

extension AppIntent {
    /// Asks the owner before the intent writes anything. If the owner says no, the real question
    /// throws, so the code after it never runs.
    ///
    /// - Parameters:
    ///   - question: What to ask.
    ///   - underTest: `true` when the intent runs on a test's fake service. There is no Siri or
    ///     Shortcuts to ask then, so the change goes ahead unless the test binds
    ///     ``ConfirmationOverride``.
    /// - Returns: `false` only when a test answers with ``ConfirmationDecision/decline``.
    func ownerConfirms(_ question: String, underTest: Bool) async throws -> Bool {
        switch ConfirmationOverride.scoped {
        case .confirm: return true
        case .decline: return false
        case nil:
            if !underTest {
                try await requestConfirmation(dialog: IntentDialog(stringLiteral: question))
            }
            return true
        }
    }
}
