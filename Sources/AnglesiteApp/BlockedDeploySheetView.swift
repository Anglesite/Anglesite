import SwiftUI
import AnglesiteCore

/// Modal sheet shown when the pre-deploy scan refuses a deploy, a "Publish to GitHub", or a
/// backup (#1959 — the same no-override gate fronts all three off-device pushes of `Source/`).
///
/// Per the CLAUDE.md durable rule "the app cannot bypass plugin security hooks", this sheet has
/// no override button. Its actions only dismiss it ("Later"), go to the problem — a finding on a
/// page gets a "Show the Page" button that closes the sheet and opens that page (#2288) — or
/// repair it where the scan says the app may (#2306): "Remove It" keeps an environment file out
/// of what Anglesite sends, "Make It a Link" opens the page and makes an email a link, and "Allow
/// This Number" lets a phone number be published. An
/// advisory can have a repair too: "Fix Punctuation" on the opt-in typography check (#2557). A
/// repair never retries the publish or backup; the owner does that when ready. The one
/// exception is the snapshot (#2350): an environment file in earlier saved versions has no
/// repair that keeps history, so its button *is* the retry — it backs up or publishes again,
/// sending the current files only. Because
/// the owner can't override it, the sheet has to say more than a bypassable warning would
/// (#2211): what was found and what publishing it would do, in the owner's terms; where it is,
/// as a page address; and — always — that nothing left the Mac. The scan's own wording and file
/// paths are technical (`dist/`, `_headers`), so they stay under each finding's Details
/// disclosure (decision D1). Copy lives in `OwnerFacingCopy.gate(_:)`.
struct BlockedDeploySheetView: View {
    /// Which action the gate refused — the findings list below reads identically for every
    /// context; only the header's consequence copy differs, so a blocked **Backup** doesn't tell
    /// the owner their site won't "publish" when they only asked to back it up (PR #1981
    /// review). Deploy and "Publish to GitHub" share `.shipping`'s wording.
    enum Context: Equatable {
        case shipping
        case backup

        var title: String {
            switch self {
            case .shipping: return String(localized: "Your changes weren't published")
            case .backup: return String(localized: "Your site wasn't backed up")
            }
        }

        /// What is safe. Required content, not decoration: with no override, this is the line
        /// that tells the owner nothing went wrong in public.
        var reassurance: String {
            switch self {
            case .shipping:
                return String(localized: "Anglesite's safety check found something that shouldn't go public. Nothing was published — your live site hasn't changed, and your edits are saved.")
            case .backup:
                return String(localized: "Anglesite's safety check found something that shouldn't leave this Mac. Nothing was sent, and your edits are saved.")
            }
        }

        var nextStep: String {
            switch self {
            case .shipping: return String(localized: "Fix each item below, then publish again.")
            case .backup: return String(localized: "Fix each item below, then back up again.")
            }
        }
    }

