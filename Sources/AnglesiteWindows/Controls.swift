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

extension DateTime {
    /// Windows counts units of 100 nanoseconds from the year 1601.
    init(_ date: Date) { self.init(universalTime: Int64((date.timeIntervalSince1970 + 11_644_473_600) * 10_000_000)) }
    var date: Date { Date(timeIntervalSince1970: Double(universalTime) / 10_000_000 - 11_644_473_600) }
}

extension TimeSpan {
    init(seconds: Double) { self.init(duration: Int64(seconds * 10_000_000)) }
    var seconds: Double { Double(duration) / 10_000_000 }
}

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

    private var keys: [VirtualKey] { virtualKeys.map { VirtualKey(rawValue: .init($0)) } }

    private var held: VirtualKeyModifiers {
        let all: [(Modifiers, VirtualKeyModifiers)] = [(.control, .control), (.shift, .shift), (.alt, .menu)]
        return VirtualKeyModifiers(rawValue: all.reduce(0) { modifiers.contains($1.0) ? $0 | $1.1.rawValue : $0 })
    }
}
