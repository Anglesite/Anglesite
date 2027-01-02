import AnglesiteCore
import AnglesiteShellCore
import AnglesiteSiteModel
import Foundation
import WinAppSDK
import WinUI
import WindowsFoundation

/// File > Join a Site…: a person chooses a site that their team edits, and gets a full copy on this PC.
///
/// Until the app is registered with GitHub (`GitHubAppRegistration.anglesite`), the person pastes a token in
/// place of "Sign In with GitHub".
@MainActor
final class JoinDialog {
    private let model: JoinSiteModel
    private let id: WindowId
    private let dialog = ContentDialog()
    private let all = StackPanel()
    private let token = PasswordBox()
    private let list = ListView()
    private var joined: SiteStore.Site?
    /// What the dialog shows. The same again stays as it is, because a part of it can have the keyboard.
    private var shown: Shown?

    private struct Shown: Equatable {
        let step: JoinSiteModel.Step
        let failure: JoinSiteModel.Failure?
        let folder: URL
        let isCheckingToken: Bool
        /// Whether a download runs, and not the check of its files.
        let isDownloading: Bool
    }

    private let bar = ProgressBar()
    private let received = TextBlock()

    private init(id: WindowId, register: @escaping @MainActor @Sendable (AnglesitePackage) async throws -> SiteStore.Site) {
        self.id = id
        model = JoinSiteModel(
            folder: AppSettings.shared.sitesRoot, onConnected: { AppSettings.shared.gitHubAccount = $0 }, register: register)
        all.spacing = 12
        token.header = "GitHub token"
        token.passwordChanged.addHandler { [weak self] _, _ in
            ui {
                guard let self else { return }
                self.model.token = self.token.password
                self.dialog.isPrimaryButtonEnabled = self.canSignIn
            }
        }
        try? AutomationProperties.setName(list, "Sites")
        list.selectionMode = .single
        list.maxHeight = 260
        list.selectionChanged.addHandler { [weak self] _, _ in
            ui {
                guard let self, let sites = self.model.answer?.sites, sites.indices.contains(Int(self.list.selectedIndex)) else { return }
                self.model.selection = sites[Int(self.list.selectedIndex)].id
                self.nameJoin()
            }
        }
        try? AutomationProperties.setName(bar, "Progress")
    }

    /// - Parameters:
    ///   - window: Where to show it.
    ///   - id: The same window for Windows itself.
    ///   - register: Puts the new site on the list of sites.
    /// - Returns: The site to open, or `nil` for none.
    static func show(
        in window: Window, id: WindowId, register: @escaping @MainActor @Sendable (AnglesitePackage) async throws -> SiteStore.Site
    ) async -> SiteStore.Site? {
        let all = JoinDialog(id: id, register: register)
        return await all.show(in: window)
    }

