import Testing
@testable import AnglesiteIOS

/// A page that counts what it is asked to do.
@MainActor
private final class FakePage: PreviewPage {
    private(set) var calls: [String] = []
    func reload() { calls.append("reload") }
    func goBack() { calls.append("back") }
    func goForward() { calls.append("forward") }
}

@MainActor
@Suite("PreviewNavigationModel (#1435)")
struct PreviewNavigationModelTests {
    @Test("with no page on screen, nothing is possible and nothing happens")
    func noPage() {
        let model = PreviewNavigationModel()
        #expect(!model.hasPage)
        #expect(!model.canGoBack)
        #expect(!model.canGoForward)
        model.reload()
        model.goBack()
        model.goForward()
    }

    @Test("the commands reach the page, and Back and Forward follow its history")
    func commandsReachPage() {
        let model = PreviewNavigationModel()
        let page = FakePage()
        model.attach(page)
        #expect(model.hasPage)
        model.goBack()
        model.goForward()
        #expect(page.calls.isEmpty, "a fresh page has no history")

        model.historyChanged(in: page, canGoBack: true, canGoForward: false)
        model.goBack()
        model.goForward()
        model.historyChanged(in: page, canGoBack: false, canGoForward: true)
        model.goForward()
        model.reload()
        #expect(page.calls == ["back", "forward", "reload"])
    }

    @Test("detaching clears the history, so no command stays enabled for a page that is gone")
    func detachClears() {
        let model = PreviewNavigationModel()
        let page = FakePage()
        model.attach(page)
        model.historyChanged(in: page, canGoBack: true, canGoForward: true)
        model.detach(page)
        #expect(!model.hasPage)
        #expect(!model.canGoBack)
        #expect(!model.canGoForward)
    }

    @Test("a replaced page can neither detach its successor nor report history for it")
    func replacedPageIsIgnored() {
        let model = PreviewNavigationModel()
        let old = FakePage(), new = FakePage()
        model.attach(old)
        model.historyChanged(in: old, canGoBack: true, canGoForward: true)
        model.attach(new)
        #expect(!model.canGoBack, "the new page starts with its own history")

        model.historyChanged(in: old, canGoBack: true, canGoForward: true)
        model.detach(old)
        #expect(model.hasPage)
        #expect(!model.canGoBack)
        model.reload()
        #expect(new.calls == ["reload"])
        #expect(old.calls.isEmpty)
    }
}
