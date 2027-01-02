import AnglesiteShellCore
import Foundation
import Observation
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

/// Text that goes on in the next line.
@MainActor
func wrapped(_ text: String, style name: String? = nil) -> TextBlock {
    let block = TextBlock()
    block.text = text
    block.textWrapping = .wrap
    if let name { block.style = style(name) }
    return block
}

/// A box around things that belong together.
@MainActor
func card(_ content: FrameworkElement) -> Border {
    let box = Border()
    box.child = content
    box.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
    box.cornerRadius = CornerRadius(topLeft: 8, topRight: 8, bottomRight: 8, bottomLeft: 8)
    box.background = brush("CardBackgroundFillColorDefaultBrush")
    box.borderBrush = brush("CardStrokeColorDefaultBrush")
    box.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
    return box
}

/// The content of a dialog, which scrolls when the window is too low for it.
@MainActor
func scrolled(_ content: FrameworkElement, in window: Window) -> ScrollViewer {
    content.margin = Thickness(left: 0, top: 0, right: 16, bottom: 0)
    let scroll = ScrollViewer()
    scroll.content = content
    scroll.maxHeight = max(200, Double(window.content.xamlRoot.size.height) - 260)
    return scroll
}

/// Does something now, and again after each change of the model that it reads.
@MainActor
final class Watch {
    private let update: @MainActor () -> Void
    private var isOn = true

    init(_ update: @escaping @MainActor () -> Void) {
        self.update = update
        run()
    }

    func stop() { isOn = false }

    private func run() {
        withObservationTracking(update) { [weak self] in
            // All changes of one moment come in one update.
            Task { @MainActor in
                guard let self, self.isOn else { return }
                self.run()
            }
        }
    }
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
