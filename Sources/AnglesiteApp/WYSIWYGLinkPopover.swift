import AppKit
import OSLog
import SwiftUI
import WebKit
import AnglesiteBridgeCore

/// Format ▸ Add Link… on the block editor canvas (#2216): a native popover with an address field,
/// anchored to the selected text. Date or Time… and Ruby Annotation… are the same with other fields
/// (#2831). The JS calls, reply decoding and anchor math live in `WYSIWYGLinkEdit` and
/// `WYSIWYGValueEdit` (AnglesiteBridgeCore). This type owns only the AppKit presentation.
///
/// Moving focus into the popover blurs the page's `contentEditable` block. `beginLinkEdit()` holds
/// the editing session open across that, so the selection is still there to link on Return.
/// Every way the popover closes releases the hold exactly once: Return commits, and anything else
/// (Escape, Cancel, a click outside) cancels in `popoverDidClose(_:)`.
@MainActor
final class WYSIWYGLinkPopoverPresenter: NSObject, NSPopoverDelegate {
    private static let logger = Logger(subsystem: "io.dwk.anglesite", category: "WYSIWYGLinkPopover")

    private var popover: NSPopover?
    /// True from the first ⌘K until the popover closes, including while `beginLinkEdit()` is in
    /// flight — so a second quick ⌘K can't build a second popover over the same hold.
    private var isPresenting = false
    /// Set when the popover closes from its own Return, Escape or Cancel. A click elsewhere also
    /// closes a transient popover, and then focus belongs to whatever was clicked, not the canvas.
    private var closedFromPopover = false
    private var model: WYSIWYGLinkPopoverModel?
    private weak var webView: WKWebView?
    /// Set once a commit closed the popover, so `popoverDidClose(_:)` doesn't also cancel.
    private var committed = false
    /// Guards against Return reaching both the field's submit and the default button.
    private var isCommitting = false

    /// Starts a link edit on `webView`'s active text block. Beeps instead when there's nothing to
    /// link: no text block being edited, or no text selected and no link under the caret.
    func present(in webView: WKWebView) async {
        guard !isPresenting else { return }
        isPresenting = true
        let reply = await Self.call(WYSIWYGLinkEdit.beginScript, in: webView)
        guard let context = WYSIWYGLinkEdit.Context(jsReply: reply) else {
            isPresenting = false
            NSSound.beep()
            return
        }

        let model = WYSIWYGLinkPopoverModel(address: context.href ?? "", isEditingExistingLink: context.href != nil)
        self.model = model
        show(
            WYSIWYGLinkPopoverView(
                model: model,
                selectedText: context.text,
                onCommit: { [weak self] in Task { await self?.commit() } },
                onCancel: { [weak self] in self?.cancel() }),
            over: context.rect, in: webView)
    }

    /// `present` for an element with another value. Beeps also in code, and over a line break.
    func presentValue(_ kind: WYSIWYGValueEdit.Kind, in webView: WKWebView) async {
        guard !isPresenting else { return }
        isPresenting = true
        let reply = await Self.call(WYSIWYGValueEdit.beginScript, arguments: ["kind": kind.rawValue], in: webView)
        guard let context = WYSIWYGValueEdit.Context(jsReply: reply) else {
            isPresenting = false
            NSSound.beep()
            return
        }
        let onCommit: (WYSIWYGValueEdit.Value?) -> Void = { [weak self] value in Task { await self?.commit(value, of: kind) } }
        let onCancel: () -> Void = { [weak self] in self?.cancel() }
        switch kind {
        case .time:
            show(WYSIWYGDatePopoverView(context: context, onCommit: { onCommit($0.map { .text($0) }) }, onCancel: onCancel), over: context.rect, in: webView)
        case .ruby:
            show(WYSIWYGRubyPopoverView(context: context, onCommit: onCommit, onCancel: onCancel), over: context.rect, in: webView)
        }
    }

    private func cancel() {
        closedFromPopover = true
        popover?.performClose(nil)
    }

    private func show(_ view: some View, over rect: WYSIWYGLinkEdit.ViewportRect, in webView: WKWebView) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.contentViewController = NSHostingController(rootView: view)
        popover.delegate = self

        self.popover = popover
        self.webView = webView
        committed = false
        closedFromPopover = false

