import AnglesiteBridgeCore
import Foundation

/// What the Windows app's web view needs to run a script: the messages of the browser's developer protocol
/// (https://chromedevtools.github.io/devtools-protocol/tot/Runtime/#method-evaluate), which WebView2 hands on, and the scripts
/// of its own.
public enum PageScript {
    /// The page threw an error.
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
        public init(description: String) { self.description = description }
    }

    /// The parameters of `Runtime.evaluate` for a script that nobody waits for.
    public static func run(_ script: String) -> String { json(["expression": script, "userGesture": true]) }

    /// The parameters of `Runtime.evaluate` for the body of an `async` function.
    ///
    /// - Parameters:
    ///   - body: The function's body.
    ///   - arguments: The function's variables, as JSON types.
    ///   - context: The world that it runs in, from `Page.createIsolatedWorld`. `nil` is the page's own.
    public static func call(_ body: String, arguments: [String: Any], context: Int? = nil) -> String {
        let names = arguments.keys.sorted().joined(separator: ", ")
        var parameters: [String: Any] = [
            "expression": "(async ({ \(names) }) => {\n\(body)\n})(\(json(arguments)))",
            "awaitPromise": true, "returnByValue": true, "userGesture": true,
        ]
        parameters["contextId"] = context
        return json(parameters)
    }

    /// What the function returned, from the answer to `Runtime.evaluate`. `nil` also for `null`.
    public static func value(of answer: String) throws -> Any? {
        let object = try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any]
        if let problem = object?["exceptionDetails"] as? [String: Any] {
            let exception = problem["exception"] as? [String: Any]
            throw Failure(description: exception?["description"] as? String ?? problem["text"] as? String ?? "a script error")
        }
        let value = (object?["result"] as? [String: Any])?["value"]
        return value is NSNull ? nil : value
    }

    /// JSON, which is also JavaScript.
    public static func json(_ value: Any) -> String {
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// Wraps a script that runs before a page has any content, so that it runs when the page is read. It
    /// runs only in the page itself, and never in a frame from another site in it.
    public static func whenLoaded(_ script: String) -> String {
        """
        if (window === window.top) window.addEventListener('DOMContentLoaded', () => {
        \(script)
        });
        """
    }

    /// Keeps what each text was before the words that the browser can take back, for `undoInText`. A change
    /// that the editor makes, such as bold text, is no step of the browser's: its Undo would then put words
    /// back in the wrong place. So its steps end where the editor changed the text.
    public static let rememberTexts = """
        (() => {
          const first = new WeakMap(), last = new WeakMap();
          const editable = (event, change) => event.target.isContentEditable && change(event.target, event.target.innerHTML);
          document.addEventListener('focusin', (event) => editable(event, (text, html) => {
            first.set(text, html);
            last.set(text, html);
          }));
          document.addEventListener('beforeinput', (event) => editable(event, (text, html) => {
            if (html !== last.get(text)) first.set(text, html);
          }), true);
          document.addEventListener('input', (event) => editable(event, (text, html) => last.set(text, html)), true);
          const changes = (command) => {
            const text = document.activeElement;
            if (!text?.isContentEditable) return false;
            const html = text.innerHTML;
            if (html !== last.get(text) || (command === 'undo' && html === first.get(text))) return false;
            document.execCommand(command);
            return text.innerHTML !== html;
          };
          window.__anglesiteTextUndo = { undo: () => changes('undo'), redo: () => changes('redo') };
        })();
        """
    /// The browser's own Undo and Redo, which know the words that were typed one after the other. They
    /// return `false` when the last change isn't the browser's, and then the app's own Undo is next.
    static let undoInText = "return window.__anglesiteTextUndo?.undo() ?? false"
    static let redoInText = "return window.__anglesiteTextUndo?.redo() ?? false"

    /// Waits until the host has answered each change that the page sent, or for three seconds.
    static let waitForChanges = """
        const queue = window.__anglesiteWysiwygEngine?.opQueue;
        for (let waits = 0; queue?.isWaiting && waits < 150; waits++) await new Promise((done) => setTimeout(done, 20));
        """

    /// What ``keys(send:)`` sends for a menu starts with this. The menu's title comes after it.
    public static let menuPrefix = "menu:"

    /// Whether a page that isn't the site's can send this command. With these, the keyboard gets the owner
    /// away from such a page, and they do no harm when the page itself sends them.
    public static func isForAnyPage(_ name: String) -> Bool {
        let all: [ShellCommand] = [.nextArea, .zoomIn, .zoomOut, .actualSize, .back, .forward, .reload]
        return name.hasPrefix(menuPrefix) || ShellCommand(rawValue: name).map(all.contains) == true
    }

    /// Sends the keys of the app's commands to the app, because a web view keeps all keys while the focus
    /// is in it. While a text is being edited, the browser keeps the keys that it knows itself.
    ///
    /// - Parameter send: The name of a function that takes the name of a command.
    public static func keys(send: String) -> String {
        typealias Key = [String: Any]
        let shell = ShellCommand.allCases.flatMap { command in
            command.shortcuts.map { $0.inPage.merging(["command": command.rawValue, "inText": true]) { $1 } }
        }
        let edit = EditCommand.all.filter { $0.keyUse != .browser }.flatMap { command in
            command.shortcuts.map { $0.inPage.merging(["command": command.id, "inText": command.keyUse != .block]) { $1 } }
        }
        // Windows shows a menu for Alt and its letter only while the focus is outside the web view.
        let menus = ShellMenu.bar.map { menu -> Key in
            ["keys": [Int(menu.accessKey.asciiValue ?? 0)], "ctrl": false, "shift": false, "alt": true, "command": menuPrefix + menu.title, "inText": true]
        }
        return """
            (() => {
              const commands = \(json(shell + edit + menus));
              const isText = (element) => element?.isContentEditable || element?.matches?.('input, textarea, select');
              window.addEventListener('keydown', (event) => {
                // AltGr types a character, and Windows reports it as Ctrl and Alt.
                if (event.defaultPrevented || event.isComposing || event.getModifierState('AltGraph')) return;
                const wanted = commands.find((c) => c.keys.includes(event.keyCode)
                  && c.ctrl === event.ctrlKey && c.shift === event.shiftKey && c.alt === event.altKey);
                if (!wanted) return;
                if (!wanted.inText && (isText(document.activeElement) || !document.getSelection().isCollapsed)) return;
                event.preventDefault();
                \(send)(wanted.command);
              });
            })();
            """
    }
}

extension Shortcut {
    /// The key and the keys that are held, as in a page's `keydown` event.
    public var inPage: [String: Any] {
        [
            "keys": virtualKeys, "ctrl": modifiers.contains(.control), "shift": modifiers.contains(.shift),
            "alt": modifiers.contains(.alt),
        ]
    }
}
