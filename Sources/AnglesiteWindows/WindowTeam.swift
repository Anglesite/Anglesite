import AnglesiteCore
import AnglesiteShellCore
import AnglesiteSiteModel
import Foundation
import WinUI
import WindowsFoundation

/// The team of a window's site, when several people edit it: what teammates publish comes in, and Publish
/// sends this person's changes. The top of the window shows both, and a site of one person shows nothing of it.
@MainActor
final class WindowTeam {
    /// The team's status and the publish status, for the top of the window.
    let view = StackPanel()
    let model: SharedSiteModel

    /// Asks the window to save what the person typed, and then to publish.
    var publish: () -> Void = {}
    /// Opens a page after a dialog closes.
    var open: (_ route: String) -> Void = { _ in }
    /// The site has a team, or has none any more.
    var teamChanged: (_ hasTeam: Bool) -> Void = { _ in }

    private let window: Window
    private let status = TeamButton()
    private let own = TeamButton()
    private let details = StackPanel()
    private var watch: Watch?
    private var registration: (siteID: String, generation: SourcePublishGateRegistry.Generation)?
    private var source: URL?
    private var said: String?

    init(window: Window) {
        self.window = window
        model = SharedSiteModel(publish: SharedSitePublishModel(
            fallbackMessage: TeamWords.fallbackMessage, didPublish: { [own] in announce(TeamWords.published, from: own.view) }))
        view.orientation = .horizontal
        view.verticalAlignment = .center
        view.margin = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        view.children.append(status.view)
        view.children.append(own.view)
        details.spacing = 10
        // Not new with each status, because it can have the keyboard.
        let checkNow = Button()
        checkNow.content = "Check Now"
        checkNow.onClick { [model] in model.checkNow() }
        let content = StackPanel()
        content.spacing = 10
        content.width = 300
        content.children.append(details)
        content.children.append(checkNow)
        let flyout = Flyout()
        flyout.content = content
        status.view.flyout = flyout
        own.view.onClick { [weak self] in
            guard let self else { return }
            if case .failed = model.publish.live { model.publish.liveFailurePresented = true } else { publish() }
        }
        view.visibility = .collapsed
    }

    /// Starts for the site of the window. It does nothing for a site of one person.
    ///
    /// - Parameters:
    ///   - siteID: The site.
    ///   - package: Its package.
    ///   - shell: The window's model, whose container runs the safety check.
    ///   - isEditing: Whether the person types on the page.
    ///   - didChange: Shows what a teammate's publish changed.
    func start(
        siteID: String, package: AnglesitePackage, shell: ShellModel, isEditing: @escaping @MainActor @Sendable () -> Bool,
        didChange: @escaping @MainActor @Sendable (SharedSiteUpdater.Update) async -> Void
    ) {
        guard SharedSiteUpdater.isShared(configDirectory: package.configURL) else { return }
        registration = (siteID, SourcePublishGateRegistry.shared.register({ await shell.safetyCheck() }, for: siteID))
        source = package.sourceURL
        model.start(
            siteID: siteID, package: package, templateDirectory: ShellModel.template(programFolder: WindowsShell.programFolder),
            appVersion: ShellModel.version(programFolder: WindowsShell.programFolder), isEditing: isEditing, didChange: didChange)
        watch = Watch { [weak self] in self?.update() }
        teamChanged(model.publish.canPublish)
    }

    func stop() {
        guard let registration else { return }
        self.registration = nil
        SourcePublishGateRegistry.shared.unregister(siteID: registration.siteID, generation: registration.generation)
        watch?.stop()
        watch = nil
        model.stop()
        view.visibility = .collapsed
        said = nil
        teamChanged(false)
    }

    /// Whether the publish dialog is open, or opens now.
    private var isPublishing = false

    /// Shows the publish dialog, and what follows from it.
    ///
    /// - Parameter save: Saves what the person typed a moment ago, and says whether it could.
    func showPublish(after save: () async -> Bool) async {
        // A window can show only one dialog.
        guard !isPublishing else { return }
        isPublishing = true
        defer { isPublishing = false }
        guard await save() else { return }
        await model.publish.open()
        guard model.publish.sheetPresented else { return }
        let page = await PublishDialog.show(model.publish, in: window)
        model.publish.sheetDidClose()
        if let page { return open(page) }
        guard model.publish.findingsPresented, let findings = model.publish.findings, let source else { return }
        let route = await FindingsDialog.show(findings.failures, source: source, in: window)
        model.publish.findingsPresented = false
        if let route { open(route) }
    }

