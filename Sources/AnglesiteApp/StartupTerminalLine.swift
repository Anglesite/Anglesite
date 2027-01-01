import SwiftUI
import AppKit
import AnglesiteCore

/// The status line of the loading screen: a terminal of one line, with a joke for each phase.
///
/// It has a secret, on purpose with no hint on the screen: under the pointer, or after a click, the
/// log of this start rushes through the same line. ``StartupLogReader`` below it shows the same log to
/// everyone, so VoiceOver and the keyboard have no need for the secret.
struct StartupTerminalLine: View {
    let model: StartupProgressModel

    @State private var quip = ""
    /// The log line on show while the secret is open.
    @State private var logLine: LogCenter.LogLine?
    @State private var isPinned = false
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let quipDwell = Duration.seconds(3)
    private static let logStep = Duration.milliseconds(100)
    /// Slow enough that the line doesn't flicker when the log is busy.
    private static let reducedMotionLogStep = Duration.seconds(1)

    private var showsLog: Bool { isPinned || isHovering }

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: showsLog ? (logLine?.plainText ?? ">") : "> \(quip)")
                .font(TerminalFont.font)
                .lineLimit(1)
                .minimumScaleFactor(showsLog ? 1 : 0.85)
                .truncationMode(.tail)
            cursor
            Spacer(minLength: 0)
        }
        .foregroundStyle(SprayPaint.terminalBlue)
        .shadow(color: SprayPaint.electricBlue, radius: 5)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 30)
        .background(SprayPaint.terminal, in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(SprayPaint.electricBlue.opacity(0.5)))
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .onTapGesture {
            isPinned.toggle()
            // A click also closes the line under a pointer that hasn't left it.
            if !isPinned { isHovering = false }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: model.message.isEmpty ? String(localized: "Ready") : model.message))
        .task(id: model.phase) { await showQuips() }
        .task(id: showsLog) { await playLog() }
    }

    private var cursor: some View {
        TimelineView(.periodic(from: .now, by: 0.6)) { context in
            let isOn = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate / 0.6).isMultiple(of: 2)
            Rectangle()
                .frame(width: 7, height: 14)
                .opacity(isOn ? 1 : 0)
        }
    }

    private func showQuips() async {
        let lines = StartupQuips.lines(for: model.phase).shuffled()
        var next = 0
        while !Task.isCancelled, !lines.isEmpty {
            quip = lines[next % lines.count]
            next += 1
            try? await Task.sleep(for: Self.quipDwell)
        }
    }

    /// Plays the log of this start from its first line, and then follows it. With Reduce Motion, it
    /// shows only the newest line, once a second.
    private func playLog() async {
        logLine = nil
        while showsLog, !Task.isCancelled {
            logLine = reduceMotion ? model.log.last : Self.line(after: logLine, in: model.log)
            try? await Task.sleep(for: reduceMotion ? Self.reducedMotionLogStep : Self.logStep)
        }
    }

    /// The next line to show, or `current` when there is no newer one. It skips lines in a long log, so
    /// that the line reaches the end after a few seconds.
    static func line(after current: LogCenter.LogLine?, in log: [LogCenter.LogLine]) -> LogCenter.LogLine? {
        let rest = current.map { current in log.filter { $0.id > current.id } } ?? log
        return rest.isEmpty ? current : rest[(rest.count - 1) / 20]
    }
}

/// The log of this start, closed at first, with a button to the Debug pane.
struct StartupLogReader: View {
    let model: StartupProgressModel
    var onOpenDebugger: (() -> Void)?
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup("Show Logs", isExpanded: $isExpanded) {
            VStack(alignment: .trailing, spacing: 8) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if model.log.isEmpty {
                            Text("The log has no lines yet.")
                                .foregroundStyle(.secondary)
                        }
                        let groups = model.log.namedGroups
                        ForEach(model.log) { line in
                            LogLineRow(line: line, groups: groups, text: line.plainText)
                        }
                    }
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .padding(10)
                }
                .defaultScrollAnchor(.bottom)
                .frame(height: 140)
                .background(SprayPaint.terminal, in: .rect(cornerRadius: 10))
                if let onOpenDebugger {
                    Button("Open Debugger", action: onOpenDebugger)
                        .buttonStyle(.link)
                        .accessibilityHint("Opens the live log of the preview starting up.")
                }
            }
            .padding(.top, 6)
        }
        .font(.callout)
    }
}

/// Syne Mono, which ships in the app (`Resources/Fonts`). The system's monospaced font draws the
/// characters that it doesn't have, such as box lines, and takes over if the file can't be loaded.
enum TerminalFont {
    static let name = "SyneMono-Regular"
    static let size: CGFloat = 12.5

    static let font: Font = {
        let system = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        guard let syne = NSFont(name: name, size: size) else { return Font(system as CTFont) }
        let descriptor = syne.fontDescriptor.addingAttributes([.cascadeList: [system.fontDescriptor]])
        return Font((NSFont(descriptor: descriptor, size: size) ?? syne) as CTFont)
    }()
}
