import SwiftUI
import AnglesiteCore

/// The #1171 drift audit + reconcile UI: shows declared `anglesite.json` vs live Cloudflare drift,
/// grouped by how each finding should be resolved (investigation doc §5.5's "app advises" rule —
/// auto-apply unambiguous app-owned drift, ask a consequences-phrased question for contested
/// state, surface untracked records for awareness only). Structurally mirrors `HardenSheetView`'s
/// header/content/footer shape and its plan-preview → apply → re-audit result view.
struct DomainConfigAuditSheetView: View {
    @Bindable var model: DomainConfigAuditModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 400, idealHeight: 540)
    }

    // MARK: - Header

    private var header: some View {
        SheetHeader(title: headerTitle, subtitle: headerSubtitle) {
            statusIcon
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch model.phase {
        case .idle:
            Image(systemName: "arrow.triangle.2.circlepath").font(.title3)
        case .auditing, .reconciling:
            ProgressView().controlSize(.small)
        case .results(let findings, _, _, _):
            Image(systemName: findings.isEmpty ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath.circle.fill")
                .foregroundStyle(findings.isEmpty ? .green : .blue)
                .font(.title3)
        case .succeeded(let result):
            Image(systemName: result.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(result.failedItems.isEmpty ? .green : .yellow)
                .font(.title3)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red).font(.title3)
        }
    }

    private var headerTitle: String {
        switch model.phase {
        case .idle:
            return "Domain Config Audit"
        case .auditing(let domain):
            return "Comparing this site's domain settings to \(domain)…"
        case .results(let findings, _, let domain, _):
            if findings.isEmpty { return "\(domain) matches this site's domain settings" }
            let driftCount = findings.filter(\.isDrift).count
            if driftCount == 0 { return "No drift found for \(domain), but not everything could be checked" }
            return "\(driftCount) drift finding\(driftCount == 1 ? "" : "s") for \(domain)"
        case .reconciling(let domain):
            return "Reconciling \(domain)…"
        case .succeeded(let result):
            if result.failedItems.isEmpty {
                return "\(result.appliedCount) change\(result.appliedCount == 1 ? "" : "s") applied"
            }
            return "\(result.appliedCount) applied, \(result.failedItems.count) failed"
        case .failed(let title, _, _):
            return title
        }
    }

    private var headerSubtitle: String? {
        switch model.phase {
        case .results(let findings, _, _, _):
            guard findings.isEmpty || findings.contains(where: \.isDrift) else { return nil }
            return "Review the drift below. Auto-fixable changes can be applied with one click."
        case .succeeded(let result):
            // A failed re-check shows as a FailureNote above the lists (#2292); the header
            // makes no claim about what is left.
            if result.auditFailure != nil { return nil }
            let findings = result.postAuditFindings.count
            if findings == 0 { return "Post-apply audit: no remaining drift." }
            return "Post-apply audit: \(findings) remaining finding\(findings == 1 ? "" : "s")."
        default:
            return nil
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            idleView
        case .auditing:
            VStack(spacing: 8) {
                ProgressView()
                Text("Comparing this site's address settings with what's live on Cloudflare…")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .results(let findings, let plan, _, _):
            resultsView(findings: findings, plan: plan)
        case .reconciling:
            VStack(spacing: 8) {
                ProgressView()
                Text("Applying reconciliation changes…")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .succeeded(let result):
            succeededView(result)
        case .failed(_, let message, let detail):
            VStack(spacing: 12) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.red).font(.largeTitle)
                Text(message)
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                // The raw error stays under Show Details, never in the message (#2292).
                if let detail { FailureDetailsView(detail: detail).frame(maxWidth: 440) }
                CloudflareSignInPrompt(message: message) { model.runAudit() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var idleView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Check your address settings")
                .font(.headline)
            Text("Compares the address settings this site expects with what's actually live on Cloudflare.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Spacer()
        }
        .padding(16)
    }

    @ViewBuilder
    private func resultsView(findings: [DomainConfigAudit.Finding], plan: DomainConfigReconcilePlan) -> some View {
        if findings.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.largeTitle)
                Text("No drift found.").font(.headline)
                Text("Everything live on Cloudflare matches this site's address settings.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    let autoApply = findings.filter { if case .autoApply = $0.remediation { return true }; return false }
                    let ownerQuestions = findings.filter { if case .ownerQuestion = $0.remediation { return true }; return false }
                    let informational = findings.filter { if case .informational = $0.remediation { return true }; return false }

                    if !autoApply.isEmpty {
                        findingSection(title: "Can be fixed automatically", findings: autoApply, tint: .blue)
                    }
                    if !ownerQuestions.isEmpty {
                        findingSection(title: "Needs your decision", findings: ownerQuestions, tint: .orange)
                    }
                    if !informational.isEmpty {
                        findingSection(title: "For your awareness", findings: informational, tint: .secondary)
                    }
                }
                .padding(16)
            }
        }
    }

    private func findingSection(title: String, findings: [DomainConfigAudit.Finding], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            ForEach(findings) { finding in
                findingRow(finding, tint: tint)
            }
        }
    }

    private func findingRow(_ finding: DomainConfigAudit.Finding, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(finding.title).font(.callout.weight(.medium))
            Text(finding.detail).font(.callout).foregroundStyle(.secondary)
            if case .ownerQuestion(let question) = finding.remediation {
                Text(question).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(tint.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func succeededView(_ result: DomainConfigAuditModel.ReconcileResult) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let auditFailure = result.auditFailure {
                    FailureNote(failure: auditFailure, font: .callout)
                }
                if result.appliedCount > 0 {
                    Label("\(result.appliedCount) change\(result.appliedCount == 1 ? "" : "s") applied successfully.", systemImage: "checkmark.circle.fill")
                        .labelStyle(.status(.success))
                        .font(.callout)
                }

                if !result.failedItems.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Failed").font(.subheadline.weight(.semibold))
                        ForEach(Array(result.failedItems.enumerated()), id: \.offset) { _, item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.description).font(.callout.weight(.medium))
                                FailureNote(failure: item.failure)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.red.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }

                if !result.postAuditFindings.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Remaining drift").font(.subheadline.weight(.semibold))
                        ForEach(result.postAuditFindings) { finding in
                            findingRow(finding, tint: .secondary)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            switch model.phase {
            case .idle:
                Button("Check Domain Config") { model.runAudit() }
                    .buttonStyle(.borderedProminent)
            case .results(_, let plan, _, _) where !plan.isEmpty:
                Button("Apply \(plan.items.count) change\(plan.items.count == 1 ? "" : "s")") {
                    model.reconcile()
                }
                .buttonStyle(.borderedProminent)
            case .failed:
                Button("Try Again") {
                    model.retryFromFailed()
                }
            case .succeeded(let result) where result.auditFailure != nil || !result.failedItems.isEmpty:
                // The failure copy's "try again" needs something to click on this screen
                // (#2447 review): a fresh check brings back what is left as a new plan.
                Button("Check Again") { model.runAudit() }
            default:
                EmptyView()
            }
            Spacer()
            Button("Close") {
                model.dismissSheet()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
