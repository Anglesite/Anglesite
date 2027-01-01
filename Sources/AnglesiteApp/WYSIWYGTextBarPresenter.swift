import AnglesiteBridgeCore
import AppKit
import OSLog
import SwiftUI
import WebKit

/// The bar over selected text on the block editor's page (#2831): formats, a link, and the on-device
/// rewrites with a preview of each. The page says what it shows, and a click goes back to the page.
@MainActor
final class WYSIWYGTextBarPresenter: NSObject {
    private static let logger = Logger(subsystem: "io.dwk.anglesite", category: "WYSIWYGTextBar")

    /// Opens the address field of Format ▸ Add Link….
    private let addLink: () -> Void
    private lazy var host: TextBarHostingView = {
        let host = TextBarHostingView(rootView: WYSIWYGTextBarView(state: nil, perform: { _ in }, addLink: {}, showRewrites: {}))
        // The panel sets the size, so the view must not hold on to an older one.
        host.sizingOptions = [.intrinsicContentSize]
        return host
    }()
    private lazy var panel = WYSIWYGFloatingPanel(content: host)
    private var lastRevision = -Double.infinity
    private var lastPhase: WYSIWYGTextBar.Phase?
    /// The panel is made for the first text that is selected, not before.
    private var wasShown = false
    private weak var webView: WKWebView?

    init(addLink: @escaping () -> Void) {
        self.addLink = addLink
    }

    /// Returns `false` for an update that is older than the last one.
    func update(_ update: WYSIWYGTextBar.Update, in webView: WKWebView) -> Bool {
        guard update.revision > lastRevision else { return false }
        lastRevision = update.revision
        guard let state = update.state else {
            close()
            return true
        }
        self.webView = webView
        wasShown = true
        host.rootView = WYSIWYGTextBarView(
            state: state,
            perform: { [weak self] in self?.perform($0) },
            addLink: { [weak self] in self?.addLink() },
            showRewrites: { [weak self] in self?.showRewrites() })
        host.layoutSubtreeIfNeeded()
        panel.show(size: host.fittingSize, .above, state.rect, in: webView)
        announce(state.phase)
        return true
    }

    func close() {
        lastPhase = nil
        if wasShown { panel.hide() }
    }

    func perform(_ action: WYSIWYGTextBar.Action) {
        guard let webView else { return }
        Task {
            do {
                _ = try await webView.callAsyncJavaScript(
                    WYSIWYGTextBar.performScript, arguments: ["action": action.rawValue], in: nil, contentWorld: .page)
            } catch {
                Self.logger.error("Text bar click failed: \(error.localizedDescription, privacy: .public)") // owner-error-text: not shown (log)
            }
        }
    }

    /// A native menu, built here: a SwiftUI menu needs a window that can become key.
    private func showRewrites() {
        let menu = NSMenu()
        for rewrite in WYSIWYGTextBarView.rewrites {
            let item = NSMenuItem(title: rewrite.title, action: #selector(chooseRewrite(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = rewrite.action.rawValue
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: CGPoint(x: host.bounds.maxX - 100, y: host.isFlipped ? host.bounds.maxY + 4 : -4), in: host)
    }

    @objc private func chooseRewrite(_ sender: NSMenuItem) {
        guard let action = (sender.representedObject as? String).flatMap(WYSIWYGTextBar.Action.init(rawValue:)) else { return }
        perform(action)
    }

    /// VoiceOver stays on the page's text, so it hears what a rewrite came to from here.
    private func announce(_ phase: WYSIWYGTextBar.Phase) {
        guard phase != lastPhase else { return }
        lastPhase = phase
        switch phase {
        case .buttons: break
        case .rewriting: AccessibilityNotification.Announcement(WYSIWYGTextBarView.rewriting).post()
        case .preview(let text, _):
            AccessibilityNotification.Announcement(String(localized: "Suggested text: \(text). To use it, press Command-Return. To keep yours, press Escape.", comment: "VoiceOver: read when a suggested rewrite of the selected text is ready.")).post()
        case .failed(let message): AccessibilityNotification.Announcement(message ?? WYSIWYGTextBarView.failed).post()
        }
    }
}

/// One click works, though the panel is never the key window.
private final class TextBarHostingView: NSHostingView<WYSIWYGTextBarView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
}

struct WYSIWYGTextBarView: View {
    let state: WYSIWYGTextBar.State?
    let perform: (WYSIWYGTextBar.Action) -> Void
    let addLink: () -> Void
    let showRewrites: () -> Void

