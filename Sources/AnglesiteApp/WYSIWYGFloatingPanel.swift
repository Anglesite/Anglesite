import AnglesiteBridgeCore
import AppKit
import WebKit

/// A small panel beside a text in an editor: the `/` list and the bar over selected text (#2831).
///
/// It never becomes the key window, so the caret and the selection stay in the text and typing goes on.
@MainActor
final class WYSIWYGFloatingPanel: NSPanel {
    enum Side { case above, below }

    private static let gap: CGFloat = 4

    init(content: NSView) {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 26),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let background = NSVisualEffectView()
        background.material = .menu
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        content.autoresizingMask = [.width, .height]
        content.frame = background.bounds
        background.addSubview(content)
        contentView = background
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Shows the panel on this side of `rect`, or on the other where there is no room, and always on
    /// the screen. Hides it while the text is scrolled out of view.
    func show(size: CGSize, _ side: Side, _ rect: WYSIWYGLinkEdit.ViewportRect, in webView: WKWebView) {
        let anchor = WYSIWYGLinkEdit.anchorRect(
            for: rect, zoom: Double(webView.pageZoom * webView.magnification),
            viewHeight: Double(webView.bounds.height), isFlipped: webView.isFlipped)
        guard webView.bounds.intersects(anchor) else {
            hide()
            return
        }
        show(size: size, side, anchor, in: webView)
    }

    /// Shows the panel beside `rect`, in the coordinates of `view`.
    func show(size: CGSize, _ side: Side, _ rect: CGRect, in view: NSView) {
        guard let window = view.window else {
            hide()
            return
        }
        let text = window.convertToScreen(view.convert(rect, to: nil))
        setFrame(
            Self.frame(size: size, side, text: text, visible: window.screen?.visibleFrame), display: true)
        if parent == nil { window.addChildWindow(self, ordered: .above) }
    }

    func hide() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    /// Where the panel goes, in screen coordinates (y points up). `visible` is the part of the screen
    /// that windows can use.
    static func frame(size: CGSize, _ side: Side, text: CGRect, visible: CGRect?) -> CGRect {
        let below = text.minY - gap - size.height
        let above = text.maxY + gap
        var origin = CGPoint(x: text.minX, y: side == .below ? below : above)
        if let visible {
            switch side {
            case .below where below < visible.minY: origin.y = above
            case .above where above + size.height > visible.maxY: origin.y = below
            default: break
            }
            origin.x = max(visible.minX, min(origin.x, visible.maxX - size.width))
            origin.y = max(visible.minY, min(origin.y, visible.maxY - size.height))
        }
        return CGRect(origin: origin, size: size)
    }
}
