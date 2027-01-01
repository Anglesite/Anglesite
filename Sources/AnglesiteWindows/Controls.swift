import AnglesiteShellCore
import Foundation
import UWP
import WinUI
import WindowsFoundation

/// Runs `work` on the main actor. WinUI calls its handlers on the window's thread, which is the main
/// actor's, but the made code can't say so.
func ui(_ work: @MainActor () -> Void) { MainActor.assumeIsolated(work) }

/// One of WinUI's own styles, such as `AccentButtonStyle`.
@MainActor
func style(_ name: String) -> Style? { Application.current.resources.lookup(name) as? Style }

/// Says something to a person who uses a screen reader, without a move of the focus.
@MainActor
func announce(_ text: String, from element: FrameworkElement) {
    let peer = (try? FrameworkElementAutomationPeer.fromElement(element)) ?? (try? FrameworkElementAutomationPeer.createPeerForElement(element))
    try? peer?.raiseNotificationEvent(.actionCompleted, .importantMostRecent, text, "anglesite")
}

extension RoutedEventHandlerSource {
    /// Calls `action` at each click.
    @MainActor
    func onClick(_ action: @escaping @MainActor () -> Void) {
        click.addHandler { _, _ in ui(action) }
    }
}

/// The controls with a `click`, which have no common type in the made code.
protocol RoutedEventHandlerSource: AnyObject {
    var click: Event<RoutedEventHandler> { get }
}
extension ButtonBase: RoutedEventHandlerSource {}
extension MenuFlyoutItem: RoutedEventHandlerSource {}

extension Shortcut {
    /// WinUI's own form, one for each key that types the character.
    @MainActor
    func accelerators(_ action: @escaping @MainActor () -> Void) -> [KeyboardAccelerator] {
        keys.map { key in
            let accelerator = KeyboardAccelerator()
            accelerator.key = key
            accelerator.modifiers = held
            accelerator.invoked.addHandler { _, args in
                args?.handled = true
                ui(action)
            }
            return accelerator
        }
    }

    private var keys: [VirtualKey] {
        switch key {
        case .letter(let letter): [VirtualKey(rawValue: .init(letter.asciiValue ?? 0))]
        case .zero: [.number0, .numberPad0]
        // 0xBB and 0xBD are the keys next to the digits, for which Windows' type has no name.
        case .plus: [VirtualKey(rawValue: 0xBB), .add]
        case .minus: [VirtualKey(rawValue: 0xBD), .subtract]
        case .left: [.left]
        case .right: [.right]
        case .f5: [.f5]
        case .f6: [.f6]
        }
    }

    private var held: VirtualKeyModifiers {
        let all: [(Modifiers, VirtualKeyModifiers)] = [(.control, .control), (.shift, .shift), (.alt, .menu)]
        return VirtualKeyModifiers(rawValue: all.reduce(0) { modifiers.contains($1.0) ? $0 | $1.1.rawValue : $0 })
    }

    /// The names of the key and of the keys that are held, as in a page's `keydown` event.
    var inPage: [String: Any] {
        let code: [String] = switch key {
        case .letter(let letter): ["Key\(letter)"]
        case .zero: ["Digit0", "Numpad0"]
        case .plus: ["Equal", "NumpadAdd"]
        case .minus: ["Minus", "NumpadSubtract"]
        case .left: ["ArrowLeft"]
        case .right: ["ArrowRight"]
        case .f5: ["F5"]
        case .f6: ["F6"]
        }
        return [
            "codes": code, "ctrl": modifiers.contains(.control), "shift": modifiers.contains(.shift),
            "alt": modifiers.contains(.alt),
        ]
    }
}