    static var rewrites: [(title: String, action: WYSIWYGTextBar.Action)] {
        [
            (String(localized: "Rewrite"), .rewrite),
            (String(localized: "Make Shorter", comment: "Block editor: suggests a shorter version of the selected text."), .tighten),
            (String(localized: "Friendlier", comment: "Block editor: suggests the selected text in a friendlier tone."), .friendlier),
            (String(localized: "More Formal", comment: "Block editor: suggests the selected text in a more formal tone."), .formal),
            (String(localized: "More Confident", comment: "Block editor: suggests the selected text in a more confident tone."), .confident),
        ]
    }

    /// More characters than this are about 14 lines in the bar.
    private static let longText = 600

    static var rewriting: String {
        String(localized: "Rewriting…", comment: "Block editor: shown while a suggested rewrite of the selected text is being written.")
    }

    static var failed: String {
        String(localized: "Couldn't write a suggestion. Try again.", comment: "Block editor: a rewrite of the selected text didn't work.")
    }

    var body: some View {
        content
            .padding(5)
            .fixedSize()
    }

    @ViewBuilder private var content: some View {
        switch state?.phase {
        case nil:
            EmptyView()
        case .buttons:
            HStack(spacing: 2) {
                formatButton("Strong", "bold", .strong, isOn: isOn(.strong)) { perform(.strong) }
                formatButton("Emphasis", "italic", .em, isOn: isOn(.em)) { perform(.em) }
                formatButton("Code", "chevron.left.forwardslash.chevron.right", .code, isOn: isOn(.code)) { perform(.code) }
                formatButton("Add Link…", "link", .link, isOn: isOn(.link), action: addLink)
                Divider().frame(height: 16).padding(.horizontal, 3)
                Button(action: showRewrites) {
                    HStack(spacing: 3) {
                        Text("Rewrite")
                        Image(systemName: "chevron.down").imageScale(.small)
                    }
                }
                .buttonStyle(TextBarButtonStyle())
            }
        case .rewriting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(verbatim: Self.rewriting)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 24)
        case .preview(let text, let notice):
            VStack(alignment: .leading, spacing: 8) {
                // The buttons must stay on the screen, so a long text scrolls.
                if text.count > Self.longText {
                    ScrollView { Text(verbatim: text).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 240)
                } else {
                    Text(verbatim: text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notice {
                    Text(verbatim: notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button { perform(.discard) } label: {
                        Text(String(localized: "wysiwyg.selectionToolbar.discard", defaultValue: "Discard", comment: "Block editor button: throw away the suggested rewrite and keep the text as it was."))
                    }
                    .buttonStyle(TextBarButtonStyle())
                    Button { perform(.accept) } label: {
                        Text(String(localized: "wysiwyg.selectionToolbar.accept", defaultValue: "Accept", comment: "Block editor button: replace the selected text with the suggested rewrite."))
                    }
                    .buttonStyle(TextBarButtonStyle(isProminent: true))
                }
            }
            .padding(6)
            .frame(width: 300)
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StatusLabel(message ?? Self.failed, tone: .danger)
                    .frame(maxWidth: 260, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Rewrite", action: showRewrites)
                    .buttonStyle(TextBarButtonStyle())
            }
            .padding(6)
        }
    }

    private func isOn(_ format: WYSIWYGTextBar.Format) -> Bool {
        state?.formats.contains(format) ?? false
    }

    private func formatButton(
        _ title: LocalizedStringKey, _ symbol: String, _ format: WYSIWYGTextBar.Format, isOn: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 18)
        }
        .buttonStyle(TextBarButtonStyle(isOn: isOn))
        .help(Text(title))
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Draws its own states. The system's styles look off in a window that isn't key, as if the bar
/// couldn't be used.
private struct TextBarButtonStyle: ButtonStyle {
    var isOn = false
    var isProminent = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, isOn: isOn, isProminent: isProminent)
    }

    private struct Face: View {
        let configuration: Configuration
        let isOn: Bool
        let isProminent: Bool
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, 6)
                .frame(minHeight: 24)
                .foregroundStyle(isProminent ? Color.white : isOn ? Color.accentColor : Color.primary)
                .background(background, in: .rect(cornerRadius: 6))
                .contentShape(.rect(cornerRadius: 6))
                .onHover { isHovering = $0 }
        }

        private var background: Color {
            if isProminent { return .accentColor.opacity(configuration.isPressed ? 0.75 : 1) }
            if configuration.isPressed { return .primary.opacity(0.18) }
            if isOn { return .accentColor.opacity(0.18) }
            return .primary.opacity(isHovering ? 0.09 : 0)
        }
    }
}
