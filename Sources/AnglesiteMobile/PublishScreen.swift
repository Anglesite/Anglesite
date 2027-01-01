import SwiftUI
import AnglesiteCore
import AnglesiteIOS

/// The publish sheet of an "Edit Site" session (#1432). The owner starts the publish here and the
/// Mac does it, so this only shows what the Mac says: the step, the outcome, and the output.
/// Closing the sheet doesn't stop a publish; Stop does, while nothing has gone online.
struct PublishScreen: View {
    let model: PublishSessionModel
    let siteDisplayName: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section { status }
                if case .notPublished(_, let findings) = model.phase, !findings.isEmpty {
                    Section("What to Fix") {
                        ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in
                            FindingRow(finding: finding)
                        }
                    }
                }
                if !model.log.isEmpty {
                    Section {
                        NavigationLink("Show Output") { PublishOutputScreen(model: model) }
                    }
                }
            }
            .navigationTitle(Text(verbatim: siteDisplayName))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .onChange(of: model.phase) { _, phase in
            AccessibilityNotification.Announcement(title(for: phase)).post()
        }
    }

    @ViewBuilder
    private var status: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if model.isBusy { ProgressView() }
                Text(verbatim: title(for: model.phase)).font(.headline)
            }
            if let detail = detail(for: model.phase) {
                Text(verbatim: detail).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)

        switch model.phase {
        case .idle, .stopped, .notPublished, .unconfirmed, .connectionLost:
            Button("Publish Site") { Task { await model.publish() } }
        case .running, .stopping:
            Button("Stop", role: .cancel) { Task { await model.stop() } }
                .disabled(!model.canStop)
        case .needsAnswer:
            Button("Publish and Replace") { Task { await model.confirm() } }
        case .published(let address):
            Link("Open Site", destination: address)
        }
    }

    private func title(for phase: PublishSessionModel.Phase) -> String {
        switch phase {
        case .idle: String(localized: "Ready to publish")
        case .running(let step): step.map(title(for:)) ?? String(localized: "Asking your Mac to publish…")
        case .stopping: String(localized: "Stopping…")
        case .needsAnswer: String(localized: "Replace the earlier version?")
        case .published: String(localized: "Your site is published")
        case .stopped: String(localized: "Publishing stopped")
        case .notPublished: String(localized: "Your site wasn't published")
        case .unconfirmed: String(localized: "Your Mac couldn't confirm the publish")
        case .connectionLost: String(localized: "The connection to your Mac was lost")
        }
    }

    private func title(for step: DeployPanelProgress.Step) -> String {
        let name = switch step.kind {
        case .preparingPages: String(localized: "Preparing your pages")
        case .checkingSite: String(localized: "Checking your site for problems")
        case .puttingOnline: String(localized: "Putting your site online")
        case .finishingUp: String(localized: "Finishing up")
        case .notifyingOtherSites: String(localized: "Telling other sites about your changes")
        }
        return String(localized: "Step \(step.number) of \(step.total): \(name)")
    }

    private func detail(for phase: PublishSessionModel.Phase) -> String? {
        switch phase {
        case .idle: String(localized: "Your Mac builds the site, checks it, and puts it online.")
        case .running, .stopping: nil
        case .needsAnswer(let question): question
        case .published(let address): address.absoluteString
        case .stopped: String(localized: "Your site online didn't change.")
        case .notPublished(let reason, _), .unconfirmed(let reason): reason
        case .connectionLost:
            String(localized: "Your Mac goes on with the publish. Look at your site in a few minutes before you publish again.")
        }
    }
}

private struct FindingRow: View {
    let finding: RemotePublishFinding

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: finding.message)
            if let file = finding.file {
                Text(verbatim: file).font(.footnote.monospaced()).foregroundStyle(.secondary)
            }
            if let remediation = finding.remediation {
                Text(verbatim: remediation).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One line of the output. Warnings and errors have a symbol, so that color isn't their only sign.
private struct OutputRow: View {
    let line: PublishSessionModel.LogLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            switch line.level.severity {
            case .error:
                Image(systemName: "xmark.octagon").foregroundStyle(.red).accessibilityLabel("Error")
            case .warn:
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityLabel("Warning")
            case .log, .info:
                EmptyView()
            }
            Text(verbatim: line.text)
                .foregroundStyle(line.level.severity == .error ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.footnote.monospaced())
        .accessibilityElement(children: .combine)
    }
}

/// The publish's own output, exactly as the Mac wrote it.
private struct PublishOutputScreen: View {
    let model: PublishSessionModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(model.log) { line in
                    OutputRow(line: line)
                }
            }
            .padding()
        }
        .textSelection(.enabled)
        .defaultScrollAnchor(.bottom)
        .navigationTitle("Output")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: model.log.map(\.text).joined(separator: "\n"))
            }
        }
    }
}
