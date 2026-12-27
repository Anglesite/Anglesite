// Tests for the iPad menu bar's commands (#1435): which one can act on what — the open post, the
// "Edit Site" session that covers it, or the session's publish sheet — and that acting does what the
// button on screen does. Also the composer the shell now owns: a pane that a resized window rebuilds
// shows the same text, and a post the owner leaves keeps what they typed.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import AnglesiteCore
import AnglesiteIOS
import AnglesiteTestSupport
@testable import AnglesiteMobileCore

/// A Micropub endpoint that stores nothing: it answers a list and a post's source, accepts every
/// create and update, and records what it was asked.
private final class FakeEndpoint: @unchecked Sendable {
    static let created = URL(string: "https://owner.example/notes/first")!
    private let lock = NSLock()
    private var _statuses: [String] = []
    private var _listFetches = 0
    /// The `post-status` of each create, in order.
    var statuses: [String] { lock.withLock { _statuses } }
    var listFetches: Int { lock.withLock { _listFetches } }

    var transport: MicropubClient.Transport {
        { [self] request in
            func reply(_ code: Int, _ json: [String: Any]? = nil, headers: [String: String]? = nil) throws -> (Data, HTTPURLResponse) {
                (try json.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data(),
                 HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
            }
            if request.httpMethod == "GET" {
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                if query.contains(where: { $0.name == "url" }) {
                    return try reply(200, ["type": ["h-entry"], "properties": ["content": ["from the server"]]])
                }
                lock.withLock { _listFetches += 1 }
                return try reply(200, ["items": [] as [Any]])
            }
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            let properties = (body?["properties"] ?? body?["replace"]) as? [String: [Any]]
            lock.withLock { _statuses.append(properties?["post-status"]?.first as? String ?? "none") }
            return try reply(201, headers: ["Location": Self.created.absoluteString])
        }
    }
}

private struct OneSession: MicropubSessionProviding {
    func session(for site: SitePickerModel.DiscoveredSite) async -> MicropubSession? {
        MicropubSession(
            micropubEndpoint: URL(string: "https://owner.example/micropub")!,
            mediaEndpoint: nil, accessToken: "tok", dpopKeyPair: DPoPKeyPair())
    }
}

/// An "Edit Site" runtime that settles straight to `.ready`, and can publish.
private actor PublishingRuntime: RemotePublishingSiteRuntime {
    let mcpClient = MCPClient(supervisor: ProcessSupervisor())
    var remotePublisher: (any RemotePublishing)? { nil }
    private let stateMachine = SiteRuntimeStateMachine()
    func start(siteID: String, siteDirectory: URL) async {
        let gen = stateMachine.beginStarting(siteID: siteID)
        stateMachine.settle(gen: gen, to: .ready(siteID: siteID, url: URL(string: "https://p2p.local/")!))
    }
    func stop() async { stateMachine.settle(gen: stateMachine.beginAttempt(), to: .idle) }
    func observe() -> AsyncStream<SiteRuntimeState> { stateMachine.observe() }
}

@MainActor
private final class FakePage: PreviewPage {
    private(set) var calls: [String] = []
    func reload() { calls.append("reload") }
    func goBack() { calls.append("back") }
    func goForward() { calls.append("forward") }
}

@Suite("SiteShellModel commands (#1435)")
@MainActor
struct SiteShellCommandsTests {
    private static let site = SitePickerModel.DiscoveredSite(
        id: UUID(), displayName: "Alpha", packageURL: URL(fileURLWithPath: "/tmp/Alpha.anglesite"))
    private static let body = ContentTypeRegistry.default.descriptor(id: "note")!
        .fields.first { $0.kind == .markdown }!.name

    private static func item(_ slug: String, title: String = "Post", isDraft: Bool = false) -> PostListModel.Item {
        PostListModel.Item(
            id: URL(string: "https://owner.example/notes/\(slug)")!, title: title, collection: "notes", isDraft: isDraft)
    }