    /// Waits for a publish that runs now.
    func finishPublish() async {
        while model.publish.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func update() {
        guard let now = model.status else { return view.visibility = .collapsed }
        view.visibility = .visible
        let title = TeamWords.title(of: now)
        status.show(
            title, glyph: now.needsNewerApp ? "\u{E896}" : now.isWaiting ? "\u{E823}" : now.problem == nil ? "\u{E716}" : "\u{E8F8}",
            name: "Team status", help: explanation(of: now))
        showDetails(now)

        let publish = model.publish
        own.view.visibility = publish.canPublish ? .visible : .collapsed
        let (hasChanges, live) = (!publish.review.isEmpty, publish.live)
        let isFailed = if case .failed = live { true } else { false }
        own.show(
            TeamWords.title(hasChanges: hasChanges, live: live),
            glyph: isFailed ? "\u{E7BA}" : hasChanges ? "\u{E898}" : live == .building ? "\u{E895}" : "\u{E73E}",
            name: "Publish status", help: TeamWords.explanation(hasChanges: hasChanges, live: live))
        let line = "team: \(title) | \(TeamWords.title(hasChanges: hasChanges, live: live))"
        if line != said {
            said = line
            Task { await LogCenter.shared.append(source: "window", level: .info, text: line) }
        }
        if publish.liveFailurePresented { showNotLive(publish) }
    }

    /// Without Publish, the site is in a folder that OneDrive also changes, and nothing tries again.
    private func explanation(of now: SharedSiteSchedule.Status) -> String {
        model.publish.canPublish ? TeamWords.explanation(of: now) : TeamWords.inCloud
    }

    private func showDetails(_ now: SharedSiteSchedule.Status) {
        details.children.clear()
        details.children.append(wrapped(TeamWords.title(of: now), style: "BodyStrongTextBlockStyle"))
        details.children.append(wrapped(explanation(of: now)))
        if !now.openPaths.isEmpty { details.children.append(wrapped(TeamWords.sameText)) }
        if let problem = now.problem { details.children.append(TeamDetails.expander(problem)) }
        if let checkedAt = now.checkedAt { details.children.append(wrapped(TeamWords.checked(checkedAt), style: "CaptionTextBlockStyle")) }
    }

    private func showNotLive(_ publish: SharedSitePublishModel) {
        publish.liveFailurePresented = false
        let report = publish.liveReport
        Task {
            let all = StackPanel()
            all.spacing = 12
            for text in TeamWords.notLive { all.children.append(wrapped(text)) }
            let dialog = ContentDialog()
            dialog.xamlRoot = window.content.xamlRoot
            dialog.title = TeamWords.notLiveTitle
            dialog.content = all
            if report != nil { dialog.primaryButtonText = "Open the Report" }
            dialog.closeButtonText = "OK"
            dialog.defaultButton = .close
            // Another dialog can be open. The top of the window says it too.
            if (try? await dialog.showAsync().get()) == .primary, let report { WindowsShell.openInBrowser(report) }
        }
    }
}

/// One status at the top of the window: a symbol and some words, which are a button.
@MainActor
private final class TeamButton {
    let view = Button()
    private let icon = symbol("\u{E716}")
    private let title = TextBlock()

    init() {
        let parts = StackPanel()
        parts.orientation = .horizontal
        parts.spacing = 8
        icon.fontSize = 14
        title.maxWidth = 240
        title.textTrimming = .characterEllipsis
        parts.children.append(icon)
        parts.children.append(title)
        view.content = parts
        view.background = nil
        view.borderThickness = Thickness()
    }

    func show(_ text: String, glyph: String, name: String, help: String) {
        icon.glyph = glyph
        title.text = text
        try? AutomationProperties.setName(view, "\(name): \(text)")
        try? ToolTipService.setToolTip(view, help)
    }
}

@MainActor
enum TeamDetails {
    /// The technical text of a problem, which shows only when somebody opens it.
    static func expander(_ text: String) -> Expander {
        let words = wrapped(text, style: "CaptionTextBlockStyle")
        words.isTextSelectionEnabled = true
        let all = Expander()
        all.header = "Show Details"
        all.content = words
        all.horizontalAlignment = .stretch
        return all
    }

    /// A problem in red, with its technical text.
    static func show(_ failure: OwnerFailure, in panel: StackPanel) {
        let words = wrapped(failure.summary)
        words.foreground = brush("SystemFillColorCriticalBrush")
        panel.children.append(words)
        if let detail = failure.detail { panel.children.append(expander(detail)) }
        announce(failure.summary, from: words)
    }

    static func progress(_ text: String, in panel: StackPanel) {
        let bar = ProgressBar()
        bar.isIndeterminate = true
        try? AutomationProperties.setName(bar, "Progress")
        let words = wrapped(text)
        panel.children.append(words)
        panel.children.append(bar)
        announce(text, from: words)
    }
}
