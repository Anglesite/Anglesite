import SwiftUI

/// What a status message means: the tint of its symbol, and the symbol to use when the call
/// site has none of its own (#2294).
///
/// System colors are for icons and fills, never for text, and status is never color alone: a
/// status message is a symbol plus words, and only the symbol takes the tone's color.
enum StatusTone {
    case danger
    case warning
    case success
    case info

    var color: Color {
        switch self {
        case .danger: .red
        case .warning: .orange
        case .success: .green
        case .info: .blue
        }
    }

    var systemImage: String {
        switch self {
        case .danger: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .success: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        }
    }
}

/// A `Label` style that tints only the icon with a `StatusTone`'s color and leaves the title in
/// the inherited `.primary`/`.secondary` style (#2294).
///
/// Use it in place of `.foregroundStyle(.red)` (or orange, green, blue) on a `Label`:
/// `Label("Saved", systemImage: "checkmark.circle.fill").labelStyle(.status(.success))`.
struct StatusLabelStyle: LabelStyle {
    let tone: StatusTone

    func makeBody(configuration: Configuration) -> some View {
        // The explicit `.titleAndIcon` stops this inner `Label` from resolving back to this
        // style from the environment.
        Label {
            configuration.title
        } icon: {
            configuration.icon.foregroundStyle(tone.color)
        }
        .labelStyle(.titleAndIcon)
    }
}

extension LabelStyle where Self == StatusLabelStyle {
    /// Tints only the icon with `tone`'s color (#2294).
    static func status(_ tone: StatusTone) -> StatusLabelStyle { StatusLabelStyle(tone: tone) }
}

/// A status message (an error, a validation hint) shown as the tone's symbol plus the words,
/// with only the symbol in color (#2294).
///
/// It resolves its title like `Text` and `Label` do: a string literal is a localized key, and a
/// `String` value is shown verbatim.
struct StatusLabel: View {
    private let title: Text
    private let tone: StatusTone
    private let systemImage: String

    /// A localized message. A string literal resolves here, so it goes to the String Catalog.
    init(_ titleKey: LocalizedStringKey, tone: StatusTone, systemImage: String? = nil) {
        self.title = Text(titleKey)
        self.tone = tone
        self.systemImage = systemImage ?? tone.systemImage
    }

    /// A run-time message, such as an error string, shown verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, tone: StatusTone, systemImage: String? = nil) {
        self.title = Text(title)
        self.tone = tone
        self.systemImage = systemImage ?? tone.systemImage
    }

    var body: some View {
        Label {
            title
        } icon: {
            Image(systemName: systemImage)
        }
        .labelStyle(.status(tone))
    }
}
