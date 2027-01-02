import AnglesiteCore
import SwiftUI

/// Asks for a proof that the website which the site was copied from is the owner's, before the first publish
/// (#1615). The check in the owner's Cloudflare account runs by itself when the sheet opens, and a proof there
/// closes the sheet and goes on with the publish.
struct WebsiteProofSheetView: View {
    let model: WebsiteProofModel

    var body: some View {
        if let website = model.website { question(about: website) }
    }

    private func question(about website: CopiedWebsite) -> some View {
        let isChecking = model.state == .checking
        return VStack(alignment: .leading, spacing: 16) {
            Text("Is \(website.name) your website?")
                .font(.headline)
            explanation("This site is a copy of \(website.name). Before Anglesite puts the copy on the internet, it must see that the old website is yours.")
            explanation("Add this code to the title of your old website:")
            HStack {
                Text(verbatim: website.code)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                Button("Copy Code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(website.code, forType: .string)
                }
                .controlSize(.small)
                .accessibilityIdentifier(AXID.deployWebsiteProofCopyCode)
            }
            explanation("In WordPress, the title is in Settings, then General. In Blogger, it is in Settings. Your visitors can see the code, so take it out again after the check.")
            explanation("You don't need the code when the domain of your old website is active in the Cloudflare account that Anglesite uses.")
            switch model.state {
            case .checking, .waiting: EmptyView()
            case .codeMissing:
                StatusLabel("The code isn't in the title of \(website.name) yet. Your website can take a few minutes to show a change.", tone: .warning)
                    .fixedSize(horizontal: false, vertical: true)
            case .failed(let failure):
                StatusLabel(failure.summary, tone: .danger)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = failure.detail { FailureDetailsView(detail: detail) }
            }
            HStack {
                Link("Open \(website.name)", destination: website.address)
                Spacer()
                if isChecking {
                    ProgressView().controlSize(.small).accessibilityLabel("Looking for the proof…")
                }
                Button("Cancel") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Check") { model.check() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isChecking)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func explanation(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
