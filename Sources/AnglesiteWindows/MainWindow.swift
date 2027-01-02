import AnglesiteCore
import AnglesiteShellCore
import AnglesiteSiteModel
import AnglesiteWindowsContainer
import Foundation
import UWP
import WinAppSDK
import WinUI
import WindowsFoundation

/// One window with a menu bar, a command bar, the list of pages, and the preview of one site, or what
/// the owner can do when there is no site or no preview.
@MainActor
final class MainWindow {
    private struct Site {
        let package: AnglesitePackage
        var id: String?
        var name: String
    }

    private let window = Window()
    /// The same window for Windows itself. `window.appWindow` makes a new object each time, and a handler
    /// that is added to an object which nobody keeps is never called.
    private lazy var appWindow: AppWindow = window.appWindow
    private let menu = MenuBarView()
    private let messages = InfoBar()
    private let list = PageListView()
    private let listColumn = ColumnDefinition()
    private let status = StatusView()
    private let settings = SettingsPane()
    private let settingsColumn = ColumnDefinition()
    private let preview = PreviewWebView(engine: MainWindow.engine)
    private lazy var editor = WindowEditor(page: preview, menu: menu, window: appWindow.id.value) { [weak self] in
        self?.say("The page did not change", $0.summary, .warning)
    }
    private lazy var team = WindowTeam(window: window)
    private static let engine = ShellModel.engineSource(programFolder: WindowsShell.programFolder)
    private var buttons: [ShellCommand: AppBarButton] = [:]

    private let app: Windows
    private let model: ShellModel
    private var site: Site?
    /// The tasks that end with the site: the list of pages and the start of the preview.
    private var watching: [Task<Void, Never>] = []
    private var starting: Task<Void, Never>?
    private var address: URL?
    /// The pages and posts of the site, and what the owner does with them.
    private var pages = SiteContents(tree: [])
    private var actions: SiteActions?
    private var pageSettings: PageSettings?
    /// The changes of pages that are not done yet, and the new address that the preview goes to. The list
    /// can get that page later than the preview, and until then the settings stay as they are.
    private var (actionCount, newRoute) = (0, String?.none)
    /// The last thing that the owner did with a page. The next one waits for it.
    private var lastAction: Task<Void, Never>?
    /// The end of this window, from the moment when it closes. Until then its container can still run.
    private(set) var closing: Task<Void, Never>?
    private var showsNoSite = false
    /// The part of the window that got the focus last.
    private var focusedArea: UIElement?
    /// The place to go back to from the full screen.
    private(set) var frame: WindowPlacement.Frame

    private var state = ShellState() {
        didSet {
            guard state != oldValue else { return }
            menu.update(state)
            for (command, button) in buttons { button.isEnabled = command.isEnabled(in: state) }
        }
    }
    private var showsPages = true {
        didSet { placeList() }
    }
    private var showsSettings = false {
        didSet { placeList() }
    }

