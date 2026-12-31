import SwiftUI
import AppKit
import AnglesiteCore

struct DomainSheetView: View {
    @Bindable var model: DomainModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 420, idealHeight: 540)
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
            Image(systemName: "globe").font(.title3)
        case .resolvingZone, .applying:
            ProgressView().controlSize(.small)
        case .loaded, .addingRecord, .confirmingDelete:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red).font(.title3)
        }
    }

    private var headerTitle: String {
        switch model.phase {
        case .idle:
            return "Manage Domain"
        case .resolvingZone(let domain):
            return "Reading DNS records for \(domain)…"
        case .loaded(let records, let domain):
            return "\(records.count) DNS record\(records.count == 1 ? "" : "s") for \(domain)"
        case .addingRecord(_, _, let domain):
            return "Add a DNS record to \(domain)"
        case .confirmingDelete(_, _, let domain):
            return "Delete this record from \(domain)?"
        case .applying(let domain):
            return "Updating \(domain)…"
        case .failed:
            // The body says which step failed: reading, adding or deleting (#2292).
            return "Couldn't finish"
        }
    }

    private var headerSubtitle: String? {
        switch model.phase {
        case .addingRecord(let draft, _, _):
            switch draft.context {
            case .bluesky:
                return "Paste the DID Bluesky showed you (starts with \"did=did:plc:\")."
            case .google:
                return "Paste the exact record Google's verification page gave you."
            case .generic:
                return nil
            }
        default:
            return nil
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            domainInputForm
        case .resolvingZone:
            progressView("Finding your address and reading its settings…")
        case .loaded:
            recordList
        case .addingRecord(let draft, _, _):
            addRecordForm(draft)
        case .confirmingDelete(let record, _, _):
            deleteConfirmation(record)
        case .applying:
            progressView("Updating DNS records…")
        case .failed(let failure):
            VStack(spacing: 12) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red).font(.largeTitle)
                Text(failure.summary).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 420)
                if let detail = failure.detail {
                    FailureDetailsView(detail: detail).frame(maxWidth: 420)
                }
                CloudflareSignInPrompt(message: failure.summary) { model.resolveAndLoad() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func progressView(_ text: String) -> some View {
        VStack(spacing: 8) {
            ProgressView()
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var domainInputForm: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "globe").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Enter the address to manage").font(.headline)
            Text("The address must be in your Cloudflare account. If Anglesite can't read it, sign in to Cloudflare again in Settings ▸ Hosting.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 400)
            // Outside a Form, a hidden label never reaches the AX tree (verified by attribute
            // dump, #1734) — the explicit label is what VoiceOver announces.
            TextField("Domain", text: $model.domainInput, prompt: Text("example.com"))
                .labelsHidden()
                .accessibilityLabel("Domain")
                .textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                .onSubmit { model.resolveAndLoad() }
            Spacer()
        }
        .padding(16)
    }

    private var recordList: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    model.useAsBlueskyHandle()
                } label: {
                    Label("Use this domain as your Bluesky handle", systemImage: "at")
                }
                .help("Proves to Bluesky that this address is yours.")
                .disabled(model.isRunning)
                Button {
                    model.beginAddRecord(context: .google)
                } label: {
                    Label("Add Google verification", systemImage: "checkmark.seal")
                }
                .disabled(model.isRunning)
                Button {
                    model.openEmailSetup()
                } label: {
                    Label("Set up email", systemImage: "envelope")
                }
                .help("Recommends an email provider and fills in the settings it needs")
                .disabled(model.isRunning)
                Spacer()
                Button {
                    model.refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Reload this address's settings")
                .disabled(model.isRunning)
                Button {
                    model.beginAddRecord(context: .generic)
                } label: {
                    Label("Add record", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isRunning)
            }
            .padding(12)
            if model.blueskyHandlePhase != .idle {
                Divider()
                blueskyHandleBanner
            }
            Divider()
            if case .loaded(let records, _) = model.phase, records.isEmpty {
                VStack(spacing: 8) {
                    Text("No DNS records found.").font(.headline)
                    Text("Add one above to get started.").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if case .loaded(let records, _) = model.phase {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(records) { record in
                            recordRow(record)
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    @ViewBuilder
    private var blueskyHandleBanner: some View {
        switch model.blueskyHandlePhase {
        case .idle:
            EmptyView()
        case .verifying(let domain):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Confirming \(domain) serves your Bluesky DID…").font(.callout)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        case .verified(let domain):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("\(domain) is verified as your Bluesky handle.").font(.callout)
                Spacer()
                Button("Open Bluesky Settings") {
                    NSWorkspace.shared.open(DomainModel.blueskyHandleChangeURL)
                }
                Button {
                    model.dismissBlueskyHandleResult()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        case .failed(_, let reason):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text(reason).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Try Again") { model.retryBlueskyHandleVerification() }
                Button {
                    model.dismissBlueskyHandleResult()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }

    private func recordRow(_ record: DNSRecord) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(DNSRecordLabeler.label(for: record)).font(.callout.weight(.medium))
                Text("\(record.type) \(record.name) → \(record.content)")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button(role: .destructive) {
                model.beginDelete(record)
            } label: {
                Label("Delete record", systemImage: "trash")
                    .labelStyle(.iconOnly)
                    .minimumHitRegion()
            }
            .buttonStyle(.borderless)
            .help("Delete record")
            .accessibilityLabel("Delete \(DNSRecordLabeler.label(for: record))")
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func addRecordForm(_ draft: DomainModel.Draft) -> some View {
        Form {
            Picker("Type", selection: Binding(
                get: { draft.type },
                set: { var d = draft; d.type = $0; model.updateDraft(d) }
            )) {
                ForEach(["TXT", "CNAME", "A", "AAAA", "MX"], id: \.self) { Text($0).tag($0) }
            }
            TextField("Name", text: Binding(
                get: { draft.name },
                set: { var d = draft; d.name = $0; model.updateDraft(d) }
            ))
            TextField("Content", text: Binding(
                get: { draft.content },
                set: { var d = draft; d.content = $0; model.updateDraft(d) }
            ))
            TextField("TTL", value: Binding(
                get: { draft.ttl },
                set: { var d = draft; d.ttl = $0; model.updateDraft(d) }
            ), format: .number)
            if draft.type == "MX" {
                TextField("Priority", value: Binding(
                    get: { draft.priority ?? 10 },
                    set: { var d = draft; d.priority = $0; model.updateDraft(d) }
                ), format: .number)
                .help("Lower numbers are preferred mail servers, e.g. 10.")
            }
            if draft.context == .bluesky {
                Link("Learn more about Atmosphere", destination: URL(string: "https://atmosphereaccount.com")!)
                    .font(.callout)
            }
        }
        .padding(16)
    }

    private func isAddRecordFormValid(_ draft: DomainModel.Draft) -> Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func deleteConfirmation(_ record: DNSRecord) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).font(.largeTitle)
            Text("\(record.type) \(record.name) → \(record.content)")
                .font(.callout.monospaced()).multilineTextAlignment(.center).frame(maxWidth: 420)
            Text("This can't be undone.").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            switch model.phase {
            case .idle:
                Button("Load Records") { model.resolveAndLoad() }
                    .disabled(model.domainInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(.borderedProminent)
            case .addingRecord(let draft, _, _):
                Button("Cancel") { model.cancelAddRecord() }
                Spacer()
                Button("Add") { model.submitAddRecord() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isAddRecordFormValid(draft))
            case .confirmingDelete:
                // #1739: Esc cancels; Return is deliberately unbound because the delete "can't
                // be undone" — see the rationale on `ChatView`'s conflict sheet.
                Button("Cancel") { model.cancelDelete() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Delete", role: .destructive) { model.confirmDelete() }
            case .failed:
                Button("Try Again") { model.retryFromFailed() }
            default:
                EmptyView()
            }
            if case .addingRecord = model.phase {} else if case .confirmingDelete = model.phase {} else {
                Spacer()
                Button("Close") { model.dismissSheet() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
