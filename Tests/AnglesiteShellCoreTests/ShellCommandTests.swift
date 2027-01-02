import Testing
@testable import AnglesiteShellCore

@Suite("The commands and menus of the Windows app")
struct ShellCommandTests {
    @Test("the menus have each command one time")
    func eachCommandOnce() {
        let inMenus = ShellMenu.bar.flatMap(\.commands)
        #expect(inMenus.count == Set(inMenus).count)
        #expect(Set(inMenus) == Set(ShellCommand.allCases))
        #expect(Set(EditCommand.all).count == EditCommand.all.count)
    }

    @Test("no two commands have the same keys")
    func keysAreUnique() {
        let all = ShellCommand.allCases.flatMap(\.shortcuts) + EditCommand.all.flatMap(\.shortcuts)
        #expect(all.count == Set(all).count)
    }

    @Test("no two items of a menu have the same letter, and the letter is in the title")
    func accessKeys() {
        func check(_ menus: [ShellMenu]) {
            #expect(Set(menus.map(\.accessKey)).count == menus.count)
            for menu in menus {
                let items: [(title: String, key: Character)] = menu.items.flatMap { item -> [(String, Character)] in
                    switch item {
                    case .command(let command): [(command.title, command.accessKey)]
                    case .choice(let commands): commands.map { ($0.title, $0.accessKey) }
                    case .submenu(let sub): [(sub.title, sub.accessKey)]
                    case .edit(let command, let key): [(command.title, key)]
                    case .recentSites, .siteBlocks, .forms, .separator: []
                    }
                }
                #expect(Set(items.map(\.key)).count == items.count, "\(menu.title)")
                for item in items { #expect(item.title.uppercased().contains(item.key), "\(item.title)") }
                check(menu.items.compactMap { if case .submenu(let sub) = $0 { sub } else { nil } })
            }
        }
        check(ShellMenu.bar)
    }

    @Test("the keys have the words of Windows", arguments: [
        (ShellCommand.openSite, "Ctrl+O"), (.newWindow, "Ctrl+Shift+N"), (.back, "Alt+Left"), (.reload, "F5"), (.zoomIn, "Ctrl+Plus"),
    ])
    func shortcutText(command: ShellCommand, text: String) {
        #expect(command.shortcuts.first?.text == text)
    }

    @Test("each key has Windows' number, and the digits and signs of the number pad too")
    func virtualKeys() {
        #expect(ShellCommand.openSite.shortcuts.first?.virtualKeys == [0x4F])
        #expect(ShellCommand.reload.shortcuts.first?.virtualKeys == [0x74])
        #expect(ShellCommand.actualSize.shortcuts.first?.virtualKeys == [0x30, 0x60])
    }

    @Test("commands that need a site or a page are off without one")
    func enabled() {
        var state = ShellState()
        func on() -> Set<ShellCommand> { Set(ShellCommand.allCases.filter { $0.isEnabled(in: state) }) }
        #expect(on() == [.openSite, .joinSite, .newWindow, .closeWindow, .exit, .nextArea, .website, .about])
        state.hasSite = true
        #expect(on().isSuperset(of: [.showInExplorer, .restartPreview, .showPages, .newPage, .showSettings]))
        #expect(on().isDisjoint(with: [.newPost, .duplicatePage, .deletePage, .publish]))
        state.hasTeam = true
        #expect(on().contains(.publish))
        #expect(!on().contains(.reload))
        state.canGoBack = true
        #expect(!on().contains(.back), "the preview is not there yet")
        state.isReady = true
        #expect(on().isSuperset(of: [.reload, .back, .darkAppearance, .editPage]))
        #expect(!on().contains(.forward))
        state.canAddPosts = true
        state.page = SiteItem(id: "1", title: "Home", route: "/", file: "src/pages/index.astro")
        #expect(on().isSuperset(of: [.newPost, .duplicatePage]))
        #expect(!on().contains(.deletePage), "a site needs its home page")
        state.page = SiteItem(id: "2", title: "About", route: "/about", file: "src/pages/about.astro")
        #expect(on().contains(.deletePage))
    }
}

@Suite("The first start on a PC")
struct PreviewSetupTests {
    @Test("a PC with all parts shows the preview, whatever came before")
    func ready() {
        #expect(PreviewSetup(.ready) == nil)
        #expect(PreviewSetup(.ready, after: .done) == nil)
    }

    @Test("the next step comes from Windows' answer and the end of the installer")
    func steps() {
        #expect(PreviewSetup(.partsMissing) == .turnOn(declined: false))
        #expect(PreviewSetup(.partsMissing, after: .declined) == .turnOn(declined: true))
        #expect(PreviewSetup(.partsMissing, after: .needsRestart) == .restart)
        // The installer is done, and Windows still says that the part is missing.
        #expect(PreviewSetup(.partsMissing, after: .done) == .restart)
        #expect(PreviewSetup(.partsMissing, after: .failed) == .failed)
        #expect(PreviewSetup(.appTooOld, after: .done) == .appTooOld)
    }

    @Test("each step but the installer's own has something to press")
    func actions() {
        let steps: [PreviewSetup] = [.turnOn(), .turnOn(declined: true), .restart, .failed, .appTooOld]
        for step in steps { #expect(!step.actions.isEmpty, "\(step)") }
        #expect(PreviewSetup.turningOn.actions.isEmpty)
        #expect(PreviewSetup.turnOn(declined: true).explanation.hasPrefix("An administrator did not agree, so nothing changed."))
    }
}
