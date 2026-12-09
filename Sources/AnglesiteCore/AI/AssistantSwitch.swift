import Foundation

/// The global assistant switch (#2318, HAX G17), read where every model request starts. Portable
/// and free of FoundationModels so it is tested on every platform; `FoundationModelAssistant`
/// calls ``unavailableReason(settings:)`` before it opens a session.
public enum AssistantSwitch {
    /// Shown wherever a feature explains why the assistant can't help right now.
    public static let turnedOffMessage =
        "The assistant is turned off. To use it, turn on “Use the assistant” in Anglesite Settings › General."

    /// `nil` when the owner allows the assistant, otherwise the reason to show them.
    public static func unavailableReason(settings: AppSettings = .shared) -> String? {
        settings.assistantEnabled ? nil : turnedOffMessage
    }

    /// Whether the owner allows the assistant.
    public static func isOn(settings: AppSettings = .shared) -> Bool {
        settings.assistantEnabled
    }
}
