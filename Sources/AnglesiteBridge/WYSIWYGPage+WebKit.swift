import AnglesiteBridgeCore
import WebKit

extension WKWebView: WYSIWYGPage {
    public func run(_ script: String) {
        evaluateJavaScript(script, completionHandler: nil)
    }

    public func call(_ body: String, arguments: [String: Any], in world: WYSIWYGPageWorld) async throws -> Any? {
        try await callAsyncJavaScript(
            body, arguments: arguments, in: nil, contentWorld: world == .page ? .page : .defaultClient)
    }

    public func find(_ query: String, backwards: Bool, found: @escaping @MainActor (Bool) -> Void) {
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = false
        configuration.wraps = true
        find(query, configuration: configuration) { found($0.matchFound) }
    }

    public func focus() {
        #if os(macOS)
        window?.makeFirstResponder(self)
        #else
        becomeFirstResponder()
        #endif
    }
}
