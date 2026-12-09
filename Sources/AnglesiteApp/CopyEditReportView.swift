import SwiftUI
import AppKit
import AnglesiteCore

/// The Review Copy sheet (#465): findings grouped by page, severity-badged. Each pending finding
/// is a `SuggestionCard` (#2318): Use Suggestion / Edit / Dismiss, then Save as Annotation and
/// Copy Rewrite. Nothing changes until the owner accepts, an accept is one ⌘Z step in the
/// window's undo history, and nothing is ever batch-applied.
struct CopyEditReportView: View {
    @Bindable var model: CopyEditReportModel
    @Environment(\.dismiss) private var dismiss
    /// The raw error text the alert's Show Details button opened; non-nil shows the sheet.
    @State private var shownErrorDetail: FailureDetailsItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Review Copy").font(.title2.bold())
                    Spacer()
                    if model.running { ProgressView().controlSize(.small) }
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                // `CopyEditAuditor` requests the PCC tier (#1965): badge the sheet while it's served on-device.
                // Not when Apple Intelligence is unavailable (compile-time or runtime) — that
                // state has its own explanation (`showsModelTierBadge`).
                if model.showsModelTierBadge { ModelTierNoticeView(tier: .privateCloudCompute) }
            }
            .padding()
            Divider()
            content
        }
        .frame(minWidth: 640, minHeight: 480)
        .task { if model.report == nil { await model.run() } }
        // An alert can't hold a disclosure, so its Show Details button opens the raw error in a
        // sheet instead (#2292). The summary never quotes that text.
        .alert(model.errorTitle, isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.dismissError() } })) {
            if let detail = model.errorMessageDetail {
                Button("Show Details") {
                    model.dismissError()
                    // Present on the next main-actor turn, after the alert has started closing:
                    // some macOS releases drop a sheet presented in the same action (#2324 review).
                    Task { @MainActor in shownErrorDetail = FailureDetailsItem(detail: detail) }
                }
            }
            Button("OK", role: .cancel) { model.dismissError() }
        } message: { Text(model.errorMessage ?? "") }
        .sheet(item: $shownErrorDetail) { item in
            FailureDetailsSheet(detail: item.detail)
        }
    }

    @ViewBuilder private var content: some View {
        if model.turnedOff {
            ContentUnavailableView(
                "Assistant Turned Off",
                systemImage: "sparkles",
                description: Text(AssistantSwitch.turnedOffMessage))
        } else if model.unavailable {
            ContentUnavailableView(
                "Apple Intelligence Required",
                systemImage: "cpu",
                description: Text(ContentHelpDialogs.assistantUnavailable(feature: "Copy review")))
        } else if let message = model.report?.unavailableMessage {
            // Runtime unavailability (Apple Intelligence toggled off, on a 6.4+ toolchain) — same
            // explanation surface as the pre-6.4 `model.unavailable` case above.
            ContentUnavailableView(
                "Apple Intelligence Required",
                systemImage: "cpu",
                description: Text(message))
        } else if model.running && model.report == nil {
            VStack(spacing: 8) {
                ProgressView()
                Text("Reviewing your site's copy, page by page…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let report = model.report {
            reportList(report)
        }
    }

    private func reportList(_ report: CopyEditReport) -> some View {
        List {
            if report.findings.isEmpty {
                Text("No copy issues found across \(report.auditedCount) pages — nice work.")
                    .foregroundStyle(.secondary)
            }
            ForEach(groupedRoutes(report), id: \.self) { route in
                Section(route) {
                    ForEach(report.findings.filter { $0.route == route }) { finding in
                        findingRow(finding)
                    }
                }
            }
            if !report.skippedRoutes.isEmpty {
                Section("Not reviewed") {
                    Text(report.skippedRoutes.joined(separator: ", ")).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func findingRow(_ finding: CopyFinding) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                severityBadge(finding.severity)
                Text(finding.category).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.appliedFindingIDs.contains(finding.id) {
                    Label("Applied", systemImage: "checkmark.circle.fill").labelStyle(.status(.success)).font(.caption)
                } else if model.dismissedFindingIDs.contains(finding.id) {
                    Text("Dismissed").foregroundStyle(.secondary).font(.caption)
                }
            }
            if model.isPending(finding) {
                SuggestionCard(
                    label: String(localized: "Suggested rewrite"),
                    source: SuggestionCard.onDeviceSource,
                    detail: String(localized: "\(finding.issue) Replaces “\(finding.excerpt)”."),
                    suggestion: finding.suggestedRewrite,
                    fieldLabel: String(localized: "Rewrite"),
                    canUse: model.canApply(finding),
                    extraActions: [
                        .init(
                            title: String(localized: "Save as Annotation"),
                            isDisabled: model.annotatedFindingIDs.contains(finding.id),
                            perform: { model.saveAsAnnotation(finding) }),
                        .init(title: String(localized: "Copy Rewrite"), perform: {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(finding.suggestedRewrite, forType: .string)
                        }),
                    ],
                    onUse: { model.apply(finding, rewrite: $0) },
                    onDismiss: { model.dismiss(finding) })
            } else {
                Text(finding.issue)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func severityBadge(_ severity: CopyFindingSeverity) -> some View {
        let (label, color): (String, Color) = switch severity {
        case .high: ("High", .red)
        case .medium: ("Medium", .orange)
        case .low: ("Low", .gray)
        }
        return Text(label)
            .font(.caption2.bold())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func groupedRoutes(_ report: CopyEditReport) -> [String] {
        var seen = Set<String>()
        return report.findings.map(\.route).filter { seen.insert($0).inserted }
    }
}
