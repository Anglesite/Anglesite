import AnglesiteCore
import SwiftUI

extension ConsoleLevel.Severity {
    /// The symbol that shows this severity, so that color is never the only sign of it.
    var systemImage: String {
        switch self {
        case .log: "text.bubble"
        case .info: "info.circle"
        case .warn: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }

    var color: Color {
        switch self {
        case .log, .info: .secondary
        case .warn: .orange
        case .error: .red
        }
    }

    /// What VoiceOver says before a line of this severity.
    var name: LocalizedStringKey {
        switch self {
        case .log: "Log"
        case .info: "Info"
        case .warn: "Warning"
        case .error: "Error"
        }
    }

    /// The name of its filter.
    var filterTitle: LocalizedStringKey {
        switch self {
        case .log: "Logs"
        case .info: "Info"
        case .warn: "Warnings"
        case .error: "Errors"
        }
    }
}

/// One line in a log that an owner can open, such as the publish's. Warnings and errors have a
/// symbol; the other lines are only text, because nearly all lines are like that. A line in a group
/// starts further in, as in a terminal.
struct LogLineRow: View {
    let line: LogCenter.LogLine
    /// The groups whose name the log shows, from `namedGroups`.
    let groups: Set<UInt64>
    /// The text to show, when it isn't the line exactly as it was written.
    var text: String?

    private var severity: ConsoleLevel.Severity { line.level.severity }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if severity == .warn || severity == .error {
                Image(systemName: severity.systemImage)
                    .imageScale(.small)
                    .foregroundStyle(severity.color)
                    .accessibilityLabel(severity.name)
            }
            Text(verbatim: text ?? line.text)
                .foregroundStyle(severity == .error ? Color.red : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(line.depth(in: groups)) * 12)
        .accessibilityElement(children: .combine)
    }
}