        let anchor = WYSIWYGLinkEdit.anchorRect(
            for: rect,
            zoom: Double(webView.pageZoom * webView.magnification),
            viewHeight: Double(webView.bounds.height),
            isFlipped: webView.isFlipped)
        // A selection scrolled out of view still gets a popover, anchored mid-canvas.
        let visibleAnchor = webView.bounds.intersects(anchor)
            ? anchor
            : CGRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 1, height: 1)
        // Below the selection, so the linked text stays visible while the owner types.
        popover.show(relativeTo: visibleAnchor, of: webView, preferredEdge: webView.isFlipped ? .maxY : .minY)
    }

    private func commit() async {
        guard let webView, let model, !isCommitting else { return }
        isCommitting = true
        defer { isCommitting = false }
        let reply = await Self.call(WYSIWYGLinkEdit.commitScript, arguments: ["href": model.address], in: webView)
        let result = (reply as? String).flatMap(WYSIWYGLinkEdit.CommitResult.init(rawValue:)) ?? .stale
        if result.closesPopover {
            finish(result)
        } else {
            model.isInvalid = true
            NSSound.beep()
        }
    }

    private func commit(_ value: WYSIWYGValueEdit.Value?, of kind: WYSIWYGValueEdit.Kind) async {
        guard let webView, !isCommitting else { return }
        isCommitting = true
        defer { isCommitting = false }
        let arguments: [String: Any] = ["kind": kind.rawValue, "value": value?.jsValue ?? NSNull()]
        let reply = await Self.call(WYSIWYGValueEdit.commitScript, arguments: arguments, in: webView)
        finish((reply as? String).flatMap(WYSIWYGLinkEdit.CommitResult.init(rawValue:)) ?? .stale)
    }

    private func finish(_ result: WYSIWYGLinkEdit.CommitResult) {
        // `stale`: the text changed underneath the popover and nothing was linked — say so
        // rather than closing as if it worked.
        if result == .stale { NSSound.beep() }
        committed = true
        closedFromPopover = true
        popover?.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        if !committed { webView?.evaluateJavaScript(WYSIWYGLinkEdit.cancelScript) }
        // Back to the canvas, where `commitLinkEdit`/`cancelLinkEdit` already restored the
        // selection inside the page — unless a click elsewhere closed the popover.
        if closedFromPopover { webView?.window?.makeFirstResponder(webView) }
        popover = nil
        model = nil
        committed = false
        closedFromPopover = false
        isPresenting = false
    }

    /// Runs `script` in the page world. A thrown JS exception is logged and treated as no reply,
    /// so a bug in the engine shows up in the log instead of passing as `stale`.
    private static func call(_ script: String, arguments: [String: Any] = [:], in webView: WKWebView) async -> Any? {
        do {
            return try await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
        } catch {
            logger.error("Link edit script failed: \(error.localizedDescription, privacy: .public)") // owner-error-text: not shown (log)
            return nil
        }
    }
}

@MainActor @Observable
final class WYSIWYGLinkPopoverModel {
    var address: String {
        didSet { isInvalid = false }
    }
    var isInvalid = false
    let isEditingExistingLink: Bool

    init(address: String, isEditingExistingLink: Bool) {
        self.address = address
        self.isEditingExistingLink = isEditingExistingLink
    }
}

/// The popover's content: one address field, Return to apply and Escape to cancel. Leaving the
/// field empty and pressing Return removes an existing link.
struct WYSIWYGLinkPopoverView: View {
    @Bindable var model: WYSIWYGLinkPopoverModel
    let selectedText: String
    let onCommit: () -> Void
    let onCancel: () -> Void
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Link to", text: $model.address, prompt: Text(verbatim: "example.com"))
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .focused($isFieldFocused)
                .onSubmit(onCommit)
                .accessibilityLabel(Text("Link address for “\(selectedText)”"))
            if model.isInvalid {
                StatusLabel("That address can’t be used as a link.", tone: .danger)
                    .font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(
                    model.isEditingExistingLink ? LocalizedStringKey("Update Link") : LocalizedStringKey("Add Link"),
                    action: onCommit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .onAppear { isFieldFocused = true }
        .onChange(of: model.isInvalid) { _, isInvalid in
            if isInvalid {
                AccessibilityNotification.Announcement(String(localized: "That address can’t be used as a link.")).post()
            }
        }
    }
}