    init(app: Windows, others: [WindowPlacement.Frame]) {
        self.app = app
        let container = app.container
        model = ShellModel { _ in
            LocalContainerSiteRuntime(ref: "HEAD", control: container, mcpClient: MCPClient(supervisor: .shared))
        }
        frame = .init(x: 0, y: 0, width: 0, height: 0)
        window.systemBackdrop = MicaBackdrop()
        window.content = content()
        place(WindowPlacement(frame: WindowPlacement.frame(saved: nil, others: others, on: screen(at: nil), scale: scale)))
        appWindow.changed.addHandler { [weak self] _, _ in ui { self?.noteFrame() } }
        window.closed.addHandler { [weak self] _, args in
            ui {
                guard let self, self.closing == nil else { return }
                args?.handled = true // the window stays until its container is down
                self.close()
            }
        }
        menu.perform = { [weak self] in self?.perform($0) }
        menu.openRecent = { [weak self] in self?.app.open($0.packageURL, from: self) }
        menu.update(state)
        menu.setChecked(.systemAppearance, true)
        menu.setChecked(.editPage, true)
        if Self.engine == nil { app.log("the block editor's script is missing, so pages only show", level: .error) }
        list.open = { [weak self] route in self?.leavePage { self?.preview.open(route: route) } }
        list.showMenu = { [weak self] in self?.showMenu(of: $0, at: $1) }
        settings.stylePane.changed = { [weak self] in self?.editor.watch() }
        settings.stylePane.register = { [weak self] in self?.actions?.register(style: $0) }
        settings.change = { [weak self] in self?.act($0) }
        settings.onFailure = { [weak self] in self?.say("The page did not change", $0.summary, .warning) }
        settings.chooseFile = { [weak self] in await self?.chooseFile($0) }
        editor.chooseFile = { [weak self] in await self?.chooseFile($0) }
        team.publish = { [weak self] in self?.perform(.publish) }
        team.open = { [weak self] route in self?.leavePage { self?.preview.open(route: route) } }
        team.teamChanged = { [weak self] in self?.state.hasTeam = $0 }
        editor.showFields = { [weak self] in self?.settings.show($0) }
        menu.edit = { [weak self] in self?.editor.perform($0) }
        menu.hasFocus = { [weak self] in self?.preview.keepFocus($0) }
        menu.goBack = { [weak self] in if let self, focusedArea == preview.view { preview.focus() } }
        preview.perform = { [weak self] name in
            if let command = ShellCommand(rawValue: name) { self?.perform(command) }
            if let command = EditCommand(id: name) { self?.editor.perform(command) }
            if name.hasPrefix(PageScript.menuPrefix) { self?.menu.open(String(name.dropFirst(PageScript.menuPrefix.count))) }
        }
        preview.pageChanged = { [weak self] in self?.pageChanged() }
        for area in [list.view, preview.view, status.view, settings.view] as [UIElement] {
            area.gotFocus.addHandler { [weak self] _, _ in ui { self?.focusedArea = area } }
        }
        placeList()
        showNoSite()
    }

    // MARK: Parts

    private func content() -> Grid {
        let bar = CommandBar()
        bar.defaultLabelPosition = .right
        for (command, symbol) in [(ShellCommand.back, Symbol.back), (.forward, .forward), (.reload, .refresh)] {
            let button = button(command.title, symbol)
            button.onClick { [weak self] in self?.perform(command) }
            buttons[command] = button
            button.isEnabled = false
            bar.primaryCommands.append(button)
        }
        bar.primaryCommands.append(AppBarSeparator())
        let browser = button(ShellCommand.openInBrowser.title, .globe)
        browser.onClick { [weak self] in self?.perform(.openInBrowser) }
        browser.isEnabled = false
        buttons[.openInBrowser] = browser
        bar.primaryCommands.append(browser)
        let light = AppBarButton()
        light.label = "Appearance"
        let icon = FontIcon()
        icon.glyph = "\u{E793}"
        light.icon = icon
        light.flyout = menu.flyout(.appearance)
        bar.primaryCommands.append(light)
        let settingsButton = button("Settings", .setting)
        settingsButton.onClick { [weak self] in self?.perform(.showSettings) }
        settingsButton.isEnabled = false
        buttons[.showSettings] = settingsButton
        bar.primaryCommands.append(settingsButton)
        try? AutomationProperties.setName(bar, "Commands")

        messages.isOpen = false
        messages.isClosable = true

        let place = Grid()
        place.children.append(preview.view)
        for part in editor.views { place.children.append(part) }
        place.children.append(status.view)
        let columns = Grid()
        columns.columnDefinitions.append(listColumn)
        columns.columnDefinitions.append(ColumnDefinition())
        columns.columnDefinitions.append(settingsColumn)
        for (index, part) in [list.view, place, settings.view as FrameworkElement].enumerated() {
            try? Grid.setColumn(part, Int32(index))
            columns.children.append(part)
        }

        let rows = Grid()
        // Not in the command bar: there, the buttons at its end would go out of sight.
        let top = Grid()
        for width in [GridUnitType.auto, .star] {
            let column = ColumnDefinition()
            column.width = GridLength(value: 1, gridUnitType: width)
            top.columnDefinitions.append(column)
        }
        top.children.append(menu.view)
        team.view.horizontalAlignment = .right
        try? Grid.setColumn(team.view, 1)
        top.children.append(team.view)
        for (index, part) in [top, bar, messages, columns as FrameworkElement].enumerated() {
            let row = RowDefinition()
            row.height = GridLength(value: 1, gridUnitType: index == 3 ? .star : .auto)
            rows.rowDefinitions.append(row)
            try? Grid.setRow(part, Int32(index))
            rows.children.append(part)
        }
        for command in ShellCommand.allCases {
            for shortcut in command.shortcuts {
                for key in shortcut.accelerators({ [weak self] in self?.perform(command) }) {
                    rows.keyboardAccelerators.append(key)
                }
            }
        }
        for command in EditCommand.all where command.keyUse == .window {
            for shortcut in command.shortcuts {
                for key in shortcut.accelerators({ [weak self] in self?.editor.perform(command) }) { rows.keyboardAccelerators.append(key) }
            }
        }
        // A list takes each Enter for itself, also the one with Alt, before the keys above are looked at.
        rows.previewKeyDown.addHandler { [weak self] _, args in
            guard let args, args.key == .enter, args.keyStatus.isMenuKeyDown else { return }
            args.handled = true
            ui { self?.perform(.showSettings) }
        }
        // The menus show the keys. Without this, Windows shows all of them at the pointer.
        rows.keyboardAcceleratorPlacementMode = .hidden
        return rows
    }

