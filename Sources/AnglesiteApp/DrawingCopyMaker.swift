import AnglesiteCore
import AppKit
import WebKit

/// Makes the PNG copies of a site's drawings (`DrawingCopies`). WebKit draws them, as it draws the page.
@MainActor
enum DrawingCopyMaker {
    /// Makes the copies that the site needs now, takes out those whose drawing is gone, and adds both to the
    /// site's history, which is what a publish builds. A copy that can't be made stops nothing: the log says
    /// so, and the next publish tries again.
    ///
    /// - Parameters:
    ///   - siteDirectory: The site's `Source/` directory.
    ///   - commit: Commits the files. Tests replace it.
    static func update(siteDirectory: URL, commit: SettingsCommitter.Commit? = nil) async {
        var changed: [String] = []
        for copy in DrawingCopies.needed(siteDirectory: siteDirectory) {
            guard let png = await DrawingPage.picture(of: copy), let file = copy.file(from: png),
                  (try? file.write(to: siteDirectory.appendingPathComponent(copy.path), options: .atomic)) != nil else {
                await LogCenter.shared.append(
                    source: "drawing", level: .warn,
                    text: "Couldn't make \(copy.path). Link previews and the Fediverse don't show that drawing.")
                continue
            }
            changed.append(copy.path)
        }
        for path in DrawingCopies.unused(siteDirectory: siteDirectory)
        where (try? FileManager.default.removeItem(at: siteDirectory.appendingPathComponent(path))) != nil {
            changed.append(path)
        }
        await SettingsCommitter.commitChanged(changed, in: siteDirectory, message: "anglesite: update drawing copies", commit: commit).value
    }
}

/// The page that shows a drawing in a web view: in the Drawing sheet, and for its PNG copy.
@MainActor
enum DrawingPage {
    /// The policy lets nothing in a drawing load or run.
    static let html = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <style>
        html, body { margin: 0; height: 100%; overflow: hidden; user-select: none; }
        body > svg { position: absolute; }
        </style>
        """

    /// Shows a drawing, and returns the box of each part.
    private static let drawScript = """
        document.body.style.background = background;
        const file = new DOMParser().parseFromString(svg, "image/svg+xml").documentElement;
        const drawing = document.importNode(file, true);
        Object.assign(drawing.style, { left: `${x}px`, top: `${y}px`, width: `${width}px`, height: `${height}px`, overflow });
        document.body.replaceChildren(drawing);
        const boxes = {};
        for (const part of drawing.querySelectorAll(":scope > [data-part]")) {
          const box = part.getBBox();
          boxes[part.dataset.part] = [box.x, box.y, box.width, box.height];
        }
        return boxes;
        """

    /// Draws a drawing in a web view that has the page.
    ///
    /// - Parameters:
    ///   - svg: The drawing, as `DrawingEditor.canvas` gives it.
    ///   - background: The page's color.
    ///   - frame: Where the drawing goes.
    ///   - isCut: Whether what is outside of the drawing's own area is left out, as on a page.
    ///   - webView: The web view.
    /// - Returns: For each part its left, its top, its width and its height, or `nil` when the page failed.
    static func draw(_ svg: String, background: String, in frame: CGRect, isCut: Bool, webView: WKWebView) async -> [String: [Double]]? {
        let arguments: [String: Any] = [
            "svg": svg, "background": background, "x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height,
            "overflow": isCut ? "hidden" : "visible",
        ]
        return try? await webView.callAsyncJavaScript(drawScript, arguments: arguments, in: nil, contentWorld: .defaultClient) as? [String: [Double]]
    }

    /// Draws the picture for a copy.
    static func picture(of copy: DrawingCopies.Copy) async -> Data? {
        let frame = CGRect(origin: .zero, size: copy.size)
        let webView = WKWebView(frame: frame, configuration: WKWebViewConfiguration())
        // A dark Mac would give the page's own parts dark colors.
        webView.appearance = NSAppearance(named: .aqua)
        guard await Loader().load(html, in: webView),
              await draw(copy.svg, background: copy.background, in: frame, isCut: true, webView: webView) != nil else { return nil }
        let setup = WKSnapshotConfiguration()
        setup.rect = frame
        guard let image = try? await webView.takeSnapshot(configuration: setup), let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(copy.size.width), pixelsHigh: Int(copy.size.height), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        // A Retina display makes the snapshot two times as large.
        bitmap.size = copy.size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: frame)
        NSGraphicsContext.current?.flushGraphics()
        return bitmap.representation(using: .png, properties: [:])
    }

    /// Waits until a web view has the page.
    private final class Loader: NSObject, WKNavigationDelegate {
        private var onEnd: CheckedContinuation<Bool, Never>?

        func load(_ html: String, in webView: WKWebView) async -> Bool {
            webView.navigationDelegate = self
            defer { webView.navigationDelegate = nil }
            return await withCheckedContinuation { continuation in
                onEnd = continuation
                webView.loadHTMLString(html, baseURL: nil)
            }
        }

        private func end(_ isLoaded: Bool) {
            onEnd?.resume(returning: isLoaded)
            onEnd = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { end(true) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { end(false) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { end(false) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { end(false) }
    }
}
