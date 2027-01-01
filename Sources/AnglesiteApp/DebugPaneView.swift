import SwiftUI
import UniformTypeIdentifiers
import AnglesiteCore

/// Live tail of every subprocess line that lands in `LogCenter.shared`.
///
/// Subscribes once per appearance, accumulates into local state, and offers a source filter, a
/// filter for each severity of the console standard, and a free-text search so a developer hunting a bug can isolate the lines that matter.
/// `Pause` freezes the displayed rows (the underlying buffer keeps filling, so nothing is lost);
/// `Save…` and `Copy` export every line that the filters keep, also the lines of a closed group.
struct DebugPaneView: View {
    @State private var lines: [LogCenter.LogLine] = []
    @State private var frozenLines: [LogCenter.LogLine]?  // non-nil while paused: the snapshot to show
    @State private var knownSources: Set<String> = []
    @State private var sourceFilter: String = allSourcesTag
    @State private var severities = Set(ConsoleLevel.Severity.allCases)
    /// The ids of the groups that are closed. A group is open at first, so that it can't hide an error.
    @State private var closedGroups: Set<UInt64> = []
    @State private var searchQuery: String = ""
    @State private var autoScroll: Bool = true
    @State private var subscriberTask: Task<Void, Never>?
    @State private var workerSessions: [WorkersDevSession] = []
    // Column widths grow with the text size, like the text styles in each row (#2296).
    @ScaledMetric(relativeTo: .subheadline) private var timeColumnWidth: CGFloat = 88
    @ScaledMetric(relativeTo: .subheadline) private var sourceColumnWidth: CGFloat = 140
    @State private var workersSubscriberTask: Task<Void, Never>?
    @Bindable private var esiPreviewMode = EsiPreviewMode.shared

    private static let allSourcesTag = "All"
    private let center: LogCenter
    private let workersCenter: WorkersDevStatusCenter

    init(center: LogCenter = .shared, workersCenter: WorkersDevStatusCenter = .shared) {
        self.center = center
        self.workersCenter = workersCenter
    }

    private var isPaused: Bool { frozenLines != nil }