    private func show(in window: Window) async -> SiteStore.Site? {
        dialog.xamlRoot = window.content.xamlRoot
        dialog.title = TeamWords.joinTitle
        dialog.content = all
        dialog.closeButtonText = "Cancel"
        dialog.defaultButton = .primary
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            ui { self?.goOn() }
        }
        dialog.secondaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            ui { self?.model.start() }
        }
        dialog.closing.addHandler { [weak self] _, args in
            ui {
                // Cancel ends a download, and the list comes back.
                guard let self, self.joined == nil, self.model.isJoining else { return }
                args?.cancel = true
                self.model.cancelJoin()
            }
        }
        model.start()
        let watch = Watch { [weak self] in self?.update() }
        _ = try? await dialog.showAsync().get()
        watch.stop()
        model.close()
        return joined
    }

    private var canSignIn: Bool { !model.isCheckingToken && !model.token.allSatisfy(\.isWhitespace) }

    private func goOn() {
        if model.step == .signIn { Task { await model.submitToken() } } else {
            model.joinSelected { [weak self] site in
                self?.joined = site
                try? self?.dialog.hide()
            }
        }
    }

    // MARK: The steps

    private func update() {
        if case .joining(let site) = model.step { show(model.received, of: site.size) }
        let now = Shown(
            step: model.step, failure: model.failure, folder: model.folder, isCheckingToken: model.isCheckingToken,
            isDownloading: model.received != nil)
        guard now != shown else { return }
        shown = now
        all.children.clear()
        dialog.primaryButtonText = ""
        dialog.secondaryButtonText = ""
        dialog.isPrimaryButtonEnabled = true
        switch model.step {
        case .signIn: signIn()
        case .loading: TeamDetails.progress(TeamWords.loading, in: all)
        case .sites: sites()
        case .joining(let site):
            guard model.received != nil else { return TeamDetails.progress(TeamWords.checkingFiles, in: all) }
            let title = wrapped("Downloading “\(site.name)”…")
            all.children.append(title)
            all.children.append(bar)
            all.children.append(received)
            announce(title.text, from: title)
        }
        let line = "join: \(name(of: model.step))\(model.failure.map { ", \(TeamWords.failure($0).summary)" } ?? "")"
        Task { await LogCenter.shared.append(source: "window", level: .info, text: line) }
    }

    private func name(of step: JoinSiteModel.Step) -> String {
        switch step {
        case .signIn: "sign-in"
        case .loading: "loading"
        case .sites: "\(model.answer?.sites.count ?? 0) sites"
        case .joining: "joining"
        }
    }

    private func signIn() {
        all.children.append(wrapped(TeamWords.signIn))
        failure()
        all.children.append(wrapped(TeamWords.token))
        let link = HyperlinkButton()
        link.content = TeamWords.createToken
        link.onClick { WindowsShell.openInBrowser(TeamWords.tokenPage) }
        all.children.append(link)
        all.children.append(token)
        token.isEnabled = !model.isCheckingToken
        dialog.primaryButtonText = "Sign In"
        dialog.isPrimaryButtonEnabled = canSignIn
        if model.failure != nil { _ = try? token.focus(.programmatic) }
    }

    private func sites() {
        guard let answer = model.answer else { return failure() }
        token.password = ""
        all.children.append(wrapped(TeamWords.signedIn(answer.person.login)))
        all.children.append(link("Use Another Account…") { [weak self] in self?.model.signInAgain() })
        if answer.sites.isEmpty {
            all.children.append(wrapped(TeamWords.noSites(answer.person.login)))
        } else {
            // Without this, the new rows would choose another site.
            let selection = model.selection
            list.items.clear()
            for site in answer.sites { list.items.append(row(site)) }
            list.selectedIndex = Int32(answer.sites.firstIndex { $0.id == selection } ?? -1)
            all.children.append(list)
            all.children.append(wrapped(TeamWords.firstDownload))
            all.children.append(wrapped(TeamWords.folder(model.folder), style: "CaptionTextBlockStyle"))
            all.children.append(link("Change…") { [weak self] in self?.chooseFolder() })
        }
        failure()
        if answer.sites.isEmpty || model.failure != nil { dialog.secondaryButtonText = "Try Again" }
        nameJoin()
        if !answer.sites.isEmpty { _ = try? list.focus(.programmatic) }
    }

    private func nameJoin() {
        guard model.step == .sites else { return }
        let site = model.selected
        dialog.primaryButtonText = site.flatMap(model.siteHere) == nil ? "Join" : "Open"
        dialog.isPrimaryButtonEnabled = site != nil
    }

    private func row(_ site: GitHubSharedSites.Site) -> ListViewItem {
        let (name, id) = (wrapped(site.name), wrapped(site.id, style: "CaptionTextBlockStyle"))
        let detail = model.siteHere(site) != nil ? TeamWords.isHere : site.size.map(TeamWords.size) ?? ""
        let parts = StackPanel()
        parts.margin = Thickness(left: 0, top: 6, right: 0, bottom: 6)
        parts.children.append(name)
        if !detail.isEmpty { id.text += ", \(detail)" }
        parts.children.append(id)
        let item = ListViewItem()
        item.content = parts
        try? AutomationProperties.setName(item, "\(site.name), \(id.text)")
        return item
    }

    private func show(_ bytes: Int64?, of size: Int64?) {
        guard let bytes else { return }
        received.text = TeamWords.progress(bytes, of: size)
        bar.isIndeterminate = (size ?? 0) <= 0
        // GitHub gives the size only approximately, so the bar waits near its end.
        if let size, size > 0 { bar.value = min(Double(bytes) / Double(size), 0.98) * 100 }
    }

    private func chooseFolder() {
        Task {
            let picker = FolderPicker(id)
            picker.commitButtonText = "Choose"
            picker.suggestedStartLocation = .documentsLibrary
            do {
                guard let folder = try await picker.pickSingleFolderAsync().get() else { return }
                model.folder = URL(filePath: folder.path, directoryHint: .isDirectory)
            } catch {
                await LogCenter.shared.append(source: "window", level: .error, text: "the folder picker did not open: \(error)")
            }
        }
    }

    // MARK: Parts

    private func failure() {
        if let failure = model.failure { TeamDetails.show(TeamWords.failure(failure), in: all) }
    }

    private func link(_ title: String, _ action: @escaping @MainActor () -> Void) -> HyperlinkButton {
        let link = HyperlinkButton()
        link.content = title
        link.padding = Thickness()
        link.onClick(action)
        return link
    }
}