    /// Runs `test` with a shell whose site is selected and signed in.
    private func withSignedInShell(
        _ test: @MainActor (SiteShellModel, FakeEndpoint) async throws -> Void
    ) async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("shell-commands-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await withTemporaryUserDefaults { defaults in
            let endpoint = FakeEndpoint()
            let shell = SiteShellModel(
                sessions: OneSession(),
                siteSelection: SiteSelectionModel(defaults: defaults),
                restoration: NavigationRestorationModel(defaults: defaults),
                editSessionRouter: EditSessionRouter(),
                pairedMacs: {
                    [PairedDevice(deviceID: "mac-1", displayName: "Studio", pinnedPublicKey: Data([1]), pairedAt: Date())]
                },
                makeEditRuntime: { PublishingRuntime() },
                clientTransport: endpoint.transport,
                draftStore: ComposerDraftStore(directory: scratch))
            shell.discoverySettled(.sites([Self.site]))
            shell.selectSite(Self.site)
            await shell.resolveSession()
            try await test(shell, endpoint)
        }
    }

    /// Presents the session and waits until its preview could be on screen.
    private func presentReadySession(_ shell: SiteShellModel) async throws -> EditSessionModel {
        shell.toggleEditSession()
        let session = try #require(shell.presentedEditSession)
        await session.open()
        try await waitUntil("session ready") {
            if case .ready = session.phase { return true }
            return false
        }
        return session
    }

    // MARK: - Commands

    @Test("before a site is selected, every command is off")
    func nothingSelected() async throws {
        try await withTemporaryUserDefaults { defaults in
            let shell = SiteShellModel(
                sessions: OneSession(),
                siteSelection: SiteSelectionModel(defaults: defaults),
                restoration: NavigationRestorationModel(defaults: defaults),
                editSessionRouter: EditSessionRouter(), pairedMacs: { [] })
            #expect(!shell.canStartNewPost)
            #expect(!shell.canSaveDraft)
            #expect(!shell.canPublish)
            #expect(!shell.canToggleEditSession)
            #expect(!shell.canStopEditing)
            #expect(!shell.canReload)
            #expect(!shell.canGoBack)
            #expect(!shell.canGoForward)
            shell.toggleEditSession()
            #expect(shell.editingSite == nil)
        }
    }

    @Test("Save Draft and Publish send the open post and refresh the list")
    func sendCommands() async throws {
        try await withSignedInShell { shell, endpoint in
            #expect(shell.canStartNewPost)
            #expect(!shell.canSaveDraft, "no post is open")
            shell.startNewPost()
            #expect(!shell.canSaveDraft, "the composer is on its way")
            await shell.loadComposer()
            #expect(shell.canSaveDraft)
            #expect(shell.publishTarget == .post)
            #expect(shell.canPublish)

            shell.composer?.values[Self.body] = .text("Hello")
            await shell.saveDraft()
            #expect(endpoint.statuses == ["draft"])
            #expect(shell.composer?.phase == .savedDraft(FakeEndpoint.created))
            #expect(endpoint.listFetches == 1)

            // The fake's copy of the post differs from what was sent, so Publish raises the conflict
            // question, and no command may send over an open question.
            await shell.publish()
            #expect(shell.composer?.phase.isConflict == true)
            #expect(!shell.canSaveDraft)
            #expect(!shell.canPublish)
        }
    }

    @Test("Reload refreshes the posts, and the live preview while a session is on screen")
    func reloadFollowsWhatIsOnScreen() async throws {
        try await withSignedInShell { shell, endpoint in
            await shell.reload()
            #expect(endpoint.listFetches == 1)

            let session = try await presentReadySession(shell)
            #expect(!shell.canReload, "no preview yet")
            await shell.reload()
            #expect(endpoint.listFetches == 1, "the covered list isn't touched")

            let page = FakePage()
            session.navigation.attach(page)
            session.navigation.historyChanged(in: page, canGoBack: true, canGoForward: false)
            #expect(shell.canReload)
            #expect(shell.canGoBack)
            #expect(!shell.canGoForward)
            await shell.reload()
            shell.goBack()
            shell.goForward()
            #expect(page.calls == ["reload", "back"])

            shell.toggleEditSession()
            #expect(!shell.canGoBack, "the preview is no longer on screen")
            await session.stop()
        }
    }