    /// The list of pages and the settings are there only with a site.
    private func placeList() {
        let isThere = showsPages && site != nil
        listColumn.width = GridLength(value: isThere ? 280 : 0, gridUnitType: .pixel)
        list.view.visibility = isThere ? .visible : .collapsed
        menu.setChecked(.showPages, showsPages)
        let hasSettings = showsSettings && site != nil
        settingsColumn.width = GridLength(value: hasSettings ? 320 : 0, gridUnitType: .pixel)
        settings.view.visibility = hasSettings ? .visible : .collapsed
        menu.setChecked(.showSettings, showsSettings)
        editor.watch()
    }

    private func button(_ label: String, _ symbol: Symbol) -> AppBarButton {
        let button = AppBarButton()
        button.label = label
        button.icon = SymbolIcon(symbol)
        return button
    }

    /// Shows a short message above the page, until the owner closes it.
    private func say(_ title: String, _ text: String, _ severity: InfoBarSeverity) {
        messages.title = title
        messages.message = text
        messages.severity = severity
        messages.isOpen = true
        app.log("message bar: \(title). \(text)")
    }

    private func show(_ content: StatusView.Content) {
        preview.view.visibility = .collapsed
        status.view.visibility = .visible
        showsNoSite = false
        status.show(content)
        app.log("status: \(content.heading)")
    }

    // MARK: Window

    func activate() { try? window.activate() }

    /// Hides the window at once, and closes it when its container is down.
    func close() {
        guard closing == nil else { return }
        app.log("the window of \(site?.name ?? "no site") closes")
        savePlacement()
        try? appWindow.hide()
        closing = Task {
            // Both end as they should, also without the window.
            _ = await finishes(within: .seconds(20)) { await self.join?.end() }
            _ = await finishes(within: .seconds(300), team.finishPublish)
            // A hidden window must not stay for ever, whatever the container does.
            let isDown = await finishes(within: .seconds(20)) {
                await self.saveChanges()
                self.end()
                await self.model.stopCurrent()
            }
            if !isDown {
                app.log("the container did not stop in 20 seconds, so the window closes without it", level: .error)
                end()
            }
            app.didClose(self)
            // Not in this task: WinUI can run a message loop of its own while it closes a window, and the
            // main actor does nothing for the other windows until a task ends.
            _ = try? window.dispatcherQueue.tryEnqueue { [self] in
                ui {
                    try? window.close()
                    app.log("the window of \(site?.name ?? "no site") is closed")
                }
            }
        }
    }

    /// Does something, and says whether it ended in time. It goes on also after that.
    private func finishes(within limit: Duration, _ work: @escaping @MainActor () async -> Void) async -> Bool {
        let (ends, end) = AsyncStream<Bool>.makeStream()
        Task {
            await work()
            end.yield(true)
        }
        Task {
            try? await Task.sleep(for: limit)
            end.yield(false)
        }
        for await isInTime in ends { return isInTime }
        return false
    }

