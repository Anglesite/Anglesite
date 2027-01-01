import AnglesiteCore
import SwiftUI

/// File ▸ Import Website… (#1615): the owner types the address of the old website, and the window says how
/// to take the content out of it.
struct ImportWebsiteView: View {
    static let windowID = "import-website"

    /// Opens the new site.
    let onImported: (SiteStore.Site) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var model = ImportWebsiteModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.step {
            case .address: addressStep
            case .file: fileStep
            case .pages(let pages): pagesStep(pages)
            case .importing: importingStep
            }
        }
        .padding(24)
        .frame(width: 520)
        .frame(minHeight: 300, alignment: .topLeading)
        .windowDismissBehavior(model.canClose ? .automatic : .disabled)
        .onDisappear { model.answerPages(goOn: false) }
    }

    // MARK: The address

    @ViewBuilder private var addressStep: some View {
        title("Import Your Old Website")
        explanation("Your pages, posts, pictures and files come into a new Anglesite site. The look doesn't come with them: you choose a new one. Your old website stays as it is.")
        TextField("Address of your old website", text: $model.address, prompt: Text(verbatim: "example.com"))
            .textFieldStyle(.roundedBorder)
            .onSubmit { Task { await model.lookUp() } }
            .disabled(model.isLooking)
        if let failure = model.failure {
            StatusLabel(failure.summary, tone: .danger)
            if let detail = failure.detail { FailureDetailsView(detail: detail) }
        }
        Spacer()
        HStack {
            Button("I Have the File") { model.haveFile() }
            Spacer()
            if model.isLooking { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Continue") { Task { await model.lookUp() } }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isLooking || model.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    // MARK: The file

    @ViewBuilder private var fileStep: some View {
        let host = model.website?.host
        if let host, host.hasExportFile, let name = host.name {
            title("Your website is on \(name)")
            explanation("\(name) can give you a file with your pages and posts. Pictures aren't in the file, so keep your old website open until the import is complete.")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(Self.steps(for: host).enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                        Text(step).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if let help = host.exportHelp {
                Link("Read the full steps from \(name)", destination: help)
            }
        } else if let host {
            if let name = host.name {
                title("Your website is on \(name)")
                explanation("Anglesite can't import a website from \(name) yet.")
            } else {
                title("Anglesite doesn't know this website")
                explanation("If you can get an export file for WordPress from it, Anglesite can import the file. It can't copy a website from its address yet.")
            }
            explanation("You can also make a new site and copy your text and pictures into it.")
        } else {
            title("Choose the File from Your Old Website")
            explanation("Anglesite reads the export file of WordPress, WordPress.com and Squarespace. Keep your old website open until the import is complete, because the pictures aren't in the file.")
        }
        Spacer()
        HStack {
            Button("Back") { model.goBack() }
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            if host == nil || host == .other || host?.hasExportFile == true {
                Button("Choose File…") { chooseFile() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// The short form of the host's own steps (``WebsiteHost/exportHelp``), read on December 31, 2026.
    static func steps(for host: WebsiteHost) -> [LocalizedStringKey] {
        switch host {
        case .squarespace:
            [
                "Sign in to Squarespace and open the **Import & export content** panel.",
                "Click **Export**, then the **WordPress** icon.",
                "If you have more than one blog, choose one, and make a file for each of them. Then click **Export**.",
                "Wait until the file is ready, then click **Download**.",
            ]
        case .wordPressCom:
            [
                "Sign in to WordPress.com, and open **Tools**, then **Export**.",
                "Choose **All content**, then click **Download Export File**.",
                "For a large website, the file comes by email. Double-click it in the Finder to open it, and choose all the files in it.",
            ]
        case .wordPress:
            [
                "Sign in to your website's dashboard, and open **Tools**, then **Export**.",
                "Choose **All content**, then click **Download Export File**.",
            ]
        default: []
        }
    }

    private func chooseFile() {
        let files = SiteActions.chooseExportFiles()
        Task {
            do {
                guard let site = try await model.importSite(from: files) else { return }
                dismiss()
                onImported(site)
            } catch {
                FailureAlert.present(error, fallbackTitle: String(localized: "Couldn't Import the Website")) {
                    OwnerFacingCopy.failure(
                        String(localized: "Anglesite couldn't import your website."), next: String(localized: "Try again."), error: $0)
                }
            }
        }
    }

    // MARK: The pages

    @ViewBuilder private func pagesStep(_ pages: [SwitchedOffPage]) -> some View {
        title("Are these pages switched off?")
        explanation("They are in your file, but your old website doesn't list them for visitors. Choose the ones that you want in your new site. The others stay on your old website.")
        List(pages) { page in
            Toggle(DisplayString.safe(page.title), isOn: Binding(
                get: { model.wantedPages.contains(page.id) },
                set: { if $0 { model.wantedPages.insert(page.id) } else { model.wantedPages.remove(page.id) } }))
        }
        .frame(height: 200)
        HStack {
            Spacer()
            Button("Cancel") { model.answerPages(goOn: false) }
                .keyboardShortcut(.cancelAction)
            Button("Import") { model.answerPages(goOn: true) }
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: The import

    @ViewBuilder private var importingStep: some View {
        title("Importing your website…")
        explanation("Anglesite is making your new site and copying your pictures and files. This can take a few minutes for a large website.")
        ProgressView().progressViewStyle(.linear)
    }

    private func title(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.title2.bold()).accessibilityAddTraits(.isHeader)
    }

    private func explanation(_ text: LocalizedStringKey) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