    /// Defaults to `.shipping` so Deploy's own call site (predating this parameter) keeps
    /// compiling unchanged.
    var context: Context = .shipping
    let failures: [PreDeployCheck.ScanFailure]
    let warnings: [PreDeployCheck.ScanWarning]
    /// Closes the sheet and opens the finding's page (#2288), marking the problem on it when it
    /// is page text (#2306). `nil` hides the "Show the Page" buttons.
    var onShowPage: ((BlockedFindingTarget) -> Void)? = nil
    /// "Remove It" on an environment-file finding (#2306). `nil` hides the button.
    var onRemoveFile: ((String) async -> IgnoreFileRepair.Outcome)? = nil
    /// "Back Up Current Files Only" / "Publish Current Files Only" on an environment file in
    /// earlier versions (#2350): closes the sheet and runs the backup or publish again as a
    /// snapshot. `nil` hides the button (a deploy sends no saved versions).
    var onSnapshot: (() -> Void)? = nil
    /// "Fix Punctuation" on the opt-in typography advisory (#2557). `nil` hides the button.
    var onFixPunctuation: ((String) async -> TypesetSourceRepair.Outcome)? = nil
    /// "Allow This Number…" on a phone number. `nil` hides the button.
    var phoneNumbers: AllowPhoneNumberButton.Actions? = nil
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(context.nextStep)
                        .font(.subheadline).fontWeight(.semibold)
                    ForEach(Array(failures.enumerated()), id: \.offset) { _, failure in
                        FindingCard(
                            finding: OwnerFacingCopy.gate(failure), severity: .blocker, context: context,
                            onShowPage: onShowPage, onRemoveFile: onRemoveFile, onSnapshot: onSnapshot,
                            onFixPunctuation: nil, phoneNumbers: phoneNumbers)
                    }
                    if !warnings.isEmpty {
                        Divider().padding(.vertical, 4)
                        Text("Also worth a look")
                            .font(.subheadline).fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                        Text("These don't stop publishing.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                            FindingCard(
                                finding: OwnerFacingCopy.gate(warning), severity: .advisory, context: context,
                                onShowPage: onShowPage, onRemoveFile: nil, onSnapshot: nil,
                                onFixPunctuation: onFixPunctuation, phoneNumbers: nil)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Spacer()
                // "Later", not "OK" (#2288): nothing here is acknowledged as fine — the owner
                // is choosing to fix it another time. Escape also dismisses (`onExitCommand`
                // below), since no button carries `.cancelAction`.
                Button("Later", action: onDismiss)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 560, height: 480)
        .onExitCommand(perform: onDismiss)
        // The sheet is an alert in Meridian's terms (`role="alert"`), so VoiceOver reads the
        // outcome as it appears instead of waiting for the owner to find it (#2288).
        .onAppear {
            let announcement = "\(context.title). \(context.reassurance)"
            AccessibilityNotification.Announcement(announcement).post()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.title)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(context.title).font(.title3).fontWeight(.semibold)
                Text(context.reassurance)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct FindingCard: View {
    enum Severity { case blocker, advisory }

    let finding: OwnerFacingCopy.GateFinding
    let severity: Severity
    let context: BlockedDeploySheetView.Context
    let onShowPage: ((BlockedFindingTarget) -> Void)?
    let onRemoveFile: ((String) async -> IgnoreFileRepair.Outcome)?
    let onSnapshot: (() -> Void)?
    let onFixPunctuation: ((String) async -> TypesetSourceRepair.Outcome)?
    let phoneNumbers: AllowPhoneNumberButton.Actions?

    /// Where "Remove It" is (#2306). Kept per card: the sheet's findings don't change while it's
    /// open, and the next publish or backup scans again.
    private enum RemoveState: Equatable { case idle, working, done, failed }
    @State private var removeState: RemoveState = .idle

    private var tint: Color { severity == .blocker ? .red : .orange }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: severity == .blocker ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(finding.title)
                    .font(.subheadline).fontWeight(.semibold)
                if let page = finding.page {
                    Text("On \(page)")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Text(finding.consequence)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = finding.detail {
                DisclosureGroup("Show Details") {
                    Text(verbatim: detail)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .font(.caption)
            }
            actions
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.controlBackgroundColor))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(tint.opacity(0.25)))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

extension FindingCard {
    @ViewBuilder
    fileprivate var actions: some View {
        HStack(spacing: 8) {
            if let page = finding.page, let onShowPage {
                Button("Show the Page") { onShowPage(BlockedFindingTarget(page: page, reveal: finding.reveal)) }
                    .accessibilityHint(Text("Closes this message and opens \(page)."))
            }
            switch finding.repair {
            case .linkEmail(let target)?:
                if let onShowPage {
                    Button("Make It a Link") { onShowPage(target) }
                        .accessibilityHint(Text("Closes this message, opens \(target.page), and makes the email address a link visitors can use."))
                }
            case .ignoreFile(let path)?:
                if let onRemoveFile { removeControl(path: path, onRemoveFile: onRemoveFile) }
            case .typesetSource(let path)?:
                if let onFixPunctuation { FixPunctuationButton(path: path, onFix: onFixPunctuation) }
            case .allowPhone(let excerpt)?:
                if let phoneNumbers { AllowPhoneNumberButton(excerpt: excerpt, actions: phoneNumbers) }
            case .snapshotBackup?:
                if let onSnapshot {
                    switch context {
                    case .backup:
                        Button("Back Up Current Files Only", action: onSnapshot)
                            .accessibilityHint(Text("Closes this message and backs up your site as it is now, without the earlier versions."))
                    case .shipping:
                        Button("Publish Current Files Only", action: onSnapshot)
                            .accessibilityHint(Text("Closes this message and publishes your site as it is now, without the earlier versions."))
                    }
                }
            case nil:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func removeControl(path: String, onRemoveFile: @escaping (String) async -> IgnoreFileRepair.Outcome) -> some View {
        switch removeState {
        case .idle, .working:
            Button("Remove It") {
                removeState = .working
                Task {
                    let outcome = await onRemoveFile(path)
                    switch outcome {
                    case .repaired, .alreadyRepaired: removeState = .done
                    case .refused, .failed: removeState = .failed
                    }
                    AccessibilityNotification.Announcement(removeState == .done ? Self.removedText : Self.removeFailedText).post()
                }
            }
            .disabled(removeState == .working)
            .accessibilityHint(Text("Keeps this file on this Mac, and stops Anglesite from sending it anywhere."))
            if removeState == .working {
                ProgressView().controlSize(.small)
            }
        case .done:
            Label(Self.removedText, systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .failed:
            Label(Self.removeFailedText, systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private static var removedText: String {
        String(localized: "Fixed. The file stays on this Mac, and Anglesite won't send it. If it holds passwords or keys that were backed up or published before, change them.")
    }

    private static var removeFailedText: String {
        String(localized: "Anglesite couldn't remove it. Show Details says how to fix it by hand.")
    }
}

#Preview {
    BlockedDeploySheetView(
        failures: [
            .init(
                category: .exposedToken,
                message: "Pattern matching a Stripe secret key in built output.",
                file: "dist/contact/index.html",
                remediation: "Remove the key from the page and move it to Cloudflare secrets."
            ),
            .init(
                category: .piiEmail, message: "Possible email found", file: "dist/about/index.html",
                location: .init(line: 12, column: 9, excerpt: "jo…om"), fix: .mailtoLink),
            .init(
                category: .piiPhone, message: "Possible phone found", file: "dist/contact/index.html",
                location: .init(line: 20, column: 4, excerpt: "•••-•••-••42"), fix: .allowPhone),
            .init(
                category: .exposedToken, message: "Environment file would be published: .env", file: ".env",
                remediation: "Add .env to .gitignore before publishing.", fix: .ignoreFile),
        ],
        warnings: [
            .init(category: .missingOgImage, message: "dist/blog/index.html lacks og:image", file: "dist/blog/index.html"),
            .init(
                category: .typographySource,
                message: "src/content/blog/hello.md has 3 punctuation marks the build fixes when it publishes, starting at line 4 (\" → “).",
                file: "src/content/blog/hello.md", location: .init(line: 4, column: 10, excerpt: "\" → “"),
                fix: .typesetSource),
        ],
        onShowPage: { _ in },
        onRemoveFile: { _ in .repaired },
        onFixPunctuation: { _ in .repaired },
        phoneNumbers: .init(find: { _ in [] }, allow: { _ in true }),
        onDismiss: {}
    )
}
