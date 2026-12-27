import AnglesiteTestSupport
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

    private final class Record {
        /// How many views were made.
        var made = 0
        /// The `isActive` that the page was last made or updated with.
        var isActive: Bool?
    }

    /// Stands in for the web view. It takes `isActive` only to report that a change arrived.
    private struct Page: NSViewRepresentable {
        let isActive: Bool
        let record: Record

        func makeNSView(context: Context) -> NSView {
            record.made += 1
            record.isActive = isActive
            return NSView()
        }

        func updateNSView(_ nsView: NSView, context: Context) {
            record.isActive = isActive
        }
    }

    private struct Pane: View {
        let command: Command
        let isActive: Bool
        let record: Record

        var body: some View {
            let page = Page(isActive: isActive, record: record)
            switch command {
            case .delete: page.onDeleteCommand(active: isActive) {}
            case .copy: page.onCopyCommand(active: isActive) { [] }
            case .cut: page.onCutCommand(active: isActive) { [] }
            case .paste: page.onPasteCommand(active: isActive, of: [.json], validator: { true }) {}
            }
        }
    }

    /// What the commands did before: one branch with the command, one without it.
    private struct BranchingPane: View {
        let isActive: Bool
        let record: Record

        var body: some View {
            let page = Page(isActive: isActive, record: record)
            if isActive {
                page.onDeleteCommand {}
            } else {
                page
            }
        }
    }

    /// Shows `pane`, then changes its `isActive` three times. Each change must arrive before the next.
    private func show<Content: View>(_ record: Record, _ pane: (Bool) -> Content) async throws {
        let hosting = NSHostingView(rootView: pane(false))
        hosting.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        for isActive in [false, true, false, true] {
            hosting.rootView = pane(isActive)
            try await waitUntil("the page to get isActive = \(isActive)") {
                hosting.layoutSubtreeIfNeeded()
                return record.isActive == isActive
            }
        }
    }

    @Test("turning a command on and off keeps the view it is on", arguments: Command.allCases)
    func keepsTheView(command: Command) async throws {
        let record = Record()
        try await show(record) { Pane(command: command, isActive: $0, record: record) }
        #expect(record.made == 1)
    }

    /// Shows that the test above can see the fault.
    @Test("a command that comes and goes makes the view again")
    func comingAndGoingReplacesTheView() async throws {
        let record = Record()
        try await show(record) { BranchingPane(isActive: $0, record: record) }
        #expect(record.made == 4)
    }
}