    /// Saves what the owner typed a moment ago, which needs the container.
    private func saveChanges() async {
        await settings.save()
        await lastAction?.value
        await editor.save()
    }

    /// The last time that the preview left its page. The next one waits for it.
    private var leaving: Task<Void, Never>?
    private var leaveCount = 0

    /// Leaves the page in the preview, and first saves what the owner typed on it.
    private func leavePage(_ go: @escaping @MainActor () -> Void) {
        let before = leaving
        leaving = Task {
            await before?.value
            if await !finishes(within: .seconds(2), saveChanges) { app.log("the last changes were not saved in 2 seconds", level: .warn) }
            leaveCount += 1
            go()
        }
    }

    private var id: WindowId { appWindow.id }
    private var scale: Double { WindowsShell.scale(ofWindow: id.value) }

    private func screen(at frame: WindowPlacement.Frame?) -> WindowPlacement.Frame {
        let area = frame.flatMap { frame in
            try? DisplayArea.getFromRect(
                RectInt32(x: Int32(frame.x), y: Int32(frame.y), width: Int32(frame.width), height: Int32(frame.height)),
                .nearest)
        } ?? (try? DisplayArea.getFromWindowId(id, .nearest))
        let work = area?.workArea ?? RectInt32(x: 0, y: 0, width: 1280, height: 800)
        return .init(x: Int(work.x), y: Int(work.y), width: Int(work.width), height: Int(work.height))
    }

    private func place(_ placement: WindowPlacement) {
        frame = placement.frame
        try? appWindow.moveAndResize(
            RectInt32(x: Int32(frame.x), y: Int32(frame.y), width: Int32(frame.width), height: Int32(frame.height)))
        if placement.isMaximized { try? (appWindow.presenter as? OverlappedPresenter)?.maximize() }
    }

    private func noteFrame() {
        guard closing == nil, (appWindow.presenter as? OverlappedPresenter)?.state == .restored else { return }
        let (position, size) = (appWindow.position, appWindow.size)
        frame = .init(x: Int(position.x), y: Int(position.y), width: Int(size.width), height: Int(size.height))
    }

    private func savePlacement() {
        guard let id = site?.id else { return }
        let isMaximized = (appWindow.presenter as? OverlappedPresenter)?.state == .maximized
        do {
            try app.placements.save(
                WindowPlacement(frame: frame, isMaximized: isMaximized, showsPages: showsPages, showsSettings: showsSettings, route: preview.location.route), for: id)
        } catch {
            app.log("The window's place was not saved: \(error)", level: .warn)
        }
    }

    // MARK: Site

    var hasSite: Bool { site != nil }

    func hasSite(at url: URL) -> Bool {
        site?.package.url.standardizedFileURL.path(percentEncoded: false).lowercased()
            == url.standardizedFileURL.path(percentEncoded: false).lowercased()
    }

    func show(recent sites: [SiteStore.Site]) {
        menu.show(recent: sites)
        // Not over the reason why a site didn't open.
        if showsNoSite { showNoSite() }
    }

    /// The first thing that a new window does.
    func start(with package: AnglesitePackage?, after before: Task<Void, Never>?) {
        if let package { return open(package, after: before) }
        if let host = LANTestHost.read() { Task { await show(host) } }
    }

    private func showNoSite() {
        let nothing = PreviewStatus.noSite
        window.title = nothing.windowTitle
        show(.init(
            heading: nothing.heading ?? "", text: "Open a site to see it and to work on it.",
            buttons: [ShellCommand.openSite, .joinSite].map { command in
                .init(title: command.title) { [weak self] in self?.perform(command) }
            },
            recent: RecentSites.select(from: app.recent, limit: 5).filter(\.isValid).map { site in
                .init(title: site.name) { [weak self] in self?.app.open(site.packageURL, from: self) }
            }))
        showsNoSite = true
    }

