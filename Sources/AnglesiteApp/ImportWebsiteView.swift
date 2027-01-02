import AnglesiteCore
import SwiftUI

/// File ▸ Import Website… (#1615): the owner types the address of the old website, and the window copies its
/// pages or says how to take the content out of it.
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
            case .copy: if let website = model.website { copyStep(website) }
            case .copying: copyingStep
            case .stopped(let stop): if let website = model.website { stoppedStep(stop, website: website) }
            case .pages(let pages): pagesStep(pages)
            case .summary: if let review = model.review { summaryStep(review) }
            case .look: if let review = model.review { lookStep(review) }
            case .reading: readingStep
            case .importing: importingStep
            }
        }
        .padding(24)
        .frame(width: model.step == .look ? 720 : 520)
        .frame(minHeight: 300, alignment: .topLeading)
        .windowDismissBehavior(model.canClose ? .automatic : .disabled)
        .onDisappear { model.close() }
    }

    // MARK: The address

    @ViewBuilder private var addressStep: some View {
        title("Import Your Old Website")
        explanation("Your pages, posts, pictures and files come into a new Anglesite site. The look doesn't come with them: you choose a new one. Your old website stays as it is.")
        TextField("Address of your old website", text: $model.address, prompt: Text(verbatim: "example.com"))
            .textFieldStyle(.roundedBorder)
            .onSubmit { Task { await model.lookUp() } }
            .disabled(model.isLooking)
        failureLabel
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
                explanation("Anglesite can't import a website from \(name) yet. You can make a new site and copy your text and pictures into it.")
            } else {
                title("Choose the File from Your Old Website")
                explanation("If your old website can give you an export file for WordPress, Anglesite can import it.")
            }
        } else {
            title("Choose the File from Your Old Website")
            explanation("Anglesite reads the export file of WordPress, WordPress.com and Squarespace. Keep your old website open until the import is complete, because the pictures aren't in the file.")
        }
        Spacer()
        HStack {
            Button("Back") { model.goBack() }
            if let host, host.hasExportFile, host.allowsAutomaticCopy {
                Button("I Can't Get the File") { model.copyInstead() }
            }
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
        makeSite { try await model.importSite(from: files) }
    }

    /// Opens the new site, if one comes out of `work`.
    private func makeSite(_ work: @escaping @MainActor () async throws -> SiteStore.Site?) {
        Task {
            do {
                guard let site = try await work() else { return }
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

    // MARK: The copy

    @ViewBuilder private func copyStep(_ website: OldWebsite) -> some View {
        let name = Self.name(of: website)
        title("Copy \(name)")
        explanation("Anglesite opens the pages of your old website one after the other, as a visitor does, and copies their text and pictures. A large website can take hours. Your old website doesn't change.")
        if model.savedPageCount > 0 {
            explanation("An earlier copy with ^[\(model.savedPageCount) page](inflect: true) is on this Mac, and the new one goes on from there. If you changed your old website since then, start again.")
            Button("Start Again") { model.startAgain() }
        }
        Toggle("This is my website, or I have the permission of its owner", isOn: $model.isOwner)
        explanation("You can look at the copy and change it right away. Before you publish it, Anglesite asks you to show that the website is yours.")
            .font(.callout)
        failureLabel
        Spacer()
        HStack {
            Button("Back") { model.goBack() }
            if website.host == .other { Button("I Have the File") { model.useFile() } }
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Copy Website") { makeSite { try await model.copyPages() } }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.isOwner)
        }
    }

    @ViewBuilder private var copyingStep: some View {
        title("Copying your website…")
        if model.copiedCount == 0 {
            explanation("Anglesite is looking for the pages.")
            ProgressView().progressViewStyle(.linear)
        } else {
            ProgressView(value: Double(model.copiedCount), total: Double(max(model.foundCount, model.copiedCount))) {
                Text("\(model.copiedCount) of \(model.foundCount) pages")
            }
            explanation("Anglesite can find more pages on the way.")
        }
        explanation("If you close this window, the copied pages stay on this Mac for a week, and you can go on from there.")
        Spacer()
        HStack {
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(model.isPausing ? "Pausing…" : "Pause") { model.pause() }
                .disabled(model.isPausing)
        }
    }

    @ViewBuilder private func stoppedStep(_ stop: PageFinder.Stop, website: OldWebsite) -> some View {
        let name = Self.name(of: website)
        switch stop {
        case .finished:
            title("Your website is copied")
        case .paused:
            title("The copy is paused")
        case .question:
            title("This is a large website")
            explanation("Do you want more of its pages? Anglesite copies \(PageList.maximumPages) pages at most.")
        case .askedToWait:
            title("Your old website asks for a pause")
            if let time = model.waitsUntil {
                explanation("You can go on with the copy after \(time.formatted(date: .omitted, time: .shortened)).")
            }
        case .robotCheck:
            title("Your old website wants to see a person")
            explanation("\(name) checks that a person opens its pages, and Anglesite doesn't go around such a check. If you can turn the check off in the settings of your old website, do that and go on.")
        case .noAnswer:
            title("Your old website doesn't answer")
            explanation("Look if \(name) still works, then go on.")
        }
        explanation("^[\(model.copiedCount) page](inflect: true) copied so far.")
        if website.host.hasExportFile, stop != .finished {
            Button("Use the File Instead") { model.useFile() }.buttonStyle(.link)
        }
        failureLabel
        Spacer()
        HStack {
            Button("Back") { model.goBack() }
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
            if stop == .finished {
                Button("Continue") { makeSite { try await model.usePages() } }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Use These Pages") { makeSite { try await model.usePages() } }
                    .disabled(model.copiedCount == 0)
                // The button has to work when the time comes, with nothing else that changes.
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    Button(stop == .question ? "Copy More Pages" : "Go On") { makeSite { try await model.copyPages() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canGoOn)
                }
            }
        }
    }

    private static func name(of website: OldWebsite) -> String { CopiedWebsite(address: website.url).name }

    @ViewBuilder private var failureLabel: some View {
        if let failure = model.failure {
            StatusLabel(failure.summary, tone: .danger)
            if let detail = failure.detail { FailureDetailsView(detail: detail) }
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
            Button("Cancel") { model.answer(goOn: false) }
                .keyboardShortcut(.cancelAction)
            Button("Continue") { model.answer(goOn: true) }
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: The summary

    @ViewBuilder private func summaryStep(_ review: SiteActions.ImportReview) -> some View {
        let outline = review.outline
        title("What Comes, and What Stays")
        explanation("The name of your new site is “\(DisplayString.safe(review.siteName))”. Nothing is made yet, and your old website doesn't change.")
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("In your new site").font(.headline).accessibilityAddTraits(.isHeader)
                    if outline.isEmpty {
                        StatusLabel("There are no posts or pages to import.", tone: .warning)
                    }
                    ForEach(ImportOutlineCopy.comes(outline), id: \.self) { line in
                        Label { Text(line) } icon: { Image(systemName: "checkmark").foregroundStyle(.secondary) }
                    }
                }
                let rows = ImportOutlineCopy.stays(outline)
                if !rows.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Stays on your old website").font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title)
                                Text(row.text).font(.callout).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 260)
        HStack {
            Spacer()
            Button("Cancel") { model.answer(goOn: false) }
                .keyboardShortcut(.cancelAction)
            Button("Continue") { model.showLooks() }
                .keyboardShortcut(.defaultAction)
                .disabled(outline.isEmpty)
        }
    }

    // MARK: The look

    @ViewBuilder private func lookStep(_ review: SiteActions.ImportReview) -> some View {
        title("Choose a Theme")
        explanation("You can change it later.")
        ThemePicker(
            themes: review.themes, search: model.themeSearch, selection: model.themeChoice,
            onSelect: { model.themeChoice = $0 },
            onOpen: { model.themeChoice = $0; model.answer(goOn: true) }, suggestedID: review.themeID)
            .frame(height: 360)
        HStack {
            Button("Back") { model.showSummary() }
            Spacer()
            Button("Cancel") { model.answer(goOn: false) }
                .keyboardShortcut(.cancelAction)
            Button("Import") { model.answer(goOn: true) }
                .keyboardShortcut(.defaultAction)
                .disabled(model.themeChoice == nil)
        }
    }

    // MARK: The import

    @ViewBuilder private var readingStep: some View {
        title("Reading your old website…")
        explanation("Then you see what comes into your new site. This can take a few minutes for a large website.")
        ProgressView().progressViewStyle(.linear)
        Spacer()
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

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
