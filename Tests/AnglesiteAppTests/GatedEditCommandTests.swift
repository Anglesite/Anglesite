import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import AnglesiteAppCore

/// The `active:` edit commands (`PreviewView.swift`) sit on the page preview, and a click in the
/// page's text turns them off. If that made SwiftUI replace the view they are on, the preview would
/// get a new web view and load the page again, and the owner could never type.
@Suite("Edit commands that act only while active")
@MainActor
struct GatedEditCommandTests {
    enum Command: CaseIterable {
        case delete, copy, cut, paste
    }

    private final class Counter {
        var made = 0
    }

    /// Stands in for the web view.
    private struct Page: NSViewRepresentable {
        let counter: Counter

        func makeNSView(context: Context) -> NSView {
            counter.made += 1
            return NSView()
        }

        func updateNSView(_ nsView: NSView, context: Context) {}
    }

    private struct Pane: View {
        let command: Command
        let isActive: Bool
        let counter: Counter

        var body: some View {
            let page = Page(counter: counter)
            switch command {
            case .delete: page.onDeleteCommand(active: isActive) {}
            case .copy: page.onCopyCommand(active: isActive) { [] }
            case .cut: page.onCutCommand(active: isActive) { [] }
            case .paste: page.onPasteCommand(active: isActive, of: [.json], validator: { true }) {}
            }
        }
    }

    @Test("turning a command on and off keeps the view it is on", arguments: Command.allCases)
    func keepsTheView(command: Command) {
        let counter = Counter()
        let hosting = NSHostingView(rootView: Pane(command: command, isActive: false, counter: counter))
        hosting.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        hosting.layoutSubtreeIfNeeded()
        #expect(counter.made == 1, "the view must be on screen before the command changes")

        for isActive in [true, false, true] {
            hosting.rootView = Pane(command: command, isActive: isActive, counter: counter)
            hosting.layoutSubtreeIfNeeded()
        }

        #expect(counter.made == 1)
    }
}