    /// Opens a site in this window, which has none yet.
    ///
    /// - Parameters:
    ///   - package: The site.
    ///   - before: The end of another window that had the site. Both use the same container.
    func open(_ package: AnglesitePackage, after before: Task<Void, Never>?) {
        site = Site(package: package, name: package.url.deletingPathExtension().lastPathComponent)
        state.hasSite = true
        window.title = "\(site?.name ?? "") - Anglesite"
        show(starting(.starting(name: site?.name ?? "", step: .boot)))
        let undoManager = UndoManager()
        let actions = SiteActions(source: package.sourceURL, undoManager: undoManager)
        editor.start(undoManager, pageChanges: actions.running)
        actions.onFailure = { [weak self] in self?.say("The page did not change", $0.summary, .warning) }
        self.actions = actions
        watching.append(Task {
            do {
                let known = try await app.record(package)
                guard !Task.isCancelled else { return }
                site = Site(package: package, id: known.id, name: known.name)
                window.title = "\(known.name) - Anglesite"
                restore(app.placements.placement(for: known.id))
            } catch {
                return fail(ShellFailureCopy.openFailed(error).summary, "\(error)", canTryAgain: false)
            }
            await before?.value
            guard !Task.isCancelled else { return }
            startPreview()
            if let id = site?.id { startTeam(id, package) }
            for await pages in SitePages.updates(of: package) {
                show(pages)
                state.canAddPosts = SiteActions.canAddPosts(to: package.sourceURL)
                app.log("the list has \(pages.tree.count) entries at the top")
            }
        })
    }

    /// Gets what teammates publish, when several people edit the site.
    private func startTeam(_ id: String, _ package: AnglesitePackage) {
        team.start(
            siteID: id, package: package, shell: model, isEditing: { [weak self] in self?.hasUnsavedChanges ?? true },
            didChange: { [weak self] update in
                guard let self else { return }
                app.log("the team changed \(update.paths.count) files")
                actions?.forgetSteps(changing: update.paths)
                editor.update()
                showPageSettings()
                // The container has the packages of before.
                if update.packagesChanged { needsNewContainer = true }
                startNewContainer()
            })
    }

    /// Whether the person types, or has a change that isn't in the site's files yet.
    private var hasUnsavedChanges: Bool {
        editor.isEditingText || settings.hasUnsentText || actionCount > 0 || editor.hasRunningChanges
    }

    /// Whether the site has other packages than its container.
    private var needsNewContainer = false

    /// Starts the preview again for other packages. A publish needs its container until it ends.
    private func startNewContainer() {
        guard needsNewContainer, state.isReady, !team.model.publish.isRunning else { return }
        startPreview()
    }

    private func restore(_ placement: WindowPlacement?) {
        showsPages = placement?.showsPages ?? true
        showsSettings = placement?.showsSettings ?? false
        guard let placement else { return }
        if let route = placement.route { preview.open(route: route) }
        let others = app.open.filter { $0 !== self }.map(\.frame)
        var placed = placement
        placed.frame = WindowPlacement.frame(
            saved: placement.frame, others: others, on: screen(at: placement.frame), scale: scale)
        place(placed)
    }

    /// Ends all that runs for the site.
    private func end() {
        editor.stop()
        team.stop()
        starting?.cancel()
        watching.forEach { $0.cancel() }
        watching = []
    }

    // MARK: Preview

    /// Checks the PC, and starts the preview when it can run one.
    private func startPreview(after installation: PreviewSetup.Installation? = nil) {
        // The installer can end after the window is closed.
        guard let package = site?.package, closing == nil else { return }
        starting?.cancel()
        needsNewContainer = false
        let wasReady = state.isReady
        state.isReady = false
        starting = Task {
            if wasReady {
                let isSaved = await finishes(within: .seconds(5)) { await self.saveChanges() }
                if !isSaved { app.log("the last changes were not saved in 5 seconds", level: .warn) }
            }
            guard !Task.isCancelled else { return }
            editor.stop()
            do {
                let check = try await ContainerSetup.check()
                guard !Task.isCancelled else { return }
                if let setup = PreviewSetup(check, after: installation) { return show(setup) }
            } catch {
                guard !Task.isCancelled else { return }
                return fail("Anglesite couldn't ask Windows about its containers. Your site is unchanged.", "\(error)")
            }
            for await new in model.preview(of: package.url) {
                if Task.isCancelled { break }
                await show(new)
            }
        }
    }

