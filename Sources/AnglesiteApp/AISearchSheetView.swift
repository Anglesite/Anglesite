import SwiftUI
import AnglesiteCore

struct AISearchSheetView: View {
    @Bindable var model: AISearchModel
    let sourceDirectory: URL

    private static let pricingURL = URL(string: "https://developers.cloudflare.com/ai-search/platform/limits-pricing/")!

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(minWidth: 540, idealWidth: 620, minHeight: 440, idealHeight: 520)
    }

    // MARK: - Header

    private var header: some View {
        SheetHeader(title: headerTitle) {
            statusIcon
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch model.phase {
        case .idle:
            Image(systemName: "text.magnifyingglass").font(.title3)
        case .resolvingZone, .provisioning:
            ProgressView().controlSize(.small)
        case .blockedByPolicy:
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange).font(.title3)
        case .awaitingCostConfirmation:
            Image(systemName: "dollarsign.circle").foregroundStyle(.blue).font(.title3)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red).font(.title3)
        }
    }

    private var headerTitle: String {
        switch model.phase {
        case .idle: return "Set Up AI Search"
        case .resolvingZone(let domain): return "Checking \(domain)…"
        case .blockedByPolicy: return "Blocked by AI usage policy"
        case .awaitingCostConfirmation(let domain, _): return "Enable AI Search for \(domain)?"
        case .provisioning(let domain): return "Provisioning AI Search for \(domain)…"
        case .succeeded: return "AI Search instance created"
        case .failed: return "AI Search setup failed"
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            Form {
                TextField("Domain", text: $model.domainInput, prompt: Text("example.com"))
                    .textContentType(.URL)
            }
            .padding()
        case .resolvingZone, .provisioning:
            ProgressView()
        case .blockedByPolicy(let reason):
            VStack(alignment: .leading, spacing: 8) {
                Text(reason)
                Text("Open Content Licensing settings to review this site's AI usage policy.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding()
        case .awaitingCostConfirmation:
            VStack(alignment: .leading, spacing: 8) {
                Text("The cost of AI Search depends on how many questions readers ask and how much content your site has.")
                // Prices read on 2026-12-22. Billing started on 2026-12-01, so read the page again
                // before you change these lines.
                Text("Free each month for your Cloudflare account: 1,000 questions from readers, 10 GB of storage, and 5 million tokens (small pieces of text) to read your pages.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("After that, Cloudflare bills your account: $0.75 for each 1,000 questions, $2 a month for each GB stored, and $0.75 for each million tokens. The AI models that write the answers are billed separately, after a free amount each day.")
                    .font(.callout).foregroundStyle(.secondary)
                Link("See Cloudflare's current prices", destination: Self.pricingURL)
                    .font(.callout)
                BudgetAlertNote()
                Text("Your site's existing search (Pagefind) keeps working for free either way — AI Search's conversational answers are an opt-in upgrade above it, not a replacement.")
                    .font(.callout).foregroundStyle(.secondary)
                Divider()
                    .padding(.vertical, 4)
                Toggle("Let AI assistants search this site", isOn: $model.enableSearchForAgents)
                Text("Adds a search address at /.well-known/search using your site's own text, not AI-written answers. All indexed pages become searchable by everyone. Uses the same Cloudflare allowance above.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding()
        case .succeeded(let result):
            VStack(alignment: .leading, spacing: 8) {
                Text("Instance \"\(result.instance.name)\" is provisioned.")
                if result.searchForAgentsEnabled {
                    Label("AI assistants can now search this site at /.well-known/search.", systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                } else if let warning = result.searchForAgentsWarning {
                    StatusLabel(warning, tone: .warning)
                        .font(.callout)
                }
                if let warning = result.crawlerWarning {
                    StatusLabel(warning, tone: .warning)
                        .font(.callout)
                }
                Text("Optional: for conversational answers on your site, you can also enable NLWeb Worker in the Cloudflare dashboard.")
                    .font(.callout).foregroundStyle(.secondary)
                Link("Open AI Search instance settings", destination: result.dashboardURL)
                    .font(.callout)
            }
            .padding()
        case .failed(let reason, let detail):
            VStack(alignment: .leading, spacing: 8) {
                Text(reason).foregroundStyle(.secondary)
                if let detail { FailureDetailsView(detail: detail) }
                CloudflareSignInPrompt(message: reason) {
                    model.checkPolicyAndResolveZone(sourceDirectory: sourceDirectory)
                }
            }
            .padding()
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Spacer()
            switch model.phase {
            case .idle:
                Button("Cancel") { model.dismissSheet() }
                Button("Continue") { model.checkPolicyAndResolveZone(sourceDirectory: sourceDirectory) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.domainInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            case .awaitingCostConfirmation:
                Button("Cancel") { model.dismissSheet() }
                Button("Enable AI Search") { model.confirmCost() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            case .succeeded, .blockedByPolicy, .failed:
                Button("Done") { model.dismissSheet() }
                    .keyboardShortcut(.defaultAction)
            case .resolvingZone, .provisioning:
                Button("Cancel") { model.dismissSheet() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
