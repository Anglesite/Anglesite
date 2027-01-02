import AnglesiteCore
import SwiftUI

/// Asks before this person's changes go public, on a site that several people edit.
struct SharedSitePublishSheetView: View {
    @Bindable var model: SharedSitePublishModel
    /// Opens the page with this file, in `Source/`, after the sheet closes.
    let onEdit: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            title.font(.title3.bold())
            switch model.phase {
            case .ready: question
            case .running(let step): progress(step)
            case .nothingToSend: Text("Everything you changed is published already.")
            case .questions(let questions): SharedSiteQuestionsView(questions: questions, choices: $model.choices)
            case .needsNewerApp:
                Text("A teammate has a newer version of Anglesite, and this one can't check the site. Update Anglesite, then publish. Your changes are saved.")
                    .fixedSize(horizontal: false, vertical: true)
            case .failed(let problem):
                let failure = problem.ownerFacing
                Text(failure.summary).fixedSize(horizontal: false, vertical: true)
                if let detail = failure.detail { FailureDetailsView(detail: detail) }
            }
            HStack {
                Spacer()
                Button(closeTitle) { model.sheetPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isRunning)
                if case .questions(let questions) = model.phase {
                    if let page = questions.first(where: { $0.page != nil }) {
                        Button("Edit Text") { Task { if await model.useChoices(edits: true) { onEdit(page.path) } } }
                            .help("Uses the chosen text and opens the page. Publish again when you are ready.")
                    }
                    Button(SharedSiteQuestionsView.useTitle(questions, model.choices)) { Task { await model.useChoices() } }
                        .keyboardShortcut(.defaultAction)
                } else if !isAnswered {
                    Button(isFailed ? "Try Again" : "Publish") { model.publish() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.isRunning)
                }
            }
        }
        .padding(20)
        .frame(width: isQuestion ? 480 : 420)
        .interactiveDismissDisabled(model.isRunning)
    }

    /// Whether Publish can't help now.
    private var isAnswered: Bool {
        switch model.phase {
        case .nothingToSend, .needsNewerApp: true
        case .ready, .running, .failed, .questions: false
        }
    }

    private var isQuestion: Bool { if case .questions = model.phase { true } else { false } }

    private var title: Text {
        if case .questions(let questions) = model.phase { SharedSiteQuestionsView.title(questions) } else { Text("Publish your changes?") }
    }

    private var closeTitle: LocalizedStringKey { isAnswered ? "Close" : isQuestion ? "Later" : "Not Now" }

    private var isFailed: Bool { if case .failed = model.phase { true } else { false } }

    private func progress(_ step: SharedSitePublisher.Step) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            switch step {
            case .gettingChanges: Text("Getting your team's changes…")
            case .checking: Text("Checking your site…")
            case .sending: Text("Publishing…")
            }
        }
    }

    @ViewBuilder
    private var question: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.review.items, id: \.self) { item in
                    let text = Self.text(of: item)
                    HStack(alignment: .firstTextBaseline) {
                        Text(text.title)
                        Spacer()
                        Text(text.detail).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(10)
        }
        .frame(maxHeight: 180)
        .fixedSize(horizontal: false, vertical: true)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        Text("Only your changes go public. Your teammates' changes stay with them until they publish.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 4) {
            Text("What did you change?").font(.callout)
            TextField("What did you change?", text: $model.message, prompt: Text("New dates for the spring classes"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
            Text("Your team sees this with your name.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private static func text(of item: SharedSitePublisher.Review.Item) -> (title: String, detail: String) {
        switch item {
        case .page(let name, .added): (name, String(localized: "New"))
        case .page(let name, .deleted): (name, String(localized: "Deleted"))
        case .page(let name, .changed): (name, String(localized: "Changed"))
        case .media: (String(localized: "Pictures and files"), String(localized: "Changed"))
        case .wholeSite: (String(localized: "Design, menus or settings"), String(localized: "Can change all pages"))
        case .app: (String(localized: "Anglesite's own files"), String(localized: "Kept up to date by Anglesite"))
        }
    }
}

/// The toolbar's publish status on a site that several people edit.
struct SharedSitePublishStatusView: View {
    let hasChanges: Bool
    let live: SharedSiteLiveState?
    let onPublish: () -> Void
    /// Says what to do about a publish that isn't live.
    let onShowFailure: () -> Void

    private var isFailed: Bool { if case .failed = live { true } else { false } }

    var body: some View {
        Button(action: isFailed ? onShowFailure : onPublish) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .foregroundStyle(isFailed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(explanation)
        .accessibilityLabel(Text("Publish status"))
        .accessibilityValue(Text(title))
    }

    private var symbol: String {
        if isFailed { return "exclamationmark.triangle" }
        if hasChanges { return "circle.dotted" }
        return live == .building ? "arrow.up.circle" : "checkmark.circle"
    }

    private var title: String {
        if isFailed { return String(localized: "Not live") }
        if hasChanges { return String(localized: "Changes not published") }
        return switch live {
        case .building: String(localized: "Going live…")
        case .live: String(localized: "Live")
        case .failed, .unknown, nil: String(localized: "No changes to publish")
        }
    }

    private var explanation: LocalizedStringKey {
        if isFailed { return "Visitors don't see your last publish yet. Click to see why." }
        if hasChanges { return "You have changes that only you can see. Click to publish them." }
        return switch live {
        case .building: "Cloudflare builds the site with your changes. This takes some minutes."
        case .live: "Visitors see your last publish"
        case .unknown: "Everything you changed is published. Anglesite can't see if visitors have it already."
        case .failed, nil: "Everything you changed is published"
        }
    }
}

/// Tells the person who published that visitors don't see it, and what they can do.
struct SharedSiteNotLiveSheetView: View {
    let report: URL?
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your changes aren't live").font(.title3.bold())
            Text("Cloudflare couldn't build the site with your changes, so visitors still see the version before. Nothing is lost: your team has your changes.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Correct the page that you changed last, then publish again. If you don't see what is wrong, send the report to the person who has the Cloudflare account.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if let report {
                    Link("Open the Report", destination: report)
                    ShareLink(item: report) { Text("Share…") }
                }
                Spacer()
                Button("OK", action: onClose).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// The sheets of a publish on a site that several people edit: the question, what the safety check
/// found, and that the publish isn't live.
struct SharedSitePublishSheets: ViewModifier {
    let model: SiteWindowModel

    func body(content: Content) -> some View {
        @Bindable var publish = model.team.publish
        content
            .sheet(isPresented: $publish.sheetPresented, onDismiss: {
                publish.sheetDidClose()
                model.showPendingBlockedFindingPage()
            }) {
                SharedSitePublishSheetView(model: publish) { path in
                    model.pendingBlockedFinding = BlockedFindingTarget(page: SiteContentChunker.route(forRelativePath: path), reveal: nil)
                }
            }
            .sheet(isPresented: $publish.liveFailurePresented) {
                SharedSiteNotLiveSheetView(report: publish.liveReport) { publish.liveFailurePresented = false }
            }
            .sheet(isPresented: $publish.findingsPresented, onDismiss: { model.showPendingBlockedFindingPage() }) {
                if let findings = publish.findings {
                    BlockedDeploySheetView(
                        failures: findings.failures, warnings: findings.warnings,
                        onShowPage: { target in
                            model.pendingBlockedFinding = target
                            publish.findingsPresented = false
                        },
                        onRemoveFile: { await model.removeFindingFile($0) },
                        onFixPunctuation: { await model.fixFindingPunctuation($0) },
                        phoneNumbers: model.phoneNumberActions
                    ) {
                        publish.findingsPresented = false
                    }
                }
            }
    }
}
