import WebKit
import AnglesiteBridgeCore
import AnglesiteCore

/// What the Style tab asks the browser that shows the page or the component.
extension WKWebView {
    /// Whether CSS takes the value. `true` when the browser does not answer: the edit server still refuses
    /// a value that would change more than its own declaration.
    func acceptsStyle(_ property: String, _ value: String) async -> Bool {
        let script = "CSS.supports(\(WYSIWYGCanvasController.jsStringLiteral(property)), \(WYSIWYGCanvasController.jsStringLiteral(value)))"
        return (try? await evaluateJavaScript(script)) as? Bool ?? true
    }

    /// Which properties and words of the CSS list the browser has.
    func styleSupport() async -> StyleSupport? {
        guard let catalog = ComponentEditorModel.bundledCSSProperties else { return nil }
        return StyleSupport(reply: try? await evaluateJavaScript(StyleSupport.script(for: catalog)))
    }
}
