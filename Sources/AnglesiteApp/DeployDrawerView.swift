import SwiftUI
import AppKit
import AnglesiteCore

/// Slide-up drawer that hosts a deploy in progress and its terminal result.
///
/// Four states drive the body:
///   - `.running`  → phase progress strip + the named step ("Step 2 of 4: …"), and Stop
///     Publishing while the site is being built or checked (#2315)
///   - `.succeeded` → "Published", the public address, Share / Open buttons
///   - `.failed`   → reason banner + Copy Log
///   - `.canceled` → "Publishing stopped. Nothing on your site changed. New changes wait until you choose Publish Site."
///
/// The raw log is technical detail, so it sits behind Show Details (#2296; Meridian: "Technical
/// detail lives behind Show Details") rather than always on screen.
///
/// The `.blocked` and `.workerNameConflict` phases are each rendered by their own modal sheet, not
/// here — by the time this drawer is on screen, the deploy has either reached Cloudflare or failed in
/// a way the user might want to read about.
struct DeployDrawerView: View {
    @Bindable var model: DeployModel
    let siteName: String
    /// Opens the Connect a Domain sheet (#1180) — wired to `SiteDomainTools.connectDomain.openSheet()`
    /// by `SiteWindow`. Threaded as a closure (matching `AuditSheetView`'s `onRunAgain`) rather than
    /// reaching into `SiteWindowModel` directly, since this view is only ever handed `DeployModel`.
    let onConnectDomain: () -> Void
    /// Opens Site Settings on the Social tab, where the owner signs in to Bluesky again (#1485).
    let onOpenSocialSettings: () -> Void
    /// Whether the raw log is on screen. Off by default; the owner opens it with Show Details.
    @State private var showsDetails = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            failureSummarySection
            if hasFailureSummaryContent {
                Divider()
            }
            if showsDetails {
                logScroller
            } else {
                Spacer(minLength: 0)
            }
            Divider()
            footer
        }
        .frame(maxWidth: .infinity)
        .frame(height: 320)
        .background(.regularMaterial)
        // VoiceOver live region: announce the deploy start ("Deploying <site>") and the terminal
        // transition (running → succeeded / failed), not every appended log line. A non-sighted
        // user who has navigated away from the drawer hears start and outcome; the streaming
        // lines stay silent to keep speech usable. Attached to the drawer, not the log, because
        // the log is hidden until Show Details and these must fire either way.
        .onChange(of: model.phase) { oldPhase, newPhase in
            guard AppSettings.shared.announcesLiveUpdates else { return }
            if let announcement = LiveRegionAnnouncer.deployAnnouncement(
                from: activity(for: oldPhase), to: activity(for: newPhase)) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
        // The one mid-flight exception: warn *once* when the deploy first writes to stderr, so a
        // failing deploy is flagged before its terminal state — without announcing every line.
        .onChange(of: stderrLineCount) { previous, current in
            guard AppSettings.shared.announcesLiveUpdates else { return }
            if let announcement = LiveRegionAnnouncer.deployStderrAnnouncement(
                previousStderrCount: previous, currentStderrCount: current) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 10) {
            statusIcon
            VStack(alignment: .leading, spacing: 1) {
                Text(headerTitle).font(.headline)
                if case .succeeded(let url, _) = model.phase {
                    // The header says the outcome ("Published"); the public address follows it.
                    Link(url.absoluteString, destination: url).font(.caption)
                }
                if let subtitle = headerSubtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                if case .failed(let reason, let exit) = model.phase,
                   let detail = OwnerFacingCopy.operation(reason: reason, exitCode: exit).detail {
                    FailureDetailsView(detail: detail)
                }
                // The named step in owner terms ("Step 2 of 4: Checking your site for problems"),
                // not the raw milestone label, which names the machinery.
                if case .running = model.phase,
                   let step = DeployPanelProgress.step(
                       currentMilestonePhase: model.currentMilestonePhase,
                       milestoneInProgress: model.currentMilestone != nil) {
                    Text(Self.caption(for: step)).font(.caption).foregroundStyle(.secondary)
                }
                // #2322 review: a Stop pressed just as the upload began can't take effect; say so.
                if case .running = model.phase, model.stopCameTooLate {
                    Text("Too late to stop: your changes are already going online.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if case .succeeded = model.phase, case .dirty = model.sourceBundleStatus {
                    Text("Recent changes aren't in the copy used by CMS Mode yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if case .succeeded = model.phase, let renamed = model.automaticallyRenamedTo {
                    // #2291: the owner wasn't asked, so say what changed and why.
                    Text("Another site on your Cloudflare account already used this site's name, so Anglesite published it as “\(renamed)”. Visitors see this name in your site's address until you connect your own.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if case .succeeded = model.phase, case .notConnected(let hostname) = model.domainAttachStatus {
                    Text("\(hostname) doesn't lead to your site yet. Point the address to Cloudflare at the company you bought it from, then publish again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // Mirrors the `.notConnected` caption above. The conflict sheet
                // (`domainConflictPresented`) only fires for a foreground deploy, so a conflict
                // discovered during a background/automatic deploy would otherwise never reach the
                // user at all — this caption is the fallback that survives past that gate.
                if case .succeeded = model.phase, case .conflict(let hostname, let ownedBy) = model.domainAttachStatus {
                    Text("\(hostname) is already connected to another site (\(ownedBy)) — not used this time.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // Markdown for Agents (#1247) requires a Cloudflare Pro plan or higher — surfaced
                // so a Free-plan owner who turned the toggle on learns it isn't actually taking
                // effect. The result doesn't carry the cause, so the copy names the plan
                // requirement without claiming it is the reason (#2292). A failed opt-out gets its
                // own sentence: the feature may still be on, and the plan has nothing to do with it.
                if case .succeeded = model.phase, case .failed(let hostname, let enabling) = model.markdownForAgentsStatus {
                    Group {
                        if enabling {
                            Text("Your site is published, but Anglesite couldn't turn on Markdown for Agents for \(hostname). It needs a Cloudflare Pro plan or higher. If your plan has it, publish again.")
                        } else {
                            Text("Your site is published, but Anglesite couldn't turn off Markdown for Agents for \(hostname). It may still be on. Publish again to retry.")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if case .succeeded = model.phase, model.inboxStorageFailed {
                    Label("Your site is published, but it can't receive messages from visitors yet: Anglesite couldn't make the storage for them on Cloudflare. Sign in again in Settings ▸ Advanced, then publish again.", systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.status(.warning))
                        .font(.caption)
                }
                if case .succeeded = model.phase, model.skippedBluesky {
                    HStack(spacing: 4) {
                        Text("Bluesky was skipped. Sign in there again, and your next publish sends what was skipped.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Open Social Settings") { onOpenSocialSettings() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
                // First-publish nudge (#1180): shown exactly once, on the deploy that flips
                // `SiteSettings.workerDeployed` from unset to set (#1960). `wasFirstDeploy`
                // structurally cannot be true again for this site afterward, so this line cannot
                // reappear on a later deploy — no separate "already prompted" flag is needed.
                // Gated on `domainAttachStatus` too: the sheet is reachable before a first
                // Publish (via the permanent menu item), so an owner can already have declared
                // `DOMAIN_CHOICE=transfer` going into their first deploy — in which case the
                // `.notConnected`/`.conflict` captions above already report the outcome, and this
                // nudge would otherwise contradict them by asking the owner to connect a domain
                // they just tried to. `.skipped` is the common case (default `DOMAIN_CHOICE=later`);
                // `nil` covers a background/automatic first deploy where the attach callback never
                // fired.
                if case .succeeded = model.phase, model.wasFirstDeploy,
                   model.domainAttachStatus == nil || model.domainAttachStatus == .skipped {
                    HStack(spacing: 4) {
                        Text("Your site is live. Connect a domain?")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Connect a Domain…", action: onConnectDomain)
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
            Spacer()
            if case .succeeded(let url, _) = model.phase {
                // Standard share affordance for the deployed URL (#523) — its share sheet includes
                // a Copy action, so a separate "Copy URL" button would just duplicate it (#1078).
                ShareLink(item: url)
                    .labelStyle(.iconOnly)
                    .help("Share the published site's URL")
                    .accessibilityLabel("Share published URL")
                Button("Open in Browser") {
                    NSWorkspace.shared.open(url)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityHint("Opens \(url.absoluteString)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch model.phase {
        case .running:
            PhaseProgressStrip(
                filledCount: DeployPanelProgress.filledCount(
                    currentMilestonePhase: model.currentMilestonePhase, succeeded: false
                ),
                size: .compact
            )
            .accessibilityLabel("Publishing")
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green).font(.title3)
                .accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(.red).font(.title3)
                .accessibilityHidden(true)
        case .canceled:
            // Not red: stopping removed nothing (Meridian keeps red for removing data).
            Image(systemName: "stop.circle")
                .foregroundStyle(.secondary).font(.title3)
                .accessibilityHidden(true)
        case .idle, .blocked, .workerNameConflict, .domainConfigDrift:
            Image(systemName: "shippingbox").font(.title3)
                .accessibilityHidden(true)
        }
    }

    private var headerTitle: String {
        switch model.phase {
        case .running: return "Publishing \(siteName)…"
        case .succeeded: return "Published"
        case .failed: return "Couldn't publish"
        case .canceled: return String(localized: "Publishing stopped")
        case .idle, .blocked, .workerNameConflict, .domainConfigDrift: return siteName
        }
    }

    /// "Step 2 of 4: Checking your site for problems" — the words for each
    /// `DeployPanelProgress.Step.Kind`, which AnglesiteCore leaves to the app so they localize.
    static func caption(for step: DeployPanelProgress.Step) -> String {
        let title: String
        switch step.kind {
        case .preparingPages: title = String(localized: "Preparing your pages")
        case .checkingSite: title = String(localized: "Checking your site for problems")
        case .puttingOnline: title = String(localized: "Putting your site online")
        case .finishingUp: title = String(localized: "Finishing up")
        case .notifyingOtherSites: title = String(localized: "Telling other sites about your changes")
        }
        return String(localized: "Step \(step.number) of \(step.total): \(title)")
    }

    private var headerSubtitle: String? {
        switch model.phase {
        case .succeeded(_, let duration):
            return String(format: "Finished in %.1f seconds", duration)
        case .failed(let reason, let exit):
            return OwnerFacingCopy.operation(reason: reason, exitCode: exit).summary
        case .canceled:
            return String(localized: "Nothing on your site changed. New changes wait until you choose Publish Site.")
        default:
            return nil
        }
    }

    /// True when `failureSummarySection` renders content (spinner or a summary) — drives the
    /// separator below it so the summary and the raw log don't run together visually.
    private var hasFailureSummaryContent: Bool {
        if case .failed = model.phase {
            return model.summarizing || model.failureSummary != nil
        }
        return false
    }

    @ViewBuilder
    private var failureSummarySection: some View {
        if case .failed = model.phase {
            if model.summarizing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Summarizing…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            } else if let s = model.failureSummary {
                VStack(alignment: .leading, spacing: 6) {
                    // Says where it ran, with no sparkles (Meridian ▸ "Working with the assistant").
                    Label("Written on this Mac by Apple Intelligence. Check it against the details.",
                          systemImage: "text.alignleft")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(s.summary).font(.callout)
                    if !s.likelyCause.isEmpty {
                        Text("Likely cause: \(s.likelyCause)").font(.callout).foregroundStyle(.secondary)
                    }
                    if !s.suggestedFix.isEmpty {
                        Text("Suggested fix: \(s.suggestedFix)").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .textSelection(.enabled)
                .accessibilityElement(children: .combine)
            }
            // failureSummary == nil && !summarizing → render nothing; the raw reason/log already shows.
        }
    }

    private var logScroller: some View {
        // Auto-scroll to the latest line as the log streams in. ScrollViewReader anchors on the
        // last line's id; on each append we scroll to it.
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(model.logLines) { line in
                        Text(line.text)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(line.stream == .stderr ? Color.red : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                            // stderr is conveyed in red; name it so VoiceOver doesn't lose that.
                            .accessibilityLabel(line.stream == .stderr ? "Error: \(line.text)" : line.text)
                    }
                    if model.logLines.isEmpty {
                        Text("Waiting for output…")
                            .font(.caption).foregroundStyle(.tertiary)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(Color(NSColor.textBackgroundColor))
            // Opening Show Details mid-publish lands on the newest line, not the first.
            .onAppear {
                if let last = model.logLines.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            .onChange(of: model.logLines.count) { _, _ in
                if let last = model.logLines.last {
                    withAnimation(.linear(duration: 0.1)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    /// Number of stderr lines captured so far — drives the one-shot first-error warning.
    private var stderrLineCount: Int {
        model.logLines.lazy.filter { $0.stream == .stderr }.count
    }

    /// Collapses the app-target `DeployModel.Phase` onto the announceable substrate the decider
    /// understands. `idle`, `blocked`, `workerNameConflict`, and `domainConfigDrift` are all
    /// pre-output states → `.inactive`.
    private func activity(for phase: DeployModel.Phase) -> LiveRegionAnnouncer.DeployActivity {
        switch phase {
        case .running: return .running(site: siteName)
        case .succeeded(let url, _): return .succeeded(url: url.absoluteString)
        case .failed(let reason, let exit):
            return .failed(reason: OwnerFacingCopy.operation(reason: reason, exitCode: exit).summary)
        case .canceled: return .canceled
        case .idle, .blocked, .workerNameConflict, .domainConfigDrift: return .inactive
        }
    }

    /// Copy log is useful on any terminal outcome — even a successful deploy can carry warnings
    /// (e.g. an Astro deprecation notice) worth reporting. Not offered mid-flight (`.running`)
    /// since the log is still streaming.
    private var canCopyLog: Bool {
        switch model.phase {
        case .succeeded, .failed, .canceled: return true
        case .idle, .running, .blocked, .workerNameConflict, .domainConfigDrift: return false
        }
    }

    /// Presses Stop Publishing; if the upload already began, VoiceOver hears why nothing stopped
    /// (the caption under the title says the same for everyone).
    private func stopPublishing() {
        guard !model.cancelPublish(), model.stopCameTooLate,
              AppSettings.shared.announcesLiveUpdates else { return }
        AccessibilityNotification.Announcement(
            String(localized: "Too late to stop: your changes are already going online.")).post()
    }

    /// Cancel is offered only while it can still work (#2315): a publish the owner started, while
    /// the site is being built or checked. `runIsCancellable` goes false the moment the gate
    /// commits to the upload — before the "Putting your site online" milestone, which can follow
    /// a network round trip (#2322 review) — and `DeployModel.cancelPublish()` refuses a press
    /// that still loses the race.
    private var showsStopPublishing: Bool {
        guard model.isRunning, model.runIsCancellable,
              let step = DeployPanelProgress.step(currentMilestonePhase: model.currentMilestonePhase)
        else { return false }
        switch step.kind {
        case .preparingPages, .checkingSite: return true
        case .puttingOnline, .finishingUp, .notifyingOtherSites: return false
        }
    }

    private var footer: some View {
        HStack {
            Button(showsDetails ? "Hide Details" : "Show Details") {
                showsDetails.toggle()
            }
            if model.cancelRequested {
                Button("Stopping…") {}
                    .disabled(true)
            } else if showsStopPublishing {
                // Named by outcome, and bordered: stopping removes nothing. Not the Esc
                // shortcut — Esc keeps meaning Hide, which leaves the publish running.
                Button("Stop Publishing") { stopPublishing() }
                    // ⌘. is the Mac's "stop this operation" shortcut; Esc stays Hide.
                    .keyboardShortcut(".", modifiers: .command)
                    .help("Stop before anything goes public. Your edits stay saved.")
            }
            if canCopyLog {
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.logText, forType: .string)
                }
            }
            Spacer()
            Button(model.isRunning ? "Hide" : "Dismiss") {
                model.dismissDrawer()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