    @Test("a session on screen turns the post commands off; Show Posts leaves it warm, Stop ends it")
    func sessionCommands() async throws {
        try await withSignedInShell { shell, _ in
            shell.startNewPost()
            await shell.loadComposer()
            let session = try await presentReadySession(shell)
            #expect(!shell.canStartNewPost)
            #expect(!shell.canSaveDraft)
            #expect(shell.publishTarget == .site)
            #expect(shell.canStopEditing)

            shell.toggleEditSession()
            #expect(shell.editingSite == nil)
            #expect(session.isSessionActive, "the session stays warm")
            #expect(!shell.canStopEditing)
            #expect(shell.canSaveDraft)

            shell.toggleEditSession()
            #expect(shell.presentedEditSession === session)
            await shell.stopEditing()
            #expect(shell.editingSite == nil)
            #expect(!session.isSessionActive)
        }
    }

    @Test("Publish opens the session's publish sheet, and no command acts behind it")
    func publishSheet() async throws {
        try await withSignedInShell { shell, endpoint in
            let session = try await presentReadySession(shell)
            let page = FakePage()
            session.navigation.attach(page)
            session.navigation.historyChanged(in: page, canGoBack: true, canGoForward: true)
            #expect(shell.canPublish)
            await shell.publish()
            #expect(session.isPublishPresented)
            #expect(endpoint.statuses.isEmpty, "the command only opens the sheet")

            #expect(!shell.canPublish)
            #expect(!shell.canReload)
            #expect(!shell.canGoBack)
            #expect(!shell.canGoForward)
            #expect(!shell.canStopEditing)
            #expect(!shell.canToggleEditSession)
            shell.toggleEditSession()
            #expect(shell.editingSite == Self.site)

            await session.stop()
            #expect(!session.isPublishPresented, "an ended session has nothing to publish")
        }
    }

    // MARK: - The composer

    @Test("a rebuilt pane, and a list refresh that renames the post, keep the composer and its text")
    func composerSurvivesRebuiltPane() async throws {
        try await withSignedInShell { shell, _ in
            shell.selection = .existing(Self.item("a"))
            await shell.loadComposer()
            let composer = try #require(shell.composer)
            #expect(composer.values[Self.body] == .text("from the server"))
            composer.values[Self.body] = .text("typed")
            let generation = shell.composerGeneration

            await shell.loadComposer()
            #expect(shell.composer === composer)
            shell.selection = .existing(Self.item("a", title: "Renamed", isDraft: true))
            #expect(shell.composer === composer)
            #expect(shell.composerGeneration == generation)
            #expect(composer.values[Self.body] == .text("typed"))
        }
    }

    @Test("leaving a post keeps what the owner typed, for when they open it again")
    func leavingKeepsText() async throws {
        try await withSignedInShell { shell, _ in
            shell.selection = .existing(Self.item("a"))
            await shell.loadComposer()
            shell.composer?.values[Self.body] = .text("typed")
            shell.startNewPost()
            #expect(shell.composer == nil, "the last post never shows under the next one")
            await shell.loadComposer()
            #expect(shell.composer?.postURL == nil)
            #expect(shell.composer?.values[Self.body] != .text("typed"))

            shell.selection = .existing(Self.item("a"))
            await shell.loadComposer()
            #expect(shell.composer?.values[Self.body] == .text("typed"))
            #expect(shell.composer?.phase == .editing)
        }
    }

    @Test("New Post starts the next one once the last is on the site, and not before")
    func newPostAfterSending() async throws {
        try await withSignedInShell { shell, _ in
            shell.startNewPost()
            await shell.loadComposer()
            let first = try #require(shell.composer)
            first.values[Self.body] = .text("Hello")
            shell.startNewPost()
            #expect(shell.composer === first, "an unsent post isn't replaced")

            await shell.publish()
            shell.startNewPost()
            await shell.loadComposer()
            #expect(shell.composer !== first)
            #expect(shell.composer?.postURL == nil)
            #expect(shell.composer?.values[Self.body] != .text("Hello"))
        }
    }

    @Test("signing out drops the composer")
    func signedOutDropsComposer() async throws {
        try await withSignedInShell { shell, _ in
            shell.startNewPost()
            await shell.loadComposer()
            shell.siteSelection.select(nil)
            await shell.resolveSession()
            #expect(shell.composer == nil)
            #expect(!shell.canSaveDraft)
        }
    }
}