    var body: some View {
        let rows = rows
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                toolbar
                severityFilters
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            serverSection
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { row in
                            view(for: row).id(row.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .background(Color(NSColor.textBackgroundColor))
                .onChange(of: rows.last?.id) { _, newID in
                    guard autoScroll, !isPaused, let newID else { return }
                    withAnimation(.linear(duration: 0.05)) {
                        proxy.scrollTo(newID, anchor: .bottom)
                    }
                }
            }
        }
        .frame(minWidth: 680, minHeight: 400)
        .task { await startStreaming() }
        .task { await streamWorkerSessions() }
        .onDisappear {
            subscriberTask?.cancel()
            workersSubscriberTask?.cancel()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Picker("Source", selection: $sourceFilter) {
                Text("All").tag(Self.allSourcesTag)
                ForEach(Array(knownSources).sorted(), id: \.self) { src in
                    Text(src).tag(src)
                }
            }
            .frame(maxWidth: 200)
            .accessibilityIdentifier(AXID.debugSourceFilter)

            TextField("Search", text: $searchQuery)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 140, maxWidth: 240)
                .accessibilityIdentifier(AXID.debugSearchField)

            Spacer()

            Toggle("Pause", isOn: Binding(
                get: { isPaused },
                set: { frozenLines = $0 ? lines : nil }
            ))
            .toggleStyle(.switch)
            .accessibilityIdentifier(AXID.debugPauseToggle)

            Toggle("Auto-scroll", isOn: $autoScroll)
                .toggleStyle(.switch)
                .disabled(isPaused)
                .accessibilityIdentifier(AXID.debugAutoScrollToggle)

            Button("Clear") {
                lines.removeAll()
                frozenLines = nil
                closedGroups.removeAll()
            }
            .accessibilityIdentifier(AXID.debugClearButton)
            Button("Copy") { copyToClipboard() }
                .accessibilityIdentifier(AXID.debugCopyButton)
            Button("Save…") { saveToFile() }
                .accessibilityIdentifier(AXID.debugSaveButton)
        }
    }

    /// One switch for each severity, most severe first, with the number of lines that it shows or hides.
    private var severityFilters: some View {
        let counts = Dictionary(grouping: matchingLines, by: \.level.severity).mapValues(\.count)
        return HStack(spacing: 8) {
            ForEach(ConsoleLevel.Severity.allCases.reversed(), id: \.self) { severity in
                Toggle(isOn: Binding(
                    get: { severities.contains(severity) },
                    set: { if $0 { severities.insert(severity) } else { severities.remove(severity) } }
                )) {
                    Label {
                        HStack(spacing: 4) {
                            Text(severity.filterTitle)
                            Text(counts[severity, default: 0], format: .number)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: severity.systemImage)
                    }
                }
                .toggleStyle(.button)
                .accessibilityIdentifier(AXID.debugSeverityFilter(severity.rawValue))
            }
        }
    }

    /// Production-behavior controls, distinct from the log-filtering toolbar above. ESI's
    /// Live/Unprocessed toggle is the first control here (see
    /// docs/superpowers/specs/2026-07-13-esi-astro-component-design.md §4a); the Local Workers
    /// rows surface each open site's `cf dev` session (#699,
    /// docs/superpowers/specs/2026-07-30-server-debug-panel-design.md §5).
    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Server").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(AXID.debugServerHeader)
                Picker("ESI Fragments", selection: $esiPreviewMode.unprocessed) {
                    Text("Live").tag(false)
                    Text("Unprocessed (show fallbacks)").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
                Spacer()
            }
            // The design's "Local Workers" block (§5): a labelled group the session rows live in,
            // hidden entirely when there are none so a static-only site's pane is unchanged. The
            // label is a visible subheading *and* an AX heading (#1752) — without it the rows sat
            // unlabelled under the ESI picker, and the Debug window had no headings at all.
            if !workerSessions.isEmpty {
                Text("Local Workers")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(AXID.debugLocalWorkersHeader)
                ForEach(workerSessions) { session in
                    workerRow(session)
                }
            }
        }
    }

    private func workerRow(_ session: WorkersDevSession) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(statusColor(session.status))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)  // the status text carries the meaning
            Text(session.displayName)
                .font(.callout.weight(.medium))
                .accessibilityIdentifier(AXID.debugWorkerName(session.siteID))
            statusText(session.status)
                .font(.callout)
                .accessibilityIdentifier(AXID.debugWorkerStatus(session.siteID))
            if case .running(.some(let url)) = session.status {
                Link(url.absoluteString, destination: url)
                    .font(.system(.callout, design: .monospaced))
                    .accessibilityIdentifier(AXID.debugWorkerURL(session.siteID))
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy local worker URL")
                .accessibilityLabel("Copy local worker URL")
                .accessibilityIdentifier(AXID.debugWorkerCopy(session.siteID))
            }
            if case .failed(let reason) = session.status {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(reason)
                    .accessibilityIdentifier(AXID.debugWorkerFailure(session.siteID))
            }
            Spacer()
        }
        .padding(.leading, 4)
        // One group per session, labelled with the site name, so the status/URL/copy controls
        // read in context instead of as loose siblings of the ESI picker (#1752).
        .accessibilityElement(children: .contain)
        .accessibilityLabel(session.displayName)
        .accessibilityIdentifier(AXID.debugWorkerRow(session.siteID))
    }

    private func statusColor(_ status: WorkersDevStatus) -> Color {
        switch status {
        case .starting: return Color(NSColor.secondaryLabelColor).opacity(0.5)
        case .running: return .green
        case .restarting: return .orange
        case .failed: return .red
        }
    }

    private func statusText(_ status: WorkersDevStatus) -> Text {
        switch status {
        case .starting: return Text("Starting…").foregroundStyle(.secondary)
        case .running: return Text("Running").foregroundStyle(.secondary)
        // The status dot beside this word carries the color; the word stays `.secondary` (#2294).
        case .restarting(let attempt): return Text("Restarting (attempt \(attempt))").foregroundStyle(.secondary)
        case .failed: return Text("Failed").foregroundStyle(.secondary)
        }
    }

    private func view(for row: LogRow) -> some View {
        let line = row.line
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Self.timeFormatter.string(from: line.timestamp))
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: timeColumnWidth, alignment: .leading)
            Text(line.source)
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: sourceColumnWidth, alignment: .leading)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if row.isGroup {
                    groupName(line)
                } else {
                    Image(systemName: line.level.severity.systemImage)
                        .foregroundStyle(line.level.severity.color)
                        .imageScale(.small)
                        .accessibilityLabel(line.level.severity.name)
                    Text(line.text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                    if row.count > 1 {
                        Text("\(row.count) times")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .background(.quaternary, in: .capsule)
                    }
                }
            }
            .padding(.leading, CGFloat(row.depth) * 16)
            Spacer(minLength: 0)
        }
    }

    /// The name of a group, which opens and closes it.
    private func groupName(_ line: LogCenter.LogLine) -> some View {
        let isOpen = !closedGroups.contains(line.id)
        return Button {
            if isOpen { closedGroups.insert(line.id) } else { closedGroups.remove(line.id) }
        } label: {
            Label {
                Text(line.text)
                    .font(.system(.callout, design: .monospaced, weight: .semibold))
            } icon: {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
    }

    /// The lines that the source and the search keep, of every severity.
    private var matchingLines: [LogCenter.LogLine] {
        (frozenLines ?? lines).filtered(
            source: sourceFilter == Self.allSourcesTag ? nil : sourceFilter,
            query: searchQuery
        )
    }

    private var rows: [LogRow] {
        let kept = Set(keptLines.map(\.id))
        return (frozenLines ?? lines).rows(closed: closedGroups) { kept.contains($0.id) }
    }

    /// The lines that every filter keeps, which Copy and Save write.
    private var keptLines: [LogCenter.LogLine] {
        matchingLines.filter { severities.contains($0.level.severity) }
    }

    private func startStreaming() async {
        // Replay buffered history first so opening the pane mid-session shows context.
        let history = await center.snapshot()
        lines = history
        for line in history { knownSources.insert(line.source) }

        let subscription = await center.subscribe()
        let task = Task { @MainActor in
            for await line in subscription.stream {
                if Task.isCancelled { break }
                lines.append(line)
                if lines.count > 5000 { lines.removeFirst(lines.count - 5000) }
                knownSources.insert(line.source)
            }
        }
        subscriberTask = task
        // Wait so the task is cleaned up when this scope ends; never returns under normal use.
        _ = await task.value
    }

    private func streamWorkerSessions() async {
        // subscribe() replays the current snapshot as its first element, so a pane opened
        // mid-session shows existing rows immediately.
        let subscription = await workersCenter.subscribe()
        let task = Task { @MainActor in
            for await sessions in subscription.stream {
                if Task.isCancelled { break }
                workerSessions = sessions
            }
        }
        workersSubscriberTask = task
        _ = await task.value
    }

    private func copyToClipboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(keptLines.exportText(), forType: .string)
    }

    private func saveToFile() {
        let panel = NSSavePanel()
        panel.title = "Save Process Log"
        panel.nameFieldStringValue = "anglesite-\(Self.fileStampFormatter.string(from: Date())).log"
        if #available(macOS 11.0, *) {
            panel.allowedContentTypes = [UTType(filenameExtension: "log") ?? .plainText, .plainText]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? keptLines.exportText().write(to: url, atomically: true, encoding: .utf8)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let fileStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()
}

#Preview {
    DebugPaneView()
}