    private func show(_ new: PreviewStatus) async {
        switch new {
        case .noSite: showNoSite()
        case .starting: show(starting(new))
        case .failed(_, let message): fail(message, nil)
        case .ready(_, let url):
            address = url
            status.view.visibility = .collapsed
            preview.view.visibility = .visible
            if let site = await model.current { editor.open(site) }
            guard await preview.show(site: url) else {
                return fail("Windows didn't start WebView2, its part that shows web pages. Restart your PC, and then try again.", nil)
            }
            state.isReady = true
            app.log("preview ready")
            startNewContainer()
        }
    }

    private func starting(_ status: PreviewStatus) -> StatusView.Content {
        var content = StatusView.Content(heading: status.heading ?? "", text: status.explanation ?? "", progress: .running)
        if case .starting(_, .download(let percent?)) = status { content.progress = .percent(percent) }
        return content
    }

    private func fail(_ message: String, _ detail: String?, canTryAgain: Bool = true) {
        if let detail { app.log(detail, level: .error) }
        state.isReady = false
        let open = StatusView.Content.Button(title: ShellCommand.openSite.title) { [weak self] in self?.perform(.openSite) }
        let again = StatusView.Content.Button(title: "Try Again") { [weak self] in self?.startPreview() }
        show(.init(
            heading: PreviewStatus.failed(name: "", message: "").heading ?? "", text: message,
            buttons: canTryAgain ? [again] : [open]))
        if !canTryAgain {
            // Nothing is open, so the next site can come into this window.
            end()
            site = nil
            state.hasSite = false
            actions = nil
            show(SiteContents(tree: []))
            placeList()
        }
    }

    private func show(_ setup: PreviewSetup) {
        show(.init(
            heading: setup.heading, text: setup.explanation, progress: setup == .turningOn ? .running : nil,
            buttons: setup.actions.map { action in
                .init(title: action.title) { [weak self] in self?.perform(action) }
            }))
    }

    private func perform(_ action: PreviewSetup.Action) {
        switch action {
        case .turnOn:
            show(PreviewSetup.turningOn)
            Task { startPreview(after: await ContainerSetup.turnOn()) }
        case .copyForAdministrator:
            do {
                try WindowsShell.copy(PreviewSetup.administratorText)
                say("Copied", "Send the text to the person who has the administrator's rights.", .success)
            } catch {
                app.log("the text was not copied: \(error)", level: .error)
                say("The text was not copied", "Another app uses the clipboard. Try again.", .error)
            }
        case .restart:
            WindowsShell.restart(openingWith: site.map { "\"\($0.package.url.path(percentEncoded: false))\"" } ?? "")
        case .checkAgain:
            startPreview()
        }
    }

    private func pageChanged() {
        state.canGoBack = preview.canGoBack
        state.canGoForward = preview.canGoForward
        list.select(route: preview.location.route ?? "/")
        let slash = CharacterSet(charactersIn: "/")
        if preview.location.route?.trimmingCharacters(in: slash) != newRoute?.trimmingCharacters(in: slash) { newRoute = nil }
        showPageSettings()
    }

    // MARK: Pages and posts

    private func show(_ new: SiteContents) {
        pages = new
        list.show(new.tree)
        showPageSettings()
    }

    /// Shows the settings of the page in the preview, from its file as it is now.
    private func showPageSettings() {
        let item = pages.item(at: preview.location.route ?? "/")
        state.page = item
        if let item, let actions {
            newRoute = nil
            if let pageSettings, pageSettings.item.file == item.file {
                pageSettings.update(item)
            } else if pageSettings?.hasLeft(item.file) != true {
                pageSettings = PageSettings(item, actions: actions)
            }
        } else if actionCount == 0, newRoute == nil, pageSettings?.isPage(at: preview.location.route ?? "/") != true {
            pageSettings = nil
        }
        settings.show(pageSettings)
    }

    /// Does something with a page, one after the other, and shows what came of it.
    private func act(_ action: @escaping @MainActor () async -> SiteActions.Outcome) {
        let earlier = lastAction
        actionCount += 1
        lastAction = Task {
            await earlier?.value
            defer {
                actionCount -= 1
                showPageSettings()
            }
            switch await action() {
            case .failed(let failure):
                if let detail = failure.detail { app.log(detail, level: .error) }
                say("The page did not change", failure.summary, .warning)
                // Takes back what the owner wrote in the settings.
                settings.show(pageSettings)
            case .done(let route?):
                app.log("page action done: \(route)")
                await show(newPage: route)
            case .done(nil):
                app.log("page action done")
            }
            editor.update()
        }
    }

