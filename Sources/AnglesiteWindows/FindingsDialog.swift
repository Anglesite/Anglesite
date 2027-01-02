import AnglesiteCore
import AnglesiteShellCore
import Foundation
import WinUI
import WindowsFoundation

/// What the safety check found, so that nothing was published: each item in plain words, with its page and
/// the repair that Anglesite can make.
@MainActor
final class FindingsDialog {
    private let source: URL
    private let dialog = ContentDialog()
    private var page: String?

    private init(source: URL) { self.source = source }

    /// - Parameters:
    ///   - failures: What the check found.
    ///   - source: The site's `Source/`.
    ///   - window: Where to show it.
    /// - Returns: The address of the page that the person wants to see.
    static func show(_ failures: [PreDeployCheck.ScanFailure], source: URL, in window: Window) async -> String? {
        let all = FindingsDialog(source: source)
        return await all.show(failures.map(TeamWords.finding), in: window)
    }

    private func show(_ findings: [TeamWords.Finding], in window: Window) async -> String? {
        let all = StackPanel()
        all.spacing = 12
        all.children.append(wrapped(TeamWords.blocked))
        all.children.append(wrapped(TeamWords.blockedNext, style: "BodyStrongTextBlockStyle"))
        for finding in findings { all.children.append(card(parts(of: finding))) }
        dialog.xamlRoot = window.content.xamlRoot
        dialog.title = TeamWords.blockedTitle
        dialog.content = scrolled(all, in: window)
        dialog.closeButtonText = "Later"
        dialog.defaultButton = .close
        let titles = findings.map(\.title).joined(separator: ", ")
        await LogCenter.shared.append(source: "window", level: .info, text: "the safety check stopped the publish: \(titles)")
        _ = try? await dialog.showAsync().get()
        return page
    }

    private func parts(of finding: TeamWords.Finding) -> StackPanel {
        let all = StackPanel()
        all.spacing = 8
        let title = wrapped(finding.title, style: "BodyStrongTextBlockStyle")
        try? AutomationProperties.setHeadingLevel(title, .level2)
        all.children.append(title)
        if let page = finding.page { all.children.append(wrapped("On \(page)", style: "CaptionTextBlockStyle")) }
        all.children.append(wrapped(finding.consequence))
        if let detail = finding.detail { all.children.append(TeamDetails.expander(detail)) }
        if let page = finding.page {
            all.children.append(button("Show the Page") { [weak self] in
                self?.page = page
                try? self?.dialog.hide()
            })
        }
        switch finding.repair {
        case .ignoreFile(let path)?: addRemoval(of: path, to: all)
        // A team's publish checks only the site's source, which has no number or address of a page. For the
        // others, the text says what to do.
        case .allowPhone?, .linkEmail?, .typesetSource?, .snapshotBackup?, nil: break
        }
        return all
    }

    private func button(_ title: String, _ action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = title
        button.onClick(action)
        return button
    }

    // MARK: Repairs

    private func addRemoval(of path: String, to panel: StackPanel) {
        let place = StackPanel()
        place.children.append(button(TeamWords.Repair.removeFile) { [weak self, source] in
            Task {
                let outcome = await IgnoreFileRepair().repair(sourceDirectory: source, relPath: path)
                let isRemoved = switch outcome {
                case .repaired, .alreadyRepaired: true
                case .refused, .failed: false
                }
                await LogCenter.shared.append(source: "safety-check", level: isRemoved ? .info : .error, text: "Remove It: \(path): \(outcome)")
                place.children.clear()
                self?.say(isRemoved ? TeamWords.Repair.removed : TeamWords.Repair.notRemoved, in: place)
            }
        })
        panel.children.append(place)
    }

    private func say(_ text: String, in panel: StackPanel) {
        let words = wrapped(text)
        panel.children.append(words)
        announce(text, from: words)
    }
}