    /// Opens a page that is new, or that has a new address. The preview needs a moment to find its file.
    private func show(newPage route: String) async {
        guard state.isReady, let address else { return }
        newRoute = route
        let before = leaveCount
        await PreviewNavigation.waits(for: PreviewNavigation.targetURL(base: address, route: route))
        // The owner can go to another page in that time.
        if leaveCount == before { preview.open(route: route) }
    }

    private func perform(_ command: ShellCommand, on item: SiteItem) {
        guard let actions else { return }
        switch command {
        case .duplicatePage: act { await actions.duplicate(item) }
        case .deletePage:
            Task {
                guard await PageDialogs.delete(item, in: window) else { return }
                act { [weak self] in
                    let outcome = await actions.delete(item)
                    if case .done = outcome, let self, state.page?.file == item.file { preview.open(route: "/") }
                    return outcome
                }
            }
        case .showSettings:
            if let route = item.route { leavePage { self.preview.open(route: route) } }
            showsSettings = true
        default: break
        }
    }

    /// The menu of a page in the list. A folder that is no page has none.
    private func showMenu(of page: URLTreeNode, at place: Point?) {
        guard let item = pages.item(of: page) else { return }
        let flyout = MenuFlyout()
        var itsState = state
        itsState.page = item
        for command in [ShellCommand.duplicatePage, .deletePage, .showSettings] {
            let entry = MenuFlyoutItem()
            entry.text = command.title
            entry.isEnabled = command.isEnabled(in: itsState)
            entry.onClick { [weak self] in self?.perform(command, on: item) }
            flyout.items.append(entry)
        }
        if let place { try? flyout.showAt(list.view, place) } else { try? flyout.showAt(list.view) }
    }

    private func chooseFile(_ kind: WYSIWYGMediaFileKind) async -> URL? {
        let picker = FileOpenPicker(id)
        picker.commitButtonText = "Choose"
        picker.suggestedStartLocation = kind == .image ? .picturesLibrary : .documentsLibrary
        for type in ShellFailureCopy.usableFiles(for: kind) { picker.fileTypeFilter.append(".\(type)") }
        do {
            return try await picker.pickSingleFileAsync().get().map { URL(filePath: $0.path) }
        } catch {
            app.log("the file picker did not open: \(error)", level: .error)
            say("Windows did not show its files", "Try again.", .error)
            return nil
        }
    }

    // MARK: Commands

    private func perform(_ command: ShellCommand) {
        guard command.isEnabled(in: state), closing == nil else { return }
        app.log("command: \(command.rawValue)")
        switch command {
        case .newPage:
            Task {
                guard let actions, let page = await PageDialogs.newPage(in: window) else { return }
                act { await actions.addPage(title: page.title, address: page.address) }
            }
        case .newPost:
            Task {
                guard let actions, let title = await PageDialogs.newPost(in: window) else { return }
                act { await actions.addPost(title: title) }
            }
        case .duplicatePage, .deletePage: if let page = state.page { perform(command, on: page) }
        case .showSettings: showsSettings.toggle()
        case .designSettings: Task { await showDesign() }
        case .publish:
            Task {
                await team.showPublish(after: {
                    if await finishes(within: .seconds(10), saveChanges) { return true }
                    say("Your last changes aren't saved yet", "Nothing was published. Wait a moment, then publish again.", .warning)
                    return false
                })
                startNewContainer()
            }
        case .openSite: Task { await chooseSite() }
        case .joinSite: Task { await joinSite() }
        case .newWindow: app.open(nil, from: nil)
        case .showInExplorer: if let site { WindowsShell.showInExplorer(site.package.url) }
        case .closeWindow: close()
        case .exit: app.exit()
        case .showPages: showsPages.toggle()
        case .nextArea: goToNextArea()
        case .systemAppearance: show(appearance: .system)
        case .lightAppearance: show(appearance: .light)
        case .darkAppearance: show(appearance: .dark)
        case .zoomIn: Task { await preview.zoom(by: 1.1) }
        case .zoomOut: Task { await preview.zoom(by: 1 / 1.1) }
        case .actualSize: Task { await preview.zoom(by: nil) }
        case .editPage:
            let isOn = !editor.isOn
            menu.setChecked(.editPage, isOn)
            editor.setOn(isOn)
        case .back: leavePage { self.preview.back() }
        case .forward: leavePage { self.preview.forward() }
        case .reload: leavePage { self.preview.reload() }
        case .openInBrowser: if let url = preview.shown ?? address { WindowsShell.openInBrowser(url) }
        case .restartPreview: startPreview()
        case .website: WindowsShell.openInBrowser(URL(string: "https://anglesite.dwk.io/")!)
        case .about: Task { await showAbout() }
        }
    }

    private func show(appearance: PreviewAppearance) {
        let all: [(ShellCommand, PreviewAppearance)] = [
            (.systemAppearance, .system), (.lightAppearance, .light), (.darkAppearance, .dark),
        ]
        for (command, its) in all { menu.setChecked(command, its == appearance) }
        Task { await preview.set(appearance: appearance) }
    }

    /// Moves the focus between the list of pages and the page, as F6 does in Windows' own apps.
    private func goToNextArea() {
        let areas: [UIElement] = [list.view, state.isReady ? preview.view : status.view, settings.view].filter { $0.visibility == .visible }
        let current = areas.firstIndex { $0 == focusedArea } ?? -1
        let next = areas[(current + 1) % areas.count]
        let target = (try? FocusManager.findFirstFocusableElement(next)) as? UIElement ?? next
        _ = try? target.focus(.keyboard)
    }

    private func chooseSite() async {
        let picker = FolderPicker(id)
        picker.commitButtonText = "Open Site"
        picker.suggestedStartLocation = .documentsLibrary
        do {
            guard let folder = try await picker.pickSingleFolderAsync().get() else { return }
            app.open(URL(filePath: folder.path), from: self)
        } catch {
            app.log("the folder picker did not open: \(error)", level: .error)
            say("Windows did not show its folders", "Try again.", .error)
        }
    }

    /// The dialog that downloads a team's site.
    private var join: JoinDialog?

    private func joinSite() async {
        guard join == nil else { return }
        let dialog = JoinDialog(id: id, register: { [app] in try await app.record($0) })
        join = dialog
        let new = await dialog.show(in: window)
        join = nil
        if let new, closing == nil { app.open(new.packageURL, from: self) }
    }

    private func showDesign() async {
        guard let package = site?.package else { return }
        let model = DesignSettingsModel(package: package, themes: ShellModel.themes(programFolder: WindowsShell.programFolder))
        if await DesignDialog.show(model, in: window) { app.log("the design is saved") }
    }

    private func showAbout() async {
        let dialog = ContentDialog()
        dialog.xamlRoot = window.content.xamlRoot
        dialog.title = "Anglesite"
        dialog.content = "The editor for your own website.\n\nThis is a test version for Windows."
        dialog.closeButtonText = "Close"
        dialog.defaultButton = .close
        _ = try? await dialog.showAsync().get()
    }

    // MARK: Test host

    /// The developers' option that shows a site of another computer (``LANTestHost``).
    private func show(_ host: LANTestHost) async {
        show(.init(heading: "Starting the Preview…", text: "It runs on \(host.configuration.host).", progress: .running))
        let runtime = host.makeRuntime()
        await runtime.start(siteID: "windows-test", siteDirectory: URL(filePath: "."))
        switch await runtime.state {
        case .ready(_, let url, _):
            site = Site(package: AnglesitePackage(url: URL(filePath: host.configuration.host)), name: "Test Host")
            state.hasSite = true
            showsPages = true
            await show(PreviewStatus.ready(name: "", url: url))
            do {
                show(SiteContents(tree: try await host.pages()))
                say("Preview from another computer", "This is for tests only. The site is on \(host.configuration.host).", .success)
            } catch {
                say("The list of pages did not open", "\(error)", .warning)
            }
        case .failed(_, let message): fail("The test host did not answer.", message, canTryAgain: false)
        default: break
        }
    }
}
